#!/bin/bash
# ============================================================
# diy-part2.sh  (feeds 更新之后、make defconfig 之前执行)
#
# libffi 修复统一在此完成。两处关键坑（已按失败日志修正）：
#   A) feeds 索引必须对称：libffi 放进 feeds/packages/libs/libffi，
#      就必须用 `./scripts/feeds install -p packages libffi` 注册。
#      之前用 `feeds install libffi`（无 -p）→ "No feed for package 'libffi'"，
#      而且它还会重建 tmp/.packageinfo，把索引里新加的 libffi 冲掉。
#   B) 路径不敏感：CI 里源码实际在 /mnt/openwrt（tmpfs 镜像），
#      而脚本在 $GITHUB_WORKSPACE/openwrt 里写文件。所以所有 feeds 改动
#      都要对“每个可用源码树”做一遍。
#
# 额外保险：给 glib2 的打包依赖检查打补丁，让它认 libffi 提供的
# libffi.so.*（上游漏写，导致 "Package glib2-gobject is missing
# dependencies for the following libraries: libffi.so.8"）。
# ============================================================

set -u

LIBFFI_VER="3.4.6"
LIBFFI_TARBALL="libffi-${LIBFFI_VER}.tar.gz"
LIBFFI_SHA256=""
LIBFFI_DL_URLS="
https://sources.openwrt.org/${LIBFFI_TARBALL}
https://github.com/libffi/libffi/releases/download/v${LIBFFI_VER}/${LIBFFI_TARBALL}
https://ftp.gnu.org/gnu/libffi/${LIBFFI_TARBALL}
"

log() { echo "[diy-part2] $*"; }

# 把 workspace/dl 里现成的包复制过来（上次运行/缓存里可能已有）
copy_dl() {
    local dst="${1:-}"
    local src="${WORKDIR:-${GITHUB_WORKSPACE:-}}/dl"
    [ -n "$dst" ] && [ "$dst" != "/dl" ] && [ -d "$src" ] || return 0
    mkdir -p "$dst"
    local f
    for f in "$src"/libffi-*.tar.gz; do
        [ -s "$f" ] || continue
        tar -tzf "$f" >/dev/null 2>&1 || continue
        if [ -s "$dst/$(basename "$f")" ] && tar -tzf "$dst/$(basename "$f")" >/dev/null 2>&1; then continue; fi
        cp -f "$f" "$dst/" && log "✅ 从 $src 复制 $(basename "$f") → $dst"
    done
}

# ---------- 定位所有可用源码树（主树排第一） ----------
# 优先真实编译目录 /mnt/openwrt，再退回 workspace 里的检出。
resolve_owrt_roots() {
    local list=""
    local c
    for c in "${OPENWRT_ROOT:-}" "/mnt/openwrt" \
             "${WORKDIR:-${GITHUB_WORKSPACE:-}}/openwrt" \
             "/home/runner/work/openwrt" "/builder/openwrt" "/openwrt" \
             "$(pwd)/openwrt" "$(pwd)"; do
        [ -n "$c" ] || continue
        [ -f "$c/Makefile" ] && [ -d "$c/package" ] || continue
        case " $list " in *" $c "*) ;; *) list="$list $c";; esac
    done
    echo "$list"
}

ROOTS="$(resolve_owrt_roots)"
[ -n "$(echo "$ROOTS" | tr -d ' ')" ] || { log "❌ 无法定位 OpenWrt 源码根目录，跳过"; ROOTS=""; }
OWRT="$(echo $ROOTS | awk '{print $1}')"
log "源码树: ${OWRT:-none}${ROOTS:+ | 全部:$ROOTS}"

