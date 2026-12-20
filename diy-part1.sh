#!/bin/bash
# DIY脚本
# https://github.com/P3TERX/Actions-OpenWrt
# 文件名: diy-part1.sh
# 功能说明: OpenWrt DIY脚本第1部分（feeds 更新之前）
#
# 【重要】libffi 的补包工作**不在 p1 做**，统一放到 diy-part2.sh。
# 原因：多数 workflow 里 DIY_P1_SH 执行时源码还没克隆，此时
#   ./openwrt、/mnt/openwrt 都不存在，写文件/下包会落到错误目录，
#   导致 make 在 $OWRT/dl 找不到 tarball（曾出现 dl 落盘错位）。
#
# p1 只做：环境探测 + 把关键结论记到 /tmp，供 p2 复用（可选）。

set -u

# ===== 定位 OpenWrt 源码根目录（找不到也不报错，只记录）=====
resolve_owrt_root() {
    [ -n "${OPENWRT_ROOT:-}" ] && [ -f "$OPENWRT_ROOT/Makefile" ] && { echo "$OPENWRT_ROOT"; return 0; }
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

echo "===== [diy-part1] 环境探测 ====="
echo "[diy-part1] WORKDIR=${WORKDIR:-<unset>}"
echo "[diy-part1] GITHUB_WORKSPACE=${GITHUB_WORKSPACE:-<unset>}"
if [ -n "$OWRT" ]; then
    echo "[diy-part1] ✅ 已定位源码根目录: $OWRT"
else
    echo "[diy-part1] ℹ️  源码尚未克隆（正常）：补包工作交给 diy-part2.sh"
fi

# ===== 记录结论给 p2（p2 会自己重新定位，这里只是提示）=====
{
    echo "OWRT_AT_P1=${OWRT:-}"
    echo "P1_TIME=$(date -u +%FT%TZ)"
} > /tmp/.diy_libffi_env 2>/dev/null || true

# ===== 这里可以放其它与源码无关的准备工作 =====
# 例如：安装额外依赖、设置 ccache、调整 feeds.conf.default 等

echo "===== [diy-part1] 完成（libffi 补包将在 diy-part2 执行）====="
exit 0
