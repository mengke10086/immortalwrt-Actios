#!/bin/bash
# ============================================================
# diy-part2.sh  (更新 feeds 之后执行)
#
# 职责（libffi 修复在此统一完成，不依赖 diy-part1 的时序）：
#   1) 定位源码根目录 OWRT
#   2) 把 libffi 包定义写到 **feeds/packages/libs/libffi**（与 glib2 同 feed）
#   3) 预下 libffi tarball 到 $OWRT/dl（临时文件 + 解压校验 + 原子落盘）
#   4) 给 glib2-gobject / glib2-gobject-introspection 的 DEPENDS 注入 +libffi（幂等）
#   5) 确保 .config 启用 libffi / glib2
# ============================================================

set -u

LIBFFI_VER="3.4.6"
LIBFFI_TARBALL="libffi-${LIBFFI_VER}.tar.gz"
# 留空 = 不校验哈希（只做“能否解压”校验）。若你有官方 sha256，填这里即可启用校验。
LIBFFI_SHA256=""
LIBFFI_DL_URLS="
https://sources.openwrt.org/${LIBFFI_TARBALL}
https://github.com/libffi/libffi/releases/download/v${LIBFFI_VER}/${LIBFFI_TARBALL}
https://ftp.gnu.org/gnu/libffi/${LIBFFI_TARBALL}
"

# ---------- 定位源码根目录 ----------
resolve_owrt_root() {
    [ -n "${OPENWRT_ROOT:-}" ] && [ -f "$OPENWRT_ROOT/Makefile" ] && [ -d "$OPENWRT_ROOT/package" ] && { echo "$OPENWRT_ROOT"; return 0; }
    local w="${WORKDIR:-${GITHUB_WORKSPACE:-}}"
    for c in \
        "$w/openwrt" \
        "/mnt/openwrt" \
        "/home/runner/work/openwrt" \
        "/builder/openwrt" \
        "/openwrt" \
        "$(pwd)/openwrt" \
        "$(pwd)"
    do
        [ -n "$c" ] && [ -f "$c/Makefile" ] && [ -d "$c/package" ] && { echo "$c"; return 0; }
    done
    return 1
}

OWRT="$(resolve_owrt_root || true)"
if [ -z "$OWRT" ]; then
    echo "[diy-part2] ❌ 无法定位 OpenWrt 源码根目录，libffi 修复跳过！"
    echo "[diy-part2]    可设置 OPENWRT_ROOT=/path/to/openwrt 后重试"
else
    echo "[diy-part2] ✅ 源码根目录: $OWRT"
fi

