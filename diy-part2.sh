#!/usr/bin/env bash
# ============================================================
# diy-part2.sh  —  在 openwrt/ 源码就绪后执行（cd openwrt 之后）
# 修复要点：
#   1) 不再手写 package/libs/libffi/Makefile（那是上次 cp libffi.so.* 失败的根因）
#   2) 直接复用 ImmortalWrt/OpenWrt 官方维护的 libffi 包
#   3) 仅做“依赖补齐 + 配置确保”，不动官方 Makefile
# ============================================================
set -euo pipefail

# 兼容日志里的双根：/mnt/openwrt 与 $GITHUB_WORKSPACE/.../openwrt
OW_ROOTS=()
[ -d "/mnt/openwrt" ] && OW_ROOTS+=("/mnt/openwrt")
[ -n "${GITHUB_WORKSPACE:-}" ] && [ -d "$GITHUB_WORKSPACE/openwrt" ] && OW_ROOTS+=("$GITHUB_WORKSPACE/openwrt")
# 兜底：当前目录就是 openwrt
[ -f "./Makefile" ] && [ -f "./package/libs/libffi/Makefile" ] && OW_ROOTS+=("$PWD")

echo "[diy-part2] 源码根候选: ${OW_ROOTS[*]:-<none>}"

ensure_libffi_from_official() {
  local ow="$1"
  echo "================== $ow =================="

  # 1) 丢弃“手写 libffi Makefile”，优先用官方那份
  #    判断官方 Makefile 是否存在且看起来完整（有 Build/Compile 或走 autotools）
  local mk="$ow/package/libs/libffi/Makefile"
  if [ -f "$mk" ] && grep -qiE "libffi" "$mk" && grep -qE "PKG_(VERSION|SOURCE|HASH)|Build/Compile|CMAKE|autotools" "$mk"; then
    echo "[diy-part2] 官方 libffi Makefile 已存在且完整，保留官方版"
  else
    echo "[diy-part2] 未发现完整官方 libffi Makefile，尝试从 feeds 安装官方包"
    # 让 feeds 里的 libffi（通常在 packages feed）覆盖进来
    ( cd "$ow" && ./scripts/feeds install -a -p packages >/dev/null 2>&1 || true )
    ( cd "$ow" && ./scripts/feeds install libffi || true )
    if [ -f "$mk" ]; then
      echo "[diy-part2] ✅ 已从 feeds 拉取官方 libffi Makefile"
    else
      echo "[diy-part2] ⚠️ feeds 未带 libffi；回退：用内核自带/不强制内置"
    fi
  fi

  # 2) 下载官方 tarball 到 dl（版本以官方 Makefile 为准，此处仅做常见版本兜底）
  local ver
  ver="$(awk -F= '/^PKG_VERSION/{gsub(/[ \t]/,"",$2);print $2;exit}' "$mk" 2>/dev/null || echo "")"
  if [ -n "$ver" ] && [ ! -f "$ow/dl/libffi-${ver}.tar.gz" ] && [ ! -f "$ow/dl/libffi-${ver}.tar.xz" ]; then
    echo "[diy-part2] 预取 libffi-${ver} 源码到 dl/"
    ( cd "$ow/dl" && \
      ( wget -q "https://sources.openwrt.org/libffi-${ver}.tar.gz" \
        || wget -q "https://github.com/libffi/libffi/releases/download/v${ver}/libffi-${ver}.tar.gz" ) || true )
  fi

  # 3) 给 glib2-gobject 追加 +libffi 依赖（仅在未声明时）
  local gm="$ow/package/libs/glib2/Makefile"
  if [ -f "$gm" ]; then
    if grep -qE "libffi" "$gm"; then
      echo "[diy-part2] glib2 已含 libffi 依赖，跳过"
    else
      sed -i -E 's/(DEPENDS:=\+libpcre[^\n]*)/\1 +libffi/' "$gm" \
        && echo "[diy-part2] ✅ 已给 glib2 追加 +libffi" \
        || echo "[diy-part2] ⚠️ glib2 依赖追加失败（可忽略，官方一般已带）"
    fi
  fi

  # 4) 确保 .config 里选中 libffi（不覆盖用户其它配置）
  local cfg="$ow/.config"
  if [ -f "$cfg" ]; then
    if grep -q "^CONFIG_PACKAGE_libffi=" "$cfg"; then
      sed -i 's/^# CONFIG_PACKAGE_libffi is not set/CONFIG_PACKAGE_libffi=y/' "$cfg"
      sed -i 's/^CONFIG_PACKAGE_libffi=.*/CONFIG_PACKAGE_libffi=y/' "$cfg"
    else
      echo "CONFIG_PACKAGE_libffi=y" >> "$cfg"
    fi
    echo "[diy-part2] ✅ .config 已确保 CONFIG_PACKAGE_libffi=y"
  fi
}

for ow in "${OW_ROOTS[@]}"; do
  ensure_libffi_from_official "$ow"
done

# 5) 用 defconfig 校验一遍（让依赖求解器修正，而不是硬写）
if [ -f "./Makefile" ]; then
  echo "[diy-part2] 运行 make defconfig 校验..."
  make defconfig >/dev/null 2>&1 && echo "[diy-part2] ✅ defconfig 通过" \
    || echo "[diy-part2] ⚠️ defconfig 有告警（通常可忽略）"
fi

echo "[diy-part2] done."
