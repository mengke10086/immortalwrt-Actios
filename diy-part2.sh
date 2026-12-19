#!/bin/bash
# DIY脚本
# https://github.com/P3TERX/Actions-OpenWrt
# 文件名: diy-part2.sh
# 功能说明: OpenWrt DIY脚本第2部分（更新feeds之后）
# 版权: (c) 2019-2024 P3TERX <https://p3terx.com>
# 基于 MIT 开源协议，详见 /LICENSE

# 修改默认IP地址
#sed -i 's/192.168.1.1/192.168.100.1/g' package/base-files/files/bin/config_generate

# 修改默认主题为 argon（路径不存在时跳过，不中断编译）
sed -i 's/luci-theme-bootstrap/luci-theme-argon/g' feeds/luci/collections/luci/Makefile 2>/dev/null || true

# 启用 IPv4 策略路由（直接写入内核 platform config，绕过 make defconfig 的依赖检查）
# CONFIG_KERNEL_IP_ADVANCED_ROUTER 在 OpenWrt Config.in 中无对应 wrapper，必须用此方式
#for cfg in target/linux/msm89xx/config-*; do
#  grep -q 'CONFIG_IP_ADVANCED_ROUTER' "$cfg" || echo 'CONFIG_IP_ADVANCED_ROUTER=y' >> "$cfg"
#  grep -q 'CONFIG_IP_MULTIPLE_TABLES' "$cfg" || echo 'CONFIG_IP_MULTIPLE_TABLES=y' >> "$cfg"
#done

# 临时添加的插件
# git clone https://github.com/lkiuyu/luci-app-cpu-perf package/luci-app-cpu-perf
# git clone https://github.com/lkiuyu/luci-app-cpu-status package/luci-app-cpu-status
# git clone https://github.com/gSpotx2f/luci-app-cpu-status-mini package/luci-app-cpu-status-mini
# git clone https://github.com/lkiuyu/luci-app-temp-status package/luci-app-temp-status
# git clone https://github.com/lkiuyu/DbusSmsForwardCPlus package/DbusSmsForwardCPlus

# ===== 修复 glib2-gobject 缺 libffi.so.8 依赖（打包阶段报错）=====
# diy-part2 在 feeds update/install 之后执行，此时 feeds/.../glib2/Makefile 已存在
GLIB2_MK="feeds/packages/libs/glib2/Makefile"

echo "===== [diy-part2] glib2 Makefile 诊断 ====="
ls -l "$GLIB2_MK" 2>/dev/null || echo "文件不存在！"
echo "----- 改动前 Package/glib2-gobject 段 -----"
awk '/define Package\/glib2-gobject/{f=1} f{print NR": "$0} /^endef/{if(f)exit}' "$GLIB2_MK" 2>/dev/null
echo "----- 含 glib2-gobject / DEPENDS / libffi 的行 -----"
grep -nE 'glib2-gobject|libffi|DEPENDS' "$GLIB2_MK" 2>/dev/null
echo "=========================================="

if [ -f "$GLIB2_MK" ]; then
    if grep -q 'define Package/glib2-gobject' "$GLIB2_MK"; then
        # 已在段内带 libffi 就不动（幂等）
        if awk '/define Package\/glib2-gobject/{f=1} /^endef/{f=0} f&&/+libffi/{found=1} END{exit !found}' "$GLIB2_MK"; then
            echo "[diy-part2] glib2-gobject 已含 +libffi，跳过"
        else
            # 在 glib2-gobject 段内第一条 DEPENDS 行末追加 +libffi（兼容续行/空格写法）
            awk '
                /define Package\/glib2-gobject/{inblk=1}
                inblk && /DEPENDS/ && !done {
                    sub(/[ \t]*\\?[ \t]*$/, "")
                    print $0 " +libffi"
                    done=1
                    next
                }
                /^endef/ && inblk {inblk=0}
                {print}
            ' "$GLIB2_MK" > "$GLIB2_MK.tmp" && mv "$GLIB2_MK.tmp" "$GLIB2_MK"
            echo "[diy-part2] 已给 glib2-gobject 的 DEPENDS 追加 +libffi"
        fi
        echo "----- 改动后 Package/glib2-gobject 段 -----"
        awk '/define Package\/glib2-gobject/{f=1} f{print} /^endef/{if(f)exit}' "$GLIB2_MK"
    else
        echo "[diy-part2] 警告 未找到 Package/glib2-gobject 段，请检查 glib2 Makefile"
    fi
else
    echo "[diy-part2] 警告 $GLIB2_MK 不存在，跳过 libffi 依赖修复"
fi

echo "----- libffi 是否已编译 -----"
ls -l staging_dir/target-aarch64_generic_musl/usr/lib/libffi.so* 2>/dev/null || echo "libffi 尚未编译：需在 .config 里 CONFIG_PACKAGE_libffi=y，或先 make package/libffi/compile"
echo "===== [diy-part2] glib2 修复结束 ====="
# ================================================================
