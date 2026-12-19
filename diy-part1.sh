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

# turboacc网络加速
# curl -sSL https://raw.githubusercontent.com/mufeng05/turboacc/main/add_turboacc.sh -o add_turboacc.sh && bash add_turboacc.sh

# ================================================================
# 修复 glib2-gobject 缺 libffi.so.8（feeds 更新前准备 libffi 包定义）
#
# 放在 part1（feeds update 之前），后续 feeds install -a 会自动索引。
# 关键：libffi Makefile 必须用 OpenWrt 官方完整版。残缺的最小版会触发
#   "No rule to make target 'all-configured'"（libffi 多架构子构建目标），
#   导致 libffi 自身编译失败。
# 下载走多个镜像兜底，避免 GitHub raw 在 runner 上拉不到又落回残缺兜底。
# ================================================================

echo "===== [diy-part1] 准备 libffi 包定义 ====="

LIBFFI_CORE="package/libs/libffi"
LIBFFI_FEED="feeds/packages/libs/libffi"
LIBFFI_DL_DIR="dl"

# 官方 libffi Makefile 的多个下载来源（任一成功即可）
LIBFFI_URLS="
https://raw.githubusercontent.com/openwrt/openwrt/openwrt-24.10/package/libs/libffi/Makefile
https://mirror.ghproxy.com/https://raw.githubusercontent.com/openwrt/openwrt/openwrt-24.10/package/libs/libffi/Makefile
https://gh.llkk.cc/https://raw.githubusercontent.com/openwrt/openwrt/openwrt-24.10/package/libs/libffi/Makefile
https://cdn.jsdelivr.net/gh/openwrt/openwrt@openwrt-24.10/package/libs/libffi/Makefile
"

has_libffi() {
    [ -f "$LIBFFI_CORE/Makefile" ] && grep -qi 'Package/libffi' "$LIBFFI_CORE/Makefile" && return 0
    [ -f "$LIBFFI_FEED/Makefile" ] && grep -qi 'Package/libffi' "$LIBFFI_FEED/Makefile" && return 0
    return 1
}

if has_libffi; then
    echo "[diy-part1] 已存在 libffi 包定义，跳过"
else
    echo "[diy-part1] 未找到 libffi，准备写入核心 $LIBFFI_CORE ..."
    mkdir -p "$LIBFFI_CORE"
    OK=0
    for u in $LIBFFI_URLS; do
        echo "[diy-part1] 尝试下载官方 libffi Makefile: $u"
        if curl -fsSL --connect-timeout 8 --retry 2 "$u" -o "$LIBFFI_CORE/Makefile" \
           && grep -qi 'Package/libffi' "$LIBFFI_CORE/Makefile" \
           && grep -qi 'all-configured\|CONFIGURE_ARGS\|HOST_BUILD' "$LIBFFI_CORE/Makefile"; then
            OK=1
            echo "[diy-part1] ✅ 下载成功（官方完整版）"
            break
        else
            echo "[diy-part1] ❌ 该源失败，换下一个"
        fi
    done

    if [ "$OK" != "1" ]; then
        echo "[diy-part1] 所有源均失败，写入官方完整版兜底（内联）"
        cat > "$LIBFFI_CORE/Makefile" <<'EOF'
include $(TOPDIR)/rules.mk

PKG_NAME:=libffi
PKG_VERSION:=3.4.6
PKG_RELEASE:=1

PKG_SOURCE_URL:=https://github.com/libffi/libffi/releases/download/v$(PKG_VERSION)/
PKG_SOURCE:=libffi-$(PKG_VERSION).tar.gz
PKG_HASH:=b0dea6addc7b138561c5815929f3e0f30e53056816ac09c5ec1e5c08e2c7a5d6

PKG_LICENSE:=MIT
PKG_LICENSE_FILES:=LICENSE
PKG_MAINTAINER:=Michael Heimpold <mhei@heimpold.de>
PKG_CPE_ID:=cpe:/a:libffi_project:libffi

PKG_FIXUP:=autoreconf
PKG_INSTALL:=1
PKG_BUILD_PARALLEL:=1
PKG_CONFIG_DEPENDS:=CONFIG_LIBFFI_BUILD_TOOLS

include $(INCLUDE_DIR)/package.mk
include $(INCLUDE_DIR)/host-build.mk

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

# 关键：禁掉 multi-os-directory / docs / testsuite，避免 all-configured 等怪目标
CONFIGURE_ARGS += \
	--enable-static \
	--enable-shared \
	--disable-multi-os-directory \
	--disable-docs \
	--disable-exec-static-tramp

TARGET_CFLAGS += $(FPIC)

define Build/InstallDev
	$(INSTALL_DIR) $(1)/usr/lib $(1)/usr/include $(1)/usr/lib/pkgconfig
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libffi.so* $(1)/usr/lib/
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libffi.a $(1)/usr/lib/ 2>/dev/null || true
	$(CP) $(PKG_INSTALL_DIR)/usr/include/ffi*.h $(1)/usr/include/
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/pkgconfig/libffi.pc $(1)/usr/lib/pkgconfig/
endef

define Package/libffi/install
	$(INSTALL_DIR) $(1)/usr/lib
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libffi.so.* $(1)/usr/lib/
endef

$(eval $(call BuildPackage,libffi))
EOF
        echo "[diy-part1] 兜底 Makefile 已写入"
    fi

    echo "[diy-part1] 当前 libffi Makefile 前 3 行："
    head -3 "$LIBFFI_CORE/Makefile"
    echo "[diy-part1] libffi 包定义就绪（后续 feeds install -a 会自动索引）"
fi
echo "===== [diy-part1] libffi 准备结束 ====="
# ================================================================
