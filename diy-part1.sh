#!/bin/bash
# DIY脚本
# https://github.com/P3TERX/Actions-OpenWrt
# 文件名: diy-part1.sh
# 功能说明: OpenWrt DIY脚本第1部分（更新feeds之前）
# 版权: (c) 2019-2024 P3TERX <https://p3terx.com>
# 基于 MIT 开源协议，详见 /LICENSE

# 取消注释一个源
# sed -i 's/^#\(.*helloworld\)/\1/' feeds.conf.default

# 添加第三方 feed 源（small-package 包含 openclash/passwall/ssr-plus 等常用插件）
echo 'src-git smpackage https://github.com/kenzok8/small-package' >> feeds.conf.default
# 添加第三方源，iStore 应用商店，编译时包名输入 luci-app-store
echo 'src-git store https://github.com/linkease/istore.git;main' >> feeds.conf.default


# OpenClash代理
# git clone --depth 1 https://github.com/vernesong/OpenClash.git OpenClash

# turboacc网络加速（需要用户在页面选择 luci-app-turboacc 后，由编译脚本自动执行，此处不再无条件运行）
# curl -sSL https://raw.githubusercontent.com/mufeng05/turboacc/main/add_turboacc.sh -o add_turboacc.sh && bash add_turboacc.sh

# 调试
# sed -i 's|src-git-full openstick https://github.com/lkiuyu/openstick-feeds.git|src-git-full openstick https://github.com/xuxin1955/openstick-feeds|g' feeds.conf.default

# ================================================================
# 修复 glib2-gobject 缺 libffi.so.8（在 feeds 更新前准备 libffi 包定义）
#
# 根因：当前 feeds 里没有 libffi 包定义，导致
#   "Makefile '.../glib2/Makefile' has a dependency on 'libffi', which does not exist"
# 以及打包报 "Package glib2-gobject is missing dependencies: libffi.so.8"
# 放在 part1（feeds update 之前），后续 feeds install -a 会自动索引到它。
# ================================================================

echo "===== [diy-part1] 准备 libffi 包定义 ====="

# 候选位置：优先放核心 package/libs/libffi（最稳，不依赖具体 feed），
# 若已存在则不覆盖。
LIBFFI_CORE="package/libs/libffi"
LIBFFI_FEED="feeds/packages/libs/libffi"
LIBFFI_URL="https://raw.githubusercontent.com/openwrt/openwrt/openwrt-24.10/package/libs/libffi/Makefile"

has_libffi() {
    [ -f "$LIBFFI_CORE/Makefile" ] && grep -qi 'Package/libffi' "$LIBFFI_CORE/Makefile" && return 0
    [ -f "$LIBFFI_FEED/Makefile" ] && grep -qi 'Package/libffi' "$LIBFFI_FEED/Makefile" && return 0
    return 1
}

if has_libffi; then
    echo "[diy-part1] 已存在 libffi 包定义，跳过"
else
    echo "[diy-part1] 未找到 libffi，写入核心 package/libs/libffi ..."
    mkdir -p "$LIBFFI_CORE"
    if curl -fsSL "$LIBFFI_URL" -o "$LIBFFI_CORE/Makefile"; then
        echo "[diy-part1] 已从 openwrt-24.10 下载 libffi Makefile"
        ls -l "$LIBFFI_CORE/Makefile"
    else
        echo "[diy-part1] 下载失败，写入内置最小 libffi 包定义兜底"
        cat > "$LIBFFI_CORE/Makefile" <<'EOF'
include $(TOPDIR)/rules.mk

PKG_NAME:=libffi
PKG_VERSION:=3.4.6
PKG_RELEASE:=1
PKG_SOURCE:=libffi-$(PKG_VERSION).tar.gz
PKG_SOURCE_URL:=https://github.com/libffi/libffi/releases/download/v$(PKG_VERSION)/
PKG_HASH:=skip

PKG_LICENSE:=MIT
PKG_LICENSE_FILES:=LICENSE
PKG_CPE_ID:=cpe:/a:libffi_project:libffi

PKG_FIXUP:=autoreconf
PKG_INSTALL:=1
PKG_BUILD_PARALLEL:=1

include $(INCLUDE_DIR)/package.mk

define Package/libffi
  SECTION:=libs
  CATEGORY:=Libraries
  TITLE:=Foreign Function Interface library
  URL:=https://sourceware.org/libffi/
endef

define Package/libffi/description
  The libffi library provides a portable, high level programming
  interface to various calling conventions.
endef

TARGET_CFLAGS += $(FPIC)
CONFIGURE_ARGS += --enable-static --enable-shared

define Build/InstallDev
	$(INSTALL_DIR) $(1)/usr/lib $(1)/usr/include $(1)/usr/lib/pkgconfig
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libffi.so* $(1)/usr/lib/ 2>/dev/null || true
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libffi.a $(1)/usr/lib/ 2>/dev/null || true
	$(CP) $(PKG_INSTALL_DIR)/usr/include/*.h $(1)/usr/include/ 2>/dev/null || true
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/pkgconfig/libffi.pc $(1)/usr/lib/pkgconfig/ 2>/dev/null || true
endef

define Package/libffi/install
	$(INSTALL_DIR) $(1)/usr/lib
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libffi.so.* $(1)/usr/lib/ 2>/dev/null || true
endef

$(eval $(call BuildPackage,libffi))
EOF
    fi
    echo "[diy-part1] libffi 包定义已就绪（后续 feeds install -a 会自动索引）"
fi
echo "===== [diy-part1] libffi 准备结束 ====="
# ================================================================
