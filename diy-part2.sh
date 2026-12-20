#!/bin/bash
# ============================================================
# diy-part2.sh  (feeds 更新之后、make defconfig 之前执行)
#
# 收口版：libffi 缺失/版本错配问题一次解决。
#
# 历史坑（都已在本脚本内规避）：
#  A) feeds 索引不对称：libffi 放在 feeds/packages/libs/libffi，
#     注册必须用 `feeds install -p packages libffi`；不加 -p 会报
#     "No feed for package 'libffi'" 且重建 tmp/.packageinfo 冲掉索引。
#  B) 路径错位：CI 里源码常在 /mnt/openwrt（tmpfs/缓存），脚本却在
#     $GITHUB_WORKSPACE 下跑。本脚本对所有候选源码树都落地一遍。
#  C) PKG_HASH 占位符（如 x）会让 download.pl 报
#     "Cannot find appropriate hash command"。默认不写 PKG_HASH，
#     只做“能否解压”校验；如需严格校验，填 LIBFFI_SHA256。
#  D) Host 段必须在 BuildPackage 之前 eval，否则 libffi/host 不注册，
#     python3/glib2 的 host 依赖会报 "libffi/host does not exist"。
# ============================================================

set -u

LIBFFI_VER="3.4.6"
LIBFFI_TARBALL="libffi-${LIBFFI_VER}.tar.gz"
LIBFFI_SHA256="${LIBFFI_SHA256:-}"   # 留空=只校验可解压；填了=严格 sha256
LIBFFI_DL_URLS="
https://sources.openwrt.org/${LIBFFI_TARBALL}
https://github.com/libffi/libffi/releases/download/v${LIBFFI_VER}/${LIBFFI_TARBALL}
https://ftp.gnu.org/gnu/libffi/${LIBFFI_TARBALL}
"

log() { echo "[diy-part2] $*"; }

# ---------- 源码根定位：脚本自身位置反推 + 常见路径兜底 ----------
# diy-part2.sh 一般放在仓库根；仓库根若含 openwrt/ 子目录就用它，
# 否则仓库根本身就是源码树（P1_SH/P2_SH 常被直接放进 OpenWrt 源码）。
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd || pwd)"

resolve_owrt_roots() {
    local list="" c=""
    # 1) 环境变量显式指定优先
    for c in "${OPENWRT_ROOT:-}" "${OWRT_ROOT:-}"; do
        [ -n "$c" ] || continue
        [ -f "$c/Makefile" ] && [ -d "$c/package" ] && list="$list $c"
    done
    # 2) 脚本同级 & 同级 openwrt/ 子目录
    for c in "$SELF_DIR" "$SELF_DIR/openwrt"; do
        [ -f "$c/Makefile" ] && [ -d "$c/package" ] || continue
        case " $list " in *" $c "*) ;; *) list="$list $c";; esac
    done
    # 3) CI 常见位置（/mnt/openwrt 是 tmpfs/缓存编译目录，务必最前）
    for c in "/mnt/openwrt" \
             "${WORKDIR:-${GITHUB_WORKSPACE:-}}/openwrt" \
             "${GITHUB_WORKSPACE:-}/openwrt" \
             "/home/runner/work/openwrt" "/builder/openwrt" \
             "/openwrt" "$(pwd)/openwrt" "$(pwd)"; do
        [ -n "$c" ] || continue
        [ -f "$c/Makefile" ] && [ -d "$c/package" ] || continue
        case " $list " in *" $c "*) ;; *) list="$list $c";; esac
    done
    echo "$list"
}

ROOTS="$(resolve_owrt_roots)"
[ -n "$(echo "$ROOTS" | tr -d ' ')" ] || { log "❌ 未定位到 OpenWrt 源码根目录，跳过 libffi 修复"; ROOTS=""; }
OWRT="$(echo $ROOTS | awk '{print $1}')"
log "源码树: ${OWRT:-none}${ROOTS:+ | 全部:$ROOTS}"

# ---------- 把现成的 tarball 复制进某棵树的 dl/ ----------
copy_dl() {
    local dst="${1:-}"
    [ -n "$dst" ] && [ "$dst" != "/dl" ] || return 0
    mkdir -p "$dst" || return 0
    local src srcs="" f
    for src in "${WORKDIR:-${GITHUB_WORKSPACE:-}}/dl" \
               "${GITHUB_WORKSPACE:-}/dl" "/mnt/openwrt/dl" "$SELF_DIR/dl"; do
        [ -n "$src" ] && [ -d "$src" ] && srcs="$srcs $src"
    done
    for f in $srcs; do
        for p in "$f"/libffi-*.tar.gz; do
            [ -s "$p" ] || continue
            tar -tzf "$p" >/dev/null 2>&1 || continue
            if [ -s "$dst/$(basename "$p")" ] && tar -tzf "$dst/$(basename "$p")" >/dev/null 2>&1; then continue; fi
            cp -f "$p" "$dst/" && log "  ✅ 复制 $(basename "$p") → $dst"
        done
    done
}

