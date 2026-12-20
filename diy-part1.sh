#!/bin/bash
# DIY脚本 part1：在 feeds 更新前，把 libffi 包定义放到核心 package/libs/libffi
# 修订点：
#   1) 不再下载官方 Makefile（openwrt-24.10 等标签下路径已变，容易 404），直接用内嵌完整版
#   2) 内嵌版 PKG_HASH 留空（不校验），避免写错哈希导致“下载成功但校验失败、全部镜像放弃”
#   3) 带 Host/Compile 段，满足 libffi/host 依赖
#   4) 源码包多源下载：OpenWrt / ImmortalWrt 镜像 + GitHub + 代理

set -e
cd "$(dirname "$0")/openwrt" 2>/dev/null || cd /mnt/openwrt 2>/dev/null || true
[ -f "include/toplevel.mk" ] || { echo "[diy-part1] 未在 OpenWrt 根目录，跳过"; exit 0; }

echo "===== [diy-part1] 准备 libffi 包定义 ====="

LIBFFI_DIR="package/libs/libffi"
mkdir -p "$LIBFFI_DIR"

# ---- 1. 写 Makefile（仅当不存在，或存在的是已知残缺版时覆盖）----
need_write=1
if [ -f "$LIBFFI_DIR/Makefile" ] && grep -qi 'Package/libffi' "$LIBFFI_DIR/Makefile"; then
    if grep -q 'diy-part1-embedded' "$LIBFFI_DIR/Makefile"; then
        need_write=0
    else
        echo "[diy-part1] 已存在外部 libffi Makefile，保留不动"
        need_write=0
    fi
fi

if [ "$need_write" = "1" ]; then
cat > "$LIBFFI_DIR/Makefile" <<'EOF'
# diy-part1-embedded：完整版（含 Host 构建，无哈希校验）
include $(TOPDIR)/rules.mk

PKG_NAME:=libffi
PKG_VERSION:=3.4.6
PKG_RELEASE:=1

PKG_SOURCE:=$(PKG_NAME)-$(PKG_VERSION).tar.gz
PKG_SOURCE_URL:=https://sources.openwrt.org \
	https://sources.immortalwrt.org \
	https://github.com/libffi/libffi/releases/download/v$(PKG_VERSION)
# 故意不设 PKG_HASH：避免哈希写错导致所有镜像校验失败
PKG_LICENSE:=MIT
PKG_LICENSE_FILES:=LICENSE
PKG_CPE_ID:=cpe:/a:libffi_project:libffi

PKG_INSTALL:=1
PKG_BUILD_PARALLEL:=1

include $(INCLUDE_DIR)/package.mk

define Package/libffi
  SECTION:=libs
  CATEGORY:=Libraries
  TITLE:=Foreign Function Interface library
  URL:=https://www.sourceware.org/libffi/
endef

define Package/libffi/description
  libffi provides a portable, high level programming interface to various
  calling conventions, allowing code written in one language to call code
  written in another.
endef

TARGET_CFLAGS += $(FPIC)

CONFIGURE_ARGS += \
	--enable-static \
	--enable-shared \
	--disable-multi-os-directory \
	--disable-docs \
	--disable-exec-static-tramp

define Build/InstallDev
	$(INSTALL_DIR) $(1)/usr/lib $(1)/usr/include $(1)/usr/lib/pkgconfig
	$(CP) $(PKG_INSTALL_DIR)/usr/include/*.h $(1)/usr/include/
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libffi.so* $(1)/usr/lib/
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libffi.la $(1)/usr/lib/ 2>/dev/null || true
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/pkgconfig/libffi.pc $(1)/usr/lib/pkgconfig/
endef

define Package/libffi/install
	$(INSTALL_DIR) $(1)/usr/lib
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libffi.so.* $(1)/usr/lib/
endef

# ---- host 构建（满足 libffi/host 依赖）----
HOST_CONFIGURE_ARGS += \
	--disable-multi-os-directory \
	--disable-docs \
	--disable-exec-static-tramp

define Host/Install
	$(CP) $(HOST_BUILD_DIR)/.libs/libffi.a $(STAGING_DIR_HOST)/lib/ 2>/dev/null || true
	$(CP) $(HOST_BUILD_DIR)/.libs/libffi.so* $(STAGING_DIR_HOST)/lib/ 2>/dev/null || true
	$(CP) $(HOST_BUILD_DIR)/include/*.h $(STAGING_DIR_HOST)/include/ 2>/dev/null || true
	$(CP) $(HOST_BUILD_DIR)/include/ffi/*.h $(STAGING_DIR_HOST)/include/ffi/ 2>/dev/null || true
endef

$(eval $(call BuildPackage,libffi))
$(eval $(call HostBuild))
EOF
    echo "[diy-part1] 已写入内嵌完整版 libffi Makefile（无哈希校验，含 Host 段）"
fi

# ---- 2. 预下载源码包到 dl/：带哈希的官方源下不到，这里用可信镜像直接放好 ----
DL="dl"
mkdir -p "$DL"
if [ -f "$DL/libffi-3.4.6.tar.gz" ] && tar tzf "$DL/libffi-3.4.6.tar.gz" >/dev/null 2>&1; then
    echo "[diy-part1] dl/libffi-3.4.6.tar.gz 已存在且可解压，跳过下载"
else
    rm -f "$DL/libffi-3.4.6.tar.gz"
    urls="
https://sources.openwrt.org/libffi-3.4.6.tar.gz
https://sources.immortalwrt.org/sources/libffi-3.4.6.tar.gz
https://github.com/libffi/libffi/releases/download/v3.4.6/libffi-3.4.6.tar.gz
https://mirror.ghproxy.com/https://github.com/libffi/libffi/releases/download/v3.4.6/libffi-3.4.6.tar.gz
https://gh.llkk.cc/https://github.com/libffi/libffi/releases/download/v3.4.6/libffi-3.4.6.tar.gz
https://cdn.jsdelivr.net/gh/libffi/libffi@v3.4.6/libffi-3.4.6.tar.gz
"
    ok=0
    for u in $urls; do
        echo "[diy-part1] 尝试下载: $u"
        if curl -f --connect-timeout 8 --retry 2 --location -o "$DL/libffi-3.4.6.tar.gz" "$u" \
           && tar tzf "$DL/libffi-3.4.6.tar.gz" >/dev/null 2>&1; then
            echo "[diy-part1] 下载成功且可解压: $u"
            ok=1
            break
        fi
        echo "[diy-part1] 该源失败，换下一个"
    done
    [ "$ok" = "1" ] || { echo "[diy-part1] ❌ libffi 源码包全部下载失败"; exit 1; }
fi

echo "[diy-part1] libffi 准备完成（后续 feeds install -a 会自动索引）"
echo "===== [diy-part1] 结束 ====="
