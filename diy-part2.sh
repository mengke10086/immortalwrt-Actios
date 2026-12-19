#!/bin/bash
# DIY脚本
# https://github.com/P3TERX/Actions-OpenWrt
# 文件名: diy-part2.sh
# 功能说明: OpenWrt DIY脚本第2部分（更新feeds之后）
# 版权: (c) 2019-2024 P3TERX <https://p3terx.com>
# 基于 MIT 开源协议，详见 /LICENSE

# 说明：libffi 包定义已由 diy-part1.sh 在 feeds 更新前放到 package/libs/libffi，
#       本脚本只负责：1) 给 glib2-gobject 注入 +libffi  2) 确保 .config 启用 libffi

# ================================================================
# 1. 给 glib2-gobject 的 DEPENDS 注入 +libffi（幂等）
# ================================================================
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

# ================================================================
# 2. 确保 .config 启用 libffi（否则补了包也不会编进固件）
# ================================================================
if [ -f .config ]; then
    if grep -q '^CONFIG_PACKAGE_libffi=' .config; then
        sed -i 's/^CONFIG_PACKAGE_libffi=.*/CONFIG_PACKAGE_libffi=y/' .config
    elif grep -q '^# CONFIG_PACKAGE_libffi is not set' .config; then
        sed -i 's/^# CONFIG_PACKAGE_libffi is not set/CONFIG_PACKAGE_libffi=y/' .config
    else
        echo 'CONFIG_PACKAGE_libffi=y' >> .config
    fi
    echo "[diy-part2] 已确保 CONFIG_PACKAGE_libffi=y"
else
    echo "[diy-part2] 警告：.config 不存在，跳过"
fi

# ================================================================
# 3. 顺便确保 glib2 也启用（很多依赖靠它；关闭则本修复无意义）
# ================================================================
if [ -f .config ]; then
    if grep -q '^CONFIG_PACKAGE_glib2=' .config; then
        sed -i 's/^CONFIG_PACKAGE_glib2=.*/CONFIG_PACKAGE_glib2=y/' .config
    elif grep -q '^# CONFIG_PACKAGE_glib2 is not set' .config; then
        sed -i 's/^# CONFIG_PACKAGE_glib2 is not set/CONFIG_PACKAGE_glib2=y/' .config
    fi
    echo "[diy-part2] 已确保 CONFIG_PACKAGE_glib2=y（若原来为未选）"
fi

echo "===== [diy-part2] libffi/glib2 修复完成 ====="
