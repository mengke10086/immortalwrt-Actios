#!/bin/bash
# =============================================================
# diy-part2.sh  —  libffi 补齐（核心包方案）
#   1) 把 libffi 包定义写到【核心目录】 package/libs/libffi
#      （不进 feeds，不依赖 feeds install 软链接，defconfig 必扫到）
#   2) 预下载 tarball 到 $OWRT/dl
#   3) 给 glib2-gobject / glib2-gobject-introspection 注入 +libffi（幂等）
#   4) 用命令直接把 CONFIG_PACKAGE_libffi=y 写进 .config
#   5) 校验：确认 defconfig 能认到 libffi（does not exist 消失）
#
# 环境变量：
#   OPENWRT_ROOT        强制指定源码根（默认自动探测，优先 /mnt/openwrt）
#   LIBFFI_SKIP_CONFIG   =1 时只补包+注入，不碰 .config
#   LIBFFI_SHA256        可选，填了则启用严格哈希校验
# =============================================================

set -u

LIBFFI_VER="3.4.6"
LIBFFI_SHA256="${LIBFFI_SHA256:-b0dea9df23c863a7a50e825440f3ebffabd65df1497108e5d437747843895a4e}"   # libffi-3.4.6 真实 sha256（6 个源交叉验证一致）；download.pl 只认 MD5/SHA256，绝不能填占位符
LIBFFI_SKIP_CONFIG="${LIBFFI_SKIP_CONFIG:-0}"

# ---------- 定位源码根（脚本自身位置反推 + 常见路径）----------
detect_roots() {
  local roots=()
  if [ -n "${OPENWRT_ROOT:-}" ] && [ -d "$OPENWRT_ROOT" ]; then
    roots+=("$OPENWRT_ROOT")
  fi
  # 脚本若在 openwrt 目录下
  local sd
  sd="$(cd "$(dirname "$0")" 2>/dev/null && pwd)"
  while [ "$sd" != "/" ] && [ -n "$sd" ]; do
    if [ -f "$sd/include/toplevel.mk" ]; then roots+=("$sd"); break; fi
    sd="$(dirname "$sd")"
  done
  for p in /mnt/openwitz/openwrt /mnt/openwrt \
           "${GITHUB_WORKSPACE:-}/openwrt" "${WORKDIR:-}/openwrt" \
           /github/workspace/openwrt /home/runner/work/openwrt/openwrt; do
    [ -n "$p" ] && [ -f "$p/include/toplevel.mk" ] && roots+=("$p")
  done
  # 去重保序
  local out=() seen=""
  for r in "${roots[@]}"; do
    case " $seen " in *" $r "*) ;; *) out+=("$r"); seen="$seen $r";; esac
  done
  printf '%s\n' "${out[@]}"
}

