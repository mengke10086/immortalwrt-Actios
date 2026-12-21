#!/usr/bin/env bash
# ============================================================
# diy-part1.sh  —  在克隆源码后、feeds update 之前/之后执行
# 作用：确保 feeds 里能拿到官方 libffi（避免“手写 Makefile”那条死路）
# ============================================================
set -euo pipefail

OW_ROOTS=()
[ -d "/mnt/openwrt" ] && OW_ROOTS+=("/mnt/openwrt")
[ -n "${GITHUB_WORKSPACE:-}" ] && [ -d "$GITHUB_WORKSPACE/openwrt" ] && OW_ROOTS+=("$GITHUB_WORKSPACE/openwrt")
[ -f "./feeds.conf.default" ] && OW_ROOTS+=("$PWD")

echo "[diy-part1] 源码根候选: ${OW_ROOTS[*]:-<none>}"

for ow in "${OW_ROOTS[@]}"; do
  cd "$ow"
  # 确保官方 packages feed 存在（libffi 就在 packages feed 里维护）
  if [ -f feeds.conf.default ] && ! grep -qE "^[^#]*\bpackages\b" feeds.conf.default; then
    echo "[diy-part1] 追加官方 packages feed"
    printf '\nsrc-git packages https://git.openwrt.org/feed/packages.git\n' >> feeds.conf.default
  fi
  ./scripts/feeds update -a || true
  # 只装 libffi 及其直接依赖，避免全量 install 把 menuconfig 撑乱
  ./scripts/feeds install libffi || true
  echo "[diy-part1] ✅ feeds 就绪（libffi 可从官方 packages feed 获取）"
done

echo "[diy-part1] done."