# ============================================================
# 1) 写 libffi 包定义到 feeds/packages/libs/libffi
#    —— 与 glib2 同 feed，确保 feeds 索引能发现 libffi
# ============================================================
write_libffi_makefile() {
    [ -z "$OWRT" ] && return 1
    local d="$OWRT/feeds/packages/libs/libffi"
    local f="$d/Makefile"
    mkdir -p "$d" || return 1

    # 已是“完整版”（含 multi-os-directory 参数与 HostBuild）则保留，不覆盖你的改动
    if [ -f "$f" ] && grep -q 'disable-multi-os-directory' "$f" && grep -q 'HostBuild' "$f"; then
        echo "[diy-part2] libffi Makefile 已是完整版，保留: $f"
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
PKG_CPE_ID:=cpe:/a:libffi_project:libffi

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
  calling conventions, allowing code written in one language to call code
  written in another.
endef

CONFIGURE_ARGS += \
	--disable-multi-os-directory \
	--disable-docs \
	--disable-exec-static-tramp \
	--enable-static=no \

define Build/InstallDev
	$(INSTALL_DIR) $(1)/usr/lib $(1)/usr/include $(1)/usr/lib/pkgconfig
	$(CP) $(PKG_INSTALL_DIR)/usr/include/*.h $(1)/usr/include/
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libffi.so* $(1)/usr/lib/
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libffi.la $(1)/usr/lib/ 2>/dev/null || true
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/pkgconfig/*.pc $(1)/usr/lib/pkgconfig/
endef

define Package/libffi/install
	$(INSTALL_DIR) $(1)/usr/lib
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libffi.so.* $(1)/usr/lib/
endef

# ---- host 段：必须在 BuildPackage 之前 eval，才能注册 libffi/host ----
HOST_CONFIGURE_ARGS += \
	--disable-multi-os-directory \
	--disable-docs \
	--disable-exec-static-tramp \

define Host/Install
	$(call Host/Install/Default)
endef

$(eval $(call HostBuild))
$(eval $(call BuildPackage,libffi))
EOF
    echo "[diy-part2] ✅ 已写入完整 libffi Makefile: $f"
    return 0
}

write_libffi_makefile

# 重新登记该 feed 包，确保 scripts/feeds 索引到 libffi（幂等，失败不阻断）
if [ -n "$OWRT" ] && [ -x "$OWRT/scripts/feeds" ]; then
    ( cd "$OWRT" && ./scripts/feeds install libffi >/dev/null 2>&1 ) \
        && echo "[diy-part2] ✅ feeds install libffi 完成" \
        || echo "[diy-part2] ℹ️  feeds install libffi 跳过（不影响后续 make）"
fi

# ============================================================
# 2) 预下载 tarball 到 $OWRT/dl（临时文件 + 校验 + 原子落盘）
# ============================================================
prefetch_libffi() {
    [ -z "$OWRT" ] && return 1
    local dldir="$OWRT/dl"
    mkdir -p "$dldir" || return 1
    local target="$dldir/$LIBFFI_TARBALL"
    local tmp="$dldir/.${LIBFFI_TARBALL}.part"

    if [ -s "$target" ] && tar -tzf "$target" >/dev/null 2>&1; then
        echo "[diy-part2] dl 已有可用 $LIBFFI_TARBALL，跳过下载"
        return 0
    fi
    rm -f "$tmp"

    local ok=0 url=""
    for url in $LIBFFI_DL_URLS; do
        echo "[diy-part2] 尝试下载: $url"
        if curl -fL --connect-timeout 10 --max-time 300 -o "$tmp" "$url" 2>/dev/null && \
           tar -tzf "$tmp" >/dev/null 2>&1; then
            ok=1
            echo "[diy-part2] ✅ 下载成功且可解压: $url"
            break
        else
            echo "[diy-part2] ⚠️  失败或内容无效: $url"
            rm -f "$tmp"
        fi
    done

    [ "$ok" = "1" ] || { echo "[diy-part2] ❌ 所有源均失败，make 会自行重试下载"; return 1; }

    if [ -n "$LIBFFI_SHA256" ]; then
        local got
        got="$(sha256sum "$tmp" 2>/dev/null | awk '{print $1}')"
        if [ "$got" != "$LIBFFI_SHA256" ]; then
            echo "[diy-part2] ❌ sha256 不匹配: 期望 $LIBFFI_SHA256, 实际 $got"
            rm -f "$tmp"
            return 1
        fi
        echo "[diy-part2] ✅ sha256 校验通过"
    fi

    mv "$tmp" "$target" && echo "[diy-part2] ✅ 已落盘: $target ($(du -h "$target" | awk '{print $1}'))"
    # 兼容：若 WORKDIR 另有 dl 目录，也复制一份
    local wdh="${WORKDIR:-${GITHUB_WORKSPACE:-}}/dl"
    if [ -d "$wdh" ] && [ "$wdh" != "$dldir" ]; then
        cp -f "$target" "$wdh/$LIBFFI_TARBALL" 2>/dev/null || true
    fi
    return 0
}

prefetch_libffi || true

if [ -n "$OWRT" ]; then
    echo "[diy-part2] dl 目录现状:"; ls -l "$OWRT/dl/${LIBFFI_TARBALL}" 2>/dev/null || echo "  (暂无 tarball)"
    echo "[diy-part2] 包定义:"; ls -l "$OWRT/feeds/packages/libs/libffi/Makefile" 2>/dev/null || echo "  (暂无 Makefile)"
fi

# ============================================================
# 3) 给 glib2 相关包的 DEPENDS 注入 +libffi（幂等）
# ============================================================
inject_libffi_dep() {
    [ -z "$OWRT" ] && return 0
    local mk="$OWRT/feeds/packages/libs/glib2/Makefile"
    [ -f "$mk" ] || { echo "[diy-part2] 未找到 glib2 Makefile，跳过注入"; return 0; }
    grep -q 'define Package/glib2-gobject' "$mk" || { echo "[diy-part2] 无 glib2-gobject 段，跳过"; return 0; }

    # 对 glib2-gobject 与 glib2-gobject-introspection 两个包都注入
    for pkg in glib2-gobject glib2-gobject-introspection; do
        if awk "/^define Package.${pkg}/{f=1} /^endef/{f=0} f && index(\$0,\"+libffi\"){found=1} END{exit !found}" "$mk"; then
            echo "[diy-part2] ${pkg} 已含 +libffi，跳过"
            continue
        fi
        if ! grep -q "^define Package/${pkg}" "$mk"; then
            echo "[diy-part2] 无 ${pkg} 段，跳过"
            continue
        fi
        awk -v P="$pkg" '
            $0 ~ ("^define Package/" P "$") {inblk=1}
            inblk && /DEPENDS/ && !done {
                line=$0
                sub(/[ \t]*\\?[ \t]*$/, "", line)
                print line " +libffi"
                done=1; next
            }
            inblk && /^endef/ {inblk=0}
            {print}
        ' "$mk" > "$mk.tmp" && mv "$mk.tmp" "$mk" \
            && echo "[diy-part2] ✅ 已给 ${pkg} 追加 +libffi"
    done
}
inject_libffi_dep

# ============================================================
# 4) 确保 .config 启用 libffi / glib2
# ============================================================
cfg_set() {
    local k="$1"
    [ -f .config ] || return 0
    if grep -q "^${k}=" .config; then
        sed -i "s/^${k}=.*/${k}=y/" .config
    elif grep -q "^# ${k} is not set" .config; then
        sed -i "s/^# ${k} is not set/${k}=y/" .config
    else
        echo "${k}=y" >> .config
    fi
}

if [ -n "$OWRT" ] && [ -f "$OWRT/.config" ]; then
    ( cd "$OWRT" && cfg_set CONFIG_PACKAGE_libffi && cfg_set CONFIG_PACKAGE_glib2 )
    echo "[diy-part2] ✅ 已确保 CONFIG_PACKAGE_libffi=y / CONFIG_PACKAGE_glib2=y"
else
    echo "[diy-part2] ℹ️  .config 尚不存在，跳过（make defconfig 后会由依赖自动带入）"
fi

echo "===== [diy-part2] libffi/glib2 修复完成 ====="
echo "[diy-part2] 建议: make defconfig && make package/libs/libffi/compile V=s"
exit 0