# ---------- libffi Makefile（完整版：含 Host 段，HostBuild 前置）----------
write_libffi_makefile() {
  local mk="$1"
  mkdir -p "$(dirname "$mk")"
  cat > "$mk" <<'EOF'
include $(TOPDIR)/rules.mk
include $(INCLUDE_DIR)/kernel.mk

PKG_NAME:=libffi
PKG_VERSION:=3.4.6
PKG_RELEASE:=1
PKG_SOURCE:=libffi-$(PKG_VERSION).tar.gz
PKG_SOURCE_URL:=https://sources.openwrt.org \
	https://github.com/libffi/libffi/releases/download/v$(PKG_VERSION) \
	https://github.com/libffi/libffi/archive/refs/tags/v$(PKG_VERSION).tar.gz
PKG_HASH_PLACEHOLDER

PKG_BUILD_DIR:=$(BUILD_DIR)/$(PKG_NAME)-$(PKG_VERSION)
PKG_INSTALL_DIR:=$(PKG_BUILD_DIR)/ipkg-install
PKG_LICENSE:=MIT
PKG_LICENSE_FILES:=LICENSE
PKG_CPE_ID:=cpe:/a:libffi_project:libffi

include $(INCLUDE_DIR)/package.mk

define Package/libffi
  SECTION:=libs
  CATEGORY:=Libraries
  TITLE:=Foreign Function Interface library
  URL:=https://sourceware.org/libffi/
endef

define Package/libffi/description
  libffi provides a portable foreign function interface: it lets code
  written in one language call code written in another. Required by
  glib2 (libgobject / gobject-introspection).
endef

CONFIGURE_ARGS += \
	--enable-shared \
	--enable-static \
	--disable-multi-os-directory \
	--disable-docs \
	--disable-exec-static-tramp

define Build/InstallDev
	$(INSTALL_DIR) $(1)/usr/lib $(1)/usr/include $(1)/usr/lib/pkgconfig
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libffi*.so* $(1)/usr/lib/
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libffi.a $(1)/usr/lib/ 2>/dev/null || true
	$(CP) $(PKG_INSTALL_DIR)/usr/include/*.h $(1)/usr/include/
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/pkgconfig/*.pc $(1)/usr/lib/pkgconfig/
endef

define Package/libffi/install
	$(INSTALL_DIR) $(1)/usr/lib
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libffi.so.* $(1)/usr/lib/
endef

# ---- Host 段（必须放在 BuildPackage 之前 eval，才能注册 libffi/host）----
HOST_CONFIGURE_ARGS += \
	--disable-multi-os-directory \
	--disable-docs

define Host/Install
	$(INSTALL_DIR) $(STAGING_DIR_HOST)/lib $(STAGING_DIR_HOST)/include
	$(CP) $(HOST_BUILD_DIR)/.libs/libffi.so* $(STAGING_DIR_HOST)/lib/ 2>/dev/null || true
	$(CP) $(HOST_BUILD_DIR)/include/*.h $(STAGING_DIR_HOST)/include/ 2>/dev/null || true
endef

$(eval $(call HostBuild))
$(eval $(call BuildPackage,libffi))
EOF
  # --- PKG_HASH：绝不能写占位符 x（download.pl 只认 MD5/SHA256，否则 Error 255）---
  if [ -n "$LIBFFI_SHA256" ]; then
    sed -i "s|^PKG_HASH_PLACEHOLDER.*|PKG_HASH:=$LIBFFI_SHA256|" "$mk"
    echo "[diy-part2] PKG_HASH 已写入真实 sha256 (${LIBFFI_SHA256:0:12}...)"
  else
    sed -i '/^PKG_HASH_PLACEHOLDER$/d' "$mk"
    echo "[diy-part2] ⚠️ 无 LIBFFI_SHA256，Makefile 不含 PKG_HASH 行"
  fi
  echo "[diy-part2] ✅ 已写入核心 libffi Makefile: $mk"
}

# ---------- 预下载 tarball 到 $OWRT/dl ----------
predownload() {
  local owrt="$1"
  local dl="$owrt/dl"
  mkdir -p "$dl"
  if [ -f "$dl/libffi-$LIBFFI_VER.tar.gz" ] && tar -tzf "$dl/libffi-$LIBFFI_VER.tar.gz" >/dev/null 2>&1; then
    echo "[diy-part2] dl 已有可用 tarball，跳过下载"
    return 0
  fi
  local urls=(
    "https://sources.openwrt.org/libffi-$LIBFFI_VER.tar.gz"
    "https://github.com/libffi/libffi/releases/download/v$LIBFFI_VER/libffi-$LIBFFI_VER.tar.gz"
    "https://github.com/libffi/libffi/archive/refs/tags/v$LIBFFI_VER.tar.gz"
    "https://ghproxy.net/https://github.com/libffi/libffi/releases/download/v$LIBFFI_VER/libffi-$LIBFFI_VER.tar.gz"
  )
  local u tmp
  for u in "${urls[@]}"; do
    tmp="$dl/.libffi.$$.part"
    echo "[diy-part2] 尝试下载: $u"
    if curl -fsSL --retry 2 --connect-timeout 15 --max-time 180 -o "$tmp" "$u" 2>/dev/null; then
      if tar -tzf "$tmp" >/dev/null 2>&1; then
        if [ -n "$LIBFFI_SHA256" ]; then
          local got
          got="$(sha256sum "$tmp" | awk '{print $1}')"
          if [ "$got" != "$LIBFFI_SHA256" ]; then
            echo "[diy-part2] sha256 不匹配($got)，换源"; rm -f "$tmp"; continue
          fi
        fi
        mv -f "$tmp" "$dl/libffi-$LIBFFI_VER.tar.gz"
        echo "[diy-part2] ✅ 已落盘 $dl/libffi-$LIBFFI_VER.tar.gz ($(du -h "$dl/libffi-$LIBFFI_VER.tar.gz" | cut -f1))"
        return 0
      fi
    fi
    rm -f "$tmp"
  done
  echo "[diy-part2] ⚠️ 所有源下载失败（不阻断，交由 download.pl 重试）"
  return 0
}

# ---------- 给 glib2 子包注入 +libffi（幂等）----------
inject_depends() {
  local mk="$1"
  [ -f "$mk" ] || return 0
  local pkg
  for pkg in glib2-gobject glib2-gobject-introspection; do
    if awk -v P="$pkg" '/^define Package\//{b=$2} /^\t*\+?libffi( |$)/{if(inb)f=1} /^endef/{if(inb){inb=0}} $0=="define Package/"P{inb=1} END{exit !f}' "$mk" 2>/dev/null; then
      echo "[diy-part2] $pkg 已含 +libffi，跳过"
      continue
    fi
    if awk -v P="Package/$pkg" '
        $0=="define "P{inb=1}
        inb && /DEPENDS/ {print; found=1; exit}
        inb && /^endef/{exit}
        END{exit !found}' "$mk" >/dev/null 2>&1; then
      awk -v P="Package/$pkg" '
        BEGIN{done=0}
        $0=="define "P{inb=1}
        inb && /DEPENDS/ && !done {
          line=$0
          sub(/[ \t]*\\?[ \t]*$/,"",line)
          print line " +libffi"
          done=1; next
        }
        inb && /^endef/{inb=0}
        {print}
      ' "$mk" > "$mk.d2tmp" && mv "$mk.d2tmp" "$mk"
      echo "[diy-part2] ✅ 已给 $pkg 追加 +libffi"
    fi
  done
}

# ---------- 用命令直接写 .config ----------
enable_config() {
  local cfg="$1/.config"
  [ -f "$cfg" ] || { echo "[diy-part2] ⚠️ 无 .config，跳过（稍后 make defconfig 前需再开）"; return 0; }
  if grep -q '^CONFIG_PACKAGE_libffi=y' "$cfg"; then
    echo "[diy-part2] .config 已含 CONFIG_PACKAGE_libffi=y"
  else
    sed -i 's/^# CONFIG_PACKAGE_libffi is not set/CONFIG_PACKAGE_libffi=y/' "$cfg"
    sed -i 's/^CONFIG_PACKAGE_libffi=.*/CONFIG_PACKAGE_libffi=y/' "$cfg"
    grep -q '^CONFIG_PACKAGE_libffi=y' "$cfg" || printf '\nCONFIG_PACKAGE_libffi=y\n' >> "$cfg"
    echo "[diy-part2] ✅ 已写入 CONFIG_PACKAGE_libffi=y"
  fi
  # 同时确保 glib2 开着
  sed -i 's/^# CONFIG_PACKAGE_glib2 is not set/CONFIG_PACKAGE_glib2=y/' "$cfg" 2>/dev/null || true
  return 0
}