# ---------- 预下载 tarball（失败不阻断，交给 download.pl） ----------
prefetch_dl() {
    local dl="$1"
    mkdir -p "$dl" || return 0
    copy_dl "$dl"
    if [ -s "$dl/$LIBFFI_TARBALL" ] && tar -tzf "$dl/$LIBFFI_TARBALL" >/dev/null 2>&1; then
        log "  dl 已有可用 $LIBFFI_TARBALL"
        return 0
    fi
    local u tmp
    for u in $LIBFFI_DL_URLS; do
        tmp="$dl/.libffi.$$.part"
        log "  尝试下载: $u"
        if curl -fsSL --connect-timeout 8 --max-time 90 -o "$tmp" "$u" && tar -tzf "$tmp" >/dev/null 2>&1; then
            if [ -n "$LIBFFI_SHA256" ]; then
                local h; h="$(sha256sum "$tmp" | awk '{print $1}')"
                [ "$h" = "$LIBFFI_SHA256" ] || { log "  ⚠ sha256 不匹配($h)，换下一个源"; rm -f "$tmp"; continue; }
            fi
            mv -f "$tmp" "$dl/$LIBFFI_TARBALL" && { log "  ✅ 下载成功: $LIBFFI_TARBALL"; return 0; }
        fi
        rm -f "$tmp"
    done
    log "  ⚠ 预下载未成功（不阻断，交由 Makefile 的 download.pl 重试）"
}

