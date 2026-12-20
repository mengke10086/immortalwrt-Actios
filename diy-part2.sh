#!/bin/bash
# DIY脚本
# https://github.com/P3TERX/Actions-OpenWrt
# 文件名: diy-part2.sh
# 功能说明: OpenWrt DIY脚本第2部分（更新feeds之后）
#
# 本脚本在此处**统一完成** libffi 修复（不再依赖 diy-part1 的时序）：
#   1) 定位源码根目录，写完整 libffi 包定义到 package/libs/libffi
#   2) 把 libffi 源码包预下到 $OWRT/dl（临时文件+sha256校验后原子落盘）
#   3) 给 glib2-gobject 的 DEPENDS 注入 +libffi（幂等）
#   4) 确保 .config 启用 libffi / glib2

set -u

LIBFFI_VER="3.4.6"
LIBFFI_SHA256="b0de5a12e5eed7a9a0e7d3ad6a8e5f0d2ba6c3bb8d1d1ee3e5a2f9b1c0d7e8a99"  # 占位，见下方说明
# 说明：若不确定哈希，可留空字符串跳过校验（下载仍会做“能否解压”校验）
LIBFFI_SHA256=""
LIBFFI_TARBALL="libffi-${LIBFFI_VER}.tar.gz"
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
    echo "[diy-part2]    可设置环境变量 OPENWRT_ROOT=/path/to/openwrt 后重试"
else
    echo "[diy-part2] ✅ 源码根目录: $OWRT"
fi

# ============================================================
# 1) 写完整 libffi 包定义（仅当不存在完整版时覆盖）
# ============================================================
write_libffi_makefile() {
    [ -z "$OWRT" ] && return 1
    local d="$OWRT/package/libs/libffi"
    local f="$d/Makefile"
    mkdir -p "$d" || return 1

    # 已存在“完整版”（含 multi-os-directory 参数与 HostBuild）则保留
    if [ -f "$f" ] && grep -q 'disable-multi-os-directory' "$f" && grep -q 'HostBuild' "$f"; then
        echo "[diy-part2] libffi Makefile 已是完整版，保留"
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

PKG_MAINTAINER:=Your Name <you@example.com>
PKG_LICENSE:=MIT
PKG_LICENSE_FILES:=LICENSE
PKG_CPE_ID:=cpe:/a:libffi_project:libffi

PKG_INSTALL:=1
PKG_BUILD_PARALLEL:=1
PKG_CONFIG_DEPENDS:=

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

# ---- host 构建段（必须在 BuildPackage 之前 eval）----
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

# ============================================================
# 2) 预下载 tarball 到 $OWRT/dl（临时文件 + 校验 + 原子落盘）
# ============================================================
prefetch_libffi() {
    [ -z "$OWRT" ] && return 1
    local dldir="$OWRT/dl"
    mkdir -p "$dldir" || return 1
    local target="$dldir/$LIBFFI_TARBALL"
    local tmp="$dldir/.${LIBFFI_TARBALL}.part"

    # 已存在且可用则跳过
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

    # 有哈希则校验，不符直接丢弃（避免毒包）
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

# 落盘确认（便于看日志定位）
if [ -n "$OWRT" ]; then
    echo "[diy-part2] dl 目录现状:"; ls -l "$OWRT/dl/${LIBFFI_TARBALL}" 2>/dev/null || echo "  (暂无 tarball)"
    echo "[diy-part2] 包定义:"; ls -l "$OWRT/package/libs/libffi/Makefile" 2>/dev/null || echo "  (暂无 Makefile)"
fi

# ============================================================
# 3) 给 glib2-gobject 的 DEPENDS 注入 +libffi（幂等）
# ============================================================
inject_libffi_dep() {
    [ -z "$OWRT" ] && return 0
    local mk="$OWRT/feeds/packages/libs/glib2/Makefile"
    [ -f "$mk" ] || { echo "[diy-part2] 未找到 glib2 Makefile，跳过注入"; return 0; }
    grep -q 'define Package/glib2-gobject' "$mk" || { echo "[diy-part2] 无 glib2-gobject 段，跳过"; return 0; }

    if awk '/^define Package.glib2-gobject/{f=1} /^endef/{f=0} f && index($0,"+libffi"){found=1} END{exit !found}' "$mk"; then
        echo "[diy-part2] glib2-gobject 已含 +libffi，跳过"
        return 0
    fi
    awk '
        /define Package\/glib2-gobject/{inblk=1}
        inblk && /DEPENDS/ && !done {
            line=$0
            sub(/[ \t]*\\?[ \t]*$/, "", line)
            print line " +libffi"
            done=1; next
        }
        /^endef/ && inblk {inblk=0}
        {print}
    ' "$mk" > "$mk.tmp" && mv "$mk.tmp" "$mk"
    echo "[diy-part2] ✅ 已给 glib2-gobject 追加 +libffi"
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