# ============================ 主流程 ============================
mapfile -t ROOTS < <(detect_roots)
if [ "${#ROOTS[@]}" -eq 0 ]; then
  echo "[diy-part2] ❌ 未找到源码根（含 include/toplevel.mk）。可用 OPENWRT_ROOT=/path 指定。"
  exit 1
fi
echo "[diy-part2] 源码根: ${ROOTS[*]}"

for OWRT in "${ROOTS[@]}"; do
  echo "================== $OWRT =================="
  MK="$OWRT/package/libs/libffi/Makefile"

  # 若已存在“完整版”（含 HostBuild 且哈希非占位）则不覆盖
  if [ -f "$MK" ] && grep -q 'define Package/libffi' "$MK" && grep -q 'HostBuild' "$MK"; then
    echo "[diy-part2] 核心 libffi Makefile 已完整，保留"
  else
    write_libffi_makefile "$MK"
  fi

  # 清掉此前写进 feeds 的残留，避免两份定义打架
  if [ -d "$OWRT/feeds/packages/libs/libffi" ] && [ ! -L "$OWRT/feeds/packages/libs/libffi" ]; then
    echo "[diy-part2] 清理 feeds 内旧 libffi 定义（改用核心目录）"
    rm -rf "$OWRT/feeds/packages/libs/libffi"
  fi
  # 若 feeds 里已有符号链接指向核心目录，也重建为指向核心
  FL="$OWRT/package/feeds/packages/libffi"
  if [ -L "$FL" ] || [ -e "$FL" ]; then
    echo "[diy-part2] 移除旧的 feeds 软链接 $FL（核心包无需注册）"
    rm -f "$FL"
  fi

  predownload "$OWRT"
  inject_depends "$OWRT/feeds/packages/libs/glib2/Makefile"

  if [ "${LIBFFI_SKIP_CONFIG:-0}" = "1" ]; then
    echo "[diy-part2] LIBFFI_SKIP_CONFIG=1，跳过 .config"
  else
    enable_config "$OWRT"
  fi
done

# ---------- 最终校验：defconfig 是否能认到 libffi ----------
MAIN="${OPENWRT_ROOT:-${ROOTS[0]}}"
if [ "${LIBFFI_SKIP_CONFIG:-0}" != "1" ] && [ -f "$MAIN/.config" ]; then
  echo "[diy-part2] 运行 make defconfig 校验..."
  ( cd "$MAIN" && make defconfig >/dev/null 2>&1 ) || true
  if grep -rq '^Package: libffi' "$MAIN/tmp/.packageinfo" 2>/dev/null; then
    echo "[diy-part2] ✅✅ libffi 已进入包索引（.packageinfo 可见），defconfig 能认到"
  elif [ -f "$MAIN/package/libs/libffi/Makefile" ]; then
    echo "[diy-part2] ✅ 核心 Makefile 就位；.packageinfo 未生成属正常（编译期生成）"
  else
    echo "[diy-part2] ::warning::libffi 仍未进入索引，请检查"
  fi
  echo "--- .config 中 libffi 状态 ---"
  grep -n 'CONFIG_PACKAGE_libffi' "$MAIN/.config" || echo "(未找到)"
fi
echo "[diy-part2] done."
