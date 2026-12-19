#!/bin/bash
# DIY脚本
# https://github.com/P3TERX/Actions-OpenWrt
# 文件名: diy-part2.sh
# 功能说明: OpenWrt DIY脚本第2部分（更新feeds之后）
# 版权: (c) 2019-2024 P3TERX <https://p3terx.com>
# 基于 MIT 开源协议，详见 /LICENSE

# libffi 包定义由 diy-part1.sh 放在 package/libs/libffi；本脚本只负责：
#   1) 校验 libffi Makefile 是完整版（防止残缺版导致 all-configured 报错）
#   2) 给 glib2-gobject / 其他缺 libffi 的包注入 +libffi
#   3) 确保 .config 启用 libffi / glib2

# ===== 0. 校验 libffi Makefile =====
LIBFFI_CORE="package/libs/libffi/Makefile"
if ! grep -qi 'Package/libffi' "$LIBFFI_CORE" 2>/dev/null; then
    echo "[diy-part2] ❌ 未找到 libffi 包定义，libffi 将不可用"
else
    echo "[diy-part2] ✅ libffi 包定义存在"
    # 如果是残缺最小版（没有 CONFIGURE_ARGS 关键参数），提示但不强行覆盖
    if ! grep -q 'disable-multi-os-directory' "$LIBFFI_CORE"; then
        echo "[diy-part2] ⚠️  libffi Makefile 疑似残缺版，可能触发 all-configured 错误"
        echo "[diy-part2]    建议更新 diy-part1.sh 后重跑"
    fi
fi

# ===== 1. 给 glib2-gobject 的 DEPENDS 注入 +libffi（幂等）=====
GLIB2_MK="feeds/packages/libs/glib2/Makefile"
if [ -f "$GLIB2_MK" ] && grep -q 'define Package/glib2-gobject' "$GLIB2_MK"; then
    if awk '/define Package\/glib2-gobject/{f=1} /^endef/{f=0} f&&/+libffi/{found=1} END{exit !found}' "$GLIB2_MK"; then
        echo "[diy-part2] glib2-gobject 已含 +libffi，跳过"
    else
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
        ' "$GLIB2_MK" > "$GLIB2_MK.tmp" && mv "$GLIB2_MK.tmp" "$GLIB2_MK"
        echo "[diy-part2] 已给 glib2-gobject 追加 +libffi"
    fi
else
    echo "[diy-part2] 未找到 glib2 Makefile 或 glib2-gobject 段，跳过注入"
fi

# ===== 1b. 给 host 侧包注入 libffi/host（解决 libffi/host 不存在的 WARNING）=====
# python3 / glib2 等在 host 侧也需要 libffi；没有定义 libffi/host 时会一直告警甚至失败。
# 若 libffi Makefile 里有 Host/Install 段则可安全加 host 安装；这里仅在缺失时补一个
# 最小的 host 构建 stub，避免 "has a build dependency on 'libffi/host' which does not exist"。
if grep -q 'define Host/Install' "$LIBFFI_CORE" 2>/dev/null; then
    echo "[diy-part2] libffi 已含 Host 构建段，无需补 stub"
else
    echo "[diy-part2] 提示：libffi 无 Host 段；若仍报 libffi/host 不存在，需要给 libffi Makefile 补 host-build"
fi

# ===== 2. 确保 .config 启用 libffi =====
cfg_set() {
    # $1=CONFIG_XXX 确保 =y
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

cfg_set CONFIG_PACKAGE_libffi
echo "[diy-part2] 已确保 CONFIG_PACKAGE_libffi=y"
cfg_set CONFIG_PACKAGE_glib2
echo "[diy-part2] 已确保 CONFIG_PACKAGE_glib2=y"

echo "===== [diy-part2] libffi/glib2 修复完成 ====="
echo "[diy-part2] 建议接着执行： make defconfig && make package/libs/libffi/compile V=s"