# ============================================================
# 1) libffi 包定义（完整版：含 Host 段、无占位哈希）
# ============================================================
write_libffi_makefile() {
    local owrt="$1"
    local d="$owrt/feeds/packages/libs/libffi"
    local f="$d/Makefile"
    mkdir -p "$d" || return 1

    if [ -f "$f" ] && grep -q 'disable-multi-os-directory' "$f" \
        && grep -q 'HostBuild' "$f" && ! grep -Eq 'PKG_HASH[ \t]*[:?]?=[ \t]*(x|skip|dummy)' "$f"; then
        log "  [$owrt] libffi Makefile 已是完整版，保留"
        return 0
    fi

    local hashline=""
    [ -n "$LIBFFI_SHA256" ] && hashline="PKG_HASH:=${LIBFFI_SHA256}"

    cat > "$f" <<'MAK_EOF'
include $(TOPDIR)/rules.mk

PKG_NAME:=libffi
PKG_VERSION:=3.4.6
PKG_RELEASE:=1
PKG_SOURCE:=libffi-$(PKG_VERSION).tar.gz
PKG_SOURCE_URL:=https://sources.openwrt.org \
	https://github.com/libffi/libffi/releases/download/v$(PKG_VERSION) \
	https://ftp.gnu.org/gnu/libffi
# 有意不写 PKG_HASH：占位哈希会让 download.pl 报
# "Cannot find appropriate hash command"。需要严格校验时由 diy-part2 注入。
PKG_LICENSE:=MIT
PKG_LICENSE_FILES:=LICENSE
PKG_CPE_ID:=cpe:/a:sourceware:libffi

PKG_BUILD_DIR:=$(BUILD_DIR)/$(PKG_NAME)-$(PKG_VERSION)
PKG_INSTALL:=1

include $(INCLUDE_DIR)/package.mk
include $(INCLUDE_DIR)/host-build.mk

define Package/libffi
  SECTION:=libs
  CATEGORY:=Libraries
  TITLE:=Foreign Function Interface library
  URL:=https://sourceware.org/libffi/
endef

define Package/libffi/description
  libffi provides a portable, high level programming interface to
  various calling conventions required by glib/gobject-introspection.
endef

CONFIGURE_ARGS += \
	--disable-multi-os-directory \
	--disable-docs \
	--disable-exec-static-tramp

define Build/InstallDev
	$(INSTALL_DIR) $(1)/usr/lib $(1)/usr/include $(1)/usr/lib/pkgconfig
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libffi*.so* $(1)/usr/lib/
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libffi.a $(1)/usr/lib/ 2>/dev/null || true
	$(CP) $(PKG_INSTALL_DIR)/usr/include/*.h $(1)/usr/include/
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/pkgconfig/*.pc $(1)/usr/lib/pkgconfig/
endef

define Package/libffi/install
	$(INSTALL_DIR) $(1)/usr/lib
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libffi.so.* $(1)/usr/lib/
endef

# ---- Host 段：必须在 BuildPackage 之前 eval，libffi/host 才会注册 ----
HOST_CONFIGURE_ARGS += \
	--disable-multi-os-directory \
	--disable-docs \
	--disable-exec-static-tramp

define Host/Install
	$(MAKE) -C $(HOST_BUILD_DIR) install
endef

$(eval $(call HostBuild))
$(eval $(call BuildPackage,libffi))
MAK_EOF

    # 若给了严格哈希，追加到 PKG_SOURCE_URL 之后
    if [ -n "$hashline" ]; then
        sed -i "s|^PKG_SOURCE_URL:=.*|&\n${hashline}|" "$f" 2>/dev/null || \
            printf '%s\n' "$hashline" >> "$f"
    fi
    log "  [$owrt] 已写入完整 libffi Makefile → $f"
}

# ============================================================
# 2) 给 glib2 两个子包注入 +libffi（幂等）
# ============================================================
inject_dep() {
    local owrt="$1"
    local f="$owrt/feeds/packages/libs/glib2/Makefile"
    [ -f "$f" ] || { log "  [$owrt] 未找到 glib2 Makefile，跳过依赖注入"; return 0; }
    local pkg
    for pkg in glib2-gobject glib2-gobject-introspection; do
        # 该包块内已有 +libffi → 跳过
        if awk -v P="$pkg" '$0=="define Package/"P{f=1} f&&/DEPENDS/&&/\+libffi/{found=1} f&&/^endef/{f=0} END{exit !found}' "$f"; then
            log "  [$owrt] $pkg 已含 +libffi"
            continue
        fi
        # 在该包块第一条 DEPENDS 行尾追加 +libffi
        if awk -v P="$pkg" '$0=="define Package/"P{f=1} f&&/DEPENDS/{print;found=1;exit} END{exit !found}' "$f" >/dev/null 2>&1            && awk -v P="$pkg" '$0=="define Package/"P{f=1} f&&/DEPENDS/&&!d{sub(/[ \t]*\\?[ \t]*$/,"");print $0" +libffi";d=1;next} f&&/^endef/{f=0} {print}' "$f" > "$f.tmp"            && mv -f "$f.tmp" "$f"; then
            log "  [$owrt] ✅ 已给 $pkg 追加 +libffi"
        else
            log "  [$owrt] ⚠ $pkg 无 DEPENDS 行，跳过（依赖打包豁免兜底）"
        fi
    done
    return 0
}

# 3) 注册 libffi 到 feeds 索引（-p packages 才对称）
# ============================================================
register_libffi() {
    local owrt="$1"
    ( cd "$owrt" || return 0
      if [ -x ./scripts/feeds ]; then
          ./scripts/feeds install -p packages libffi >/dev/null 2>&1 \
              && log "  [$owrt] ✅ feeds install -p packages libffi 成功" \
              || log "  [$owrt] ⚠ feeds install 失败（不阻断，make 时会重建索引）"
      fi
    )
}

# ============================================================
# 4) .config 启用 libffi
# ============================================================
enable_config() {
    local owrt="$1" cfg="$1/.config"
    # LIBFFI_SKIP_CONFIG=1 时不动 .config（workflow 分段：先补包，.config 就位后再开）
    if [ "${LIBFFI_SKIP_CONFIG:-0}" = "1" ]; then
        log "  [$owrt] LIBFFI_SKIP_CONFIG=1，跳过 .config 修改（交由 workflow 在 .config 就位后处理）"
        return 0
    fi
    [ -f "$cfg" ] || { log "  [$owrt] 无 .config，跳过"; return 0; }
    if grep -q '^CONFIG_PACKAGE_libffi=' "$cfg"; then
        sed -i 's/^CONFIG_PACKAGE_libffi=.*/CONFIG_PACKAGE_libffi=y/' "$cfg"
    elif grep -q '^# CONFIG_PACKAGE_libffi is not set' "$cfg"; then
        sed -i 's/^# CONFIG_PACKAGE_libffi is not set/CONFIG_PACKAGE_libffi=y/' "$cfg"
    else
        printf '\nCONFIG_PACKAGE_libffi=y\n' >> "$cfg"
    fi
    grep -q '^CONFIG_PACKAGE_glib2=y' "$cfg" || true  # glib2 由用户配置决定，不强改
    log "  [$owrt] ✅ 已确保 CONFIG_PACKAGE_libffi=y"
}

# ============================================================
# 主流程：对每棵源码树都做一遍
# ============================================================
for R in $ROOTS; do
    log "=== 处理源码树: $R ==="
    write_libffi_makefile "$R"
    prefetch_dl "$R/dl"
    inject_dep "$R"
    register_libffi "$R"
    enable_config "$R"
done

# 兼容：把 dl 也往 workspace 复制一份，方便缓存/排查
[ -n "${OWRT:-}" ] && copy_dl "${WORKDIR:-${GITHUB_WORKSPACE:-}}/dl"

log "完成。验证建议："
log "  make defconfig && make package/libs/libffi/compile V=s"
log "  make package/libs/libffi/host-compile V=s"
log "  make package/feeds/packages/glib2/compile V=s"