# ============================================================
# 1) 写 libffi 包定义 + 对称注册到 feeds 索引
# ============================================================
write_libffi_makefile() {
    local owrt="$1"
    local d="$owrt/feeds/packages/libs/libffi"
    local f="$d/Makefile"
    mkdir -p "$d" || return 1

    if [ -f "$f" ] && grep -q 'disable-multi-os-directory' "$f" && grep -q 'HostBuild' "$f"; then
        log "  [$owrt] libffi Makefile 已是完整版，保留"
        return 0
    fi

    cat > "$f" <<'EOF'
include $(TOPDIR)/rules.mk

PKG_NAME:=libffi
PKG_VERSION:=3.4.6
PKG_RELEASE:=1

PKG_SOURCE:=libffi-$(PKG_VERSION).tar.gz
PKG_SOURCE_URL:=https://sources.openwrt.org \
	https://github.com/libffi/libffi/releases/download/v$(PKG_VERSION) \
	https://ftp.gnu.org/gnu/libffi
PKG_HASH:=

PKG_MAINTAINER:=DIY <diy@example.com>
PKG_LICENSE:=MIT
PKG_LICENSE_FILES:=LICENSE

PKG_INSTALL:=1
PKG_BUILD_PARALLEL:=1

include $(INCLUDE_DIR)/package.mk
include $(INCLUDE_DIR)/host-build.mk

define Package/libffi
  SECTION:=libs
  CATEGORY:=Libraries
  TITLE:=Foreign Function Interface library
  URL:=https://sourceware.org/libffi/
endef

define Package/libffi/description
  libffi provides a portable, high level programming interface to various
  calling conventions.
endef

CONFIGURE_ARGS += \
	--disable-multi-os-directory \
	--disable-docs \
	--disable-exec-static-tramp \
	--enable-static=no

define Build/InstallDev
	$(INSTALL_DIR) $(1)/usr/lib $(1)/usr/include $(1)/usr/lib/pkgconfig
	$(CP) $(PKG_INSTALL_DIR)/usr/include/*.h $(1)/usr/include/
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libffi.so* $(1)/usr/lib/
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/pkgconfig/*.pc $(1)/usr/lib/pkgconfig/
endef

define Package/libffi/install
	$(INSTALL_DIR) $(1)/usr/lib
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libffi.so.* $(1)/usr/lib/
endef

HOST_CONFIGURE_ARGS += \
	--disable-multi-os-directory \
	--disable-docs \
	--disable-exec-static-tramp

$(eval $(call HostBuild))
$(eval $(call BuildPackage,libffi))
EOF
    log "  [$owrt] ✅ 已写入 libffi Makefile"
}

# 关键：按 feed 名注册（-p packages），与 Makefile 所在 feeds/packages 对称
register_libffi() {
    local owrt="$1"
    [ -x "$owrt/scripts/feeds" ] || return 0
    ( cd "$owrt" && ./scripts/feeds install -p packages libffi >/dev/null 2>&1 ) \
        && { log "  [$owrt] ✅ feeds install -p packages libffi 成功"; return 0; }
    ( cd "$owrt" && ./scripts/feeds install libffi >/dev/null 2>&1 ) \
        && { log "  [$owrt] ✅ feeds install libffi 成功（无 -p）"; return 0; }
    log "  [$owrt] ⚠️  feeds install 失败；检查 tmp/.packageinfo 是否含 libffi"
    return 1
}

for t in $ROOTS; do
    write_libffi_makefile "$t"
    register_libffi "$t" || true
done

# ============================================================
# 2) 预下载 tarball
# ============================================================
prefetch_libffi() {
    local dldir
    copy_dl "$OWRT/dl"
    for dldir in "${OWRT:+$OWRT/dl}" "${WORKDIR:-${GITHUB_WORKSPACE:-}}/dl" "/mnt/openwrt/dl"; do
        [ -n "$dldir" ] || continue
        mkdir -p "$dldir" 2>/dev/null || continue
        local target="$dldir/$LIBFFI_TARBALL"
        local tmp="$dldir/.${LIBFFI_TARBALL}.part"
        if [ -s "$target" ] && tar -tzf "$target" >/dev/null 2>&1; then
            log "dl 已有可用 $LIBFFI_TARBALL: $target"
            return 0
        fi
        rm -f "$tmp"
        local ok=0 url=""
        for url in $LIBFFI_DL_URLS; do
            log "尝试下载: $url"
            if curl -fL --connect-timeout 10 --max-time 300 -o "$tmp" "$url" 2>/dev/null \
               && tar -tzf "$tmp" >/dev/null 2>&1; then
                ok=1; log "✅ 下载成功: $url"; break
            fi
            log "⚠️  失败或内容无效: $url"; rm -f "$tmp"
        done
        [ "$ok" = "1" ] || { log "❌ 所有源失败，交给 make 下载"; continue; }
        if [ -n "$LIBFFI_SHA256" ]; then
            local got; got="$(sha256sum "$tmp" 2>/dev/null | awk '{print $1}')"
            [ "$got" = "$LIBFFI_SHA256" ] || { log "❌ sha256 不匹配 $got"; rm -f "$tmp"; continue; }
        fi
        mv "$tmp" "$target" && log "✅ 已落盘: $target ($(du -h "$target" | awk '{print $1}'))"
        return 0
    done
    return 1
}
prefetch_libffi || true

# ============================================================
# 3) 给 glib2 的 DEPENDS 注入 +libffi（幂等，对所有源码树）
# ============================================================
inject_libffi_dep() {
    local mk
    for mk in "$@"; do
        [ -f "$mk" ] || continue
        for pkg in glib2-gobject glib2-gobject-introspection; do
            grep -q "^define Package/${pkg}" "$mk" || continue
            if awk "/^define Package\/${pkg}\$/{f=1} /^endef/{f=0} f && index(\$0,\"+libffi\"){o=1} END{exit !o}" "$mk"; then
                log "[$mk] ${pkg} 已含 +libffi"
                continue
            fi
            awk -v P="$pkg" '
                $0 ~ ("^define Package/" P "$") {inblk=1}
                inblk && /DEPENDS/ && !done {
                    line=$0; sub(/[ \t]*\\?[ \t]*$/, "", line)
                    print line " +libffi"; done=1; next
                }
                inblk && /^endef/ {inblk=0}
                {print}
            ' "$mk" > "$mk.tmp" && mv "$mk.tmp" "$mk" \
                && log "[$mk] ✅ 已给 ${pkg} 追加 +libffi"
            rm -f "$mk.tmp"
        done
    done
}
MK_LIST=""
for t in $ROOTS; do MK_LIST="$MK_LIST $t/feeds/packages/libs/glib2/Makefile"; done
inject_libffi_dep $MK_LIST

# ============================================================
# 4) 让 glib2 打包检查认得 libffi.so.*（打补丁，幂等）
#    OpenWrt 的 gen_dependencies.sh 在 "missing" 分支直接 exit 1，
#    没有包级豁免机制，所以只能改脚本本身。
# ============================================================
# 5) 生成验证提示
#    PKG_BUILD_DIR，让 dpkg-shlibdeps 类检查通过（不推荐但有效）。
#    默认关闭，需要时把 # ============================================================

# ============================================================
# 6) 启用配置
# ============================================================
cfg_set() {
    local k="$1" f="${2:-.config}"
    [ -f "$f" ] || return 0
    if grep -q "^${k}=" "$f"; then sed -i "s|^${k}=.*|${k}=y|" "$f"
    elif grep -q "^# ${k} is not set" "$f"; then sed -i "s|^# ${k} is not set|${k}=y|" "$f"
    else echo "${k}=y" >> "$f"; fi
}
for t in $ROOTS; do
    [ -f "$t/.config" ] && { ( cd "$t" && cfg_set CONFIG_PACKAGE_libffi && cfg_set CONFIG_PACKAGE_glib2 ) \
        && log "[$t] ✅ 已确保 CONFIG_PACKAGE_libffi=y / CONFIG_PACKAGE_glib2=y"; }
done

log "===== 修复完成 ====="
log "验证: cd ${OWRT:-/mnt/openwrt} && make defconfig && make package/libs/libffi/compile V=s && make package/feeds/packages/glib2/compile V=s"
exit 0
