#!/usr/bin/env bash
# ================================================================
# diy-part1.sh —— 拉取可选插件到 package/custom 并校验索引
#
# 运行目录：ponwrt 源码根目录（feeds 安装之后、加载 .config 之前）
# 用法：把需要的插件开关改成 true，再到 configs/<机型>.config 里
#       把对应 "# CONFIG_PACKAGE_xxx is not set" 改成 "=y"
#
# 温度由 autocore 的 /sbin/tempinfo 提供（files/sbin/tempinfo），
# ================================================================

# 严格模式 + pipefail，任何命令失败都立即退出
set -Eeuo pipefail
IFS=$'\n\t'

readonly SCRIPT_START=$(date +%s)
readonly PKG_DIR="$(pwd)/package/custom"        # 绝对路径，中途 cd 不失效
readonly PKGINFO="tmp/.packageinfo"

# ---------------------------------------------------------
# 插件开关（显式声明每一个，避免未定义变量）
# ---------------------------------------------------------
readonly ADD_AIROHA_NPU=true        # luci-app-airoha-npu（Airoha SoC 状态页）
readonly ADD_PASSWALL=false         # luci-app-passwall（含依赖源）
readonly ADD_OPENCLASH=false        # luci-app-openclash ⚠ 依赖 Ruby/Rust，编译极慢
readonly ADD_MOSDNS=false           # luci-app-mosdns + v2ray-geodata
readonly ADD_LUCKY=false            # luci-app-lucky（DDNS + socat）
readonly ADD_TAILSCALE=false        # luci-app-tailscale
readonly ADD_OPENLIST=false         # luci-app-openlist2（alist/openlist 挂载）
readonly ADD_SMARTDNS=false         # luci-app-smartdns

# ---------------------------------------------------------
# 插件清单——"开关 + 仓库 + 目录 + 分支"集中在这里
# 新增插件只需加一行，不再到处复制粘贴 if
# ---------------------------------------------------------
readonly PKG_LIST=(
  "luci-app-airoha-npu|${ADD_AIROHA_NPU}|https://github.com/luanmuc/luci-app-airoha-npu|main"
  "openwrt-passwall-packages|${ADD_PASSWALL}|https://github.com/xiaorouji/openwrt-passwall-packages|main"
  "openwrt-passwall|${ADD_PASSWALL}|https://github.com/xiaorouji/openwrt-passwall|main"
  "luci-app-mosdns|${ADD_MOSDNS}|https://github.com/sbwml/luci-app-mosdns|v5"
  "v2ray-geodata|${ADD_MOSDNS}|https://github.com/sbwml/v2ray-geodata|master"
  "luci-app-lucky|${ADD_LUCKY}|https://github.com/sirpdboy/luci-app-lucky|main"
  "luci-app-tailscale|${ADD_TAILSCALE}|https://github.com/asvow/luci-app-tailscale|main"
  "luci-app-openlist2|${ADD_OPENLIST}|https://github.com/sbwml/luci-app-openlist2|main"
  "luci-app-smartdns|${ADD_SMARTDNS}|https://github.com/pymumu/luci-app-smartdns|master"
  "smartdns|${ADD_SMARTDNS}|https://github.com/pymumu/smartdns|master"
)

log()      { echo "[$(date '+%H:%M:%S')] $*"; }
die()      { echo "::error::$*" >&2; exit 1; }
group()    { echo "::group::$*"; }
endgroup() { echo "::endgroup::"; }

# 带指数退避的重试
retry() {
  local attempts=$1 max=$2; shift 2
  while (( attempts <= max )); do
    if "$@"; then return 0; fi
    local rc=$?
    log "  ↻ 第 ${attempts}/${max} 次失败（rc=${rc}），${attempts}0s 后重试…"
    sleep $(( attempts * 10 ))
    attempts=$(( attempts + 1 ))
  done
  return 1
}

# git clone：正确处理退出码，日志写文件，失败时全量输出
clone() {
  # clone <url> <dest> [branch] [filter]
  local url="$1" dir="$2" br="${3:-}" filter="${4:---depth=1}"

  # 目录里含 .git 才算"已克隆"，半成品目录清掉重来
  if [ -d "$dir/.git" ]; then
    log "  ↷ 已存在，跳过: $dir"
    return 0
  fi
  rm -rf "$dir"

  local log_file
  log_file="$(mktemp /tmp/clone-XXXXXX.log)"
  local args=(git clone --progress $filter)
  [ -n "$br" ] && args+=(-b "$br")
  args+=("$url" "$dir")

  log "  ⤓ $(basename "$url") -> $dir"
  if ! retry 1 3 "${args[@]}" >"$log_file" 2>&1; then
    echo "--- git clone 失败，完整日志 ---" >&2
    cat "$log_file" >&2
    echo "-----------------------------------" >&2
    rm -f "$log_file"
    return 1
  fi
  rm -f "$log_file"

  if [ ! -f "$dir/Makefile" ]; then
    log "  ⚠ $dir 无根 Makefile，视为源仓库/子包容器"
  fi
  local commit
  commit=$(git -C "$dir" rev-parse --short HEAD 2>/dev/null || echo "unknown")
  log "  ✅ $(basename "$dir") @ ${commit}"
}

# ================================================================
# 主流程
# ================================================================
group "拉取可选插件 (diy-part1.sh)"
mkdir -p "$PKG_DIR"
endgroup

group "克隆插件仓库（共 ${#PKG_LIST[@]} 项清单）"
ENABLED_COUNT=0
FAILED_PKGS=()
for entry in "${PKG_LIST[@]}"; do
  IFS='|' read -r name enabled url branch <<<"$entry"
  if [ "$enabled" != "true" ]; then
    log "  ⊘ $name 未启用"
    continue
  fi
  ENABLED_COUNT=$((ENABLED_COUNT + 1))
  if ! clone "$url" "$PKG_DIR/$name" "$branch"; then
    FAILED_PKGS+=("$name")
    echo "::error::克隆失败: $name ($url)"
  fi
done
endgroup

# 特殊处理：passwall 仓库里嵌套了 luci-app-passwall2，需要剔除
if [ "$ADD_PASSWALL" = "true" ] && [ -d "$PKG_DIR/openwrt-passwall/luci-app-passwall2" ]; then
  rm -rf "$PKG_DIR/openwrt-passwall/luci-app-passwall2"
  log "  ✂ 已剔除 luci-app-passwall2"
fi

(( ${#FAILED_PKGS[@]} == 0 )) || die "以下插件克隆失败: ${FAILED_PKGS[*]}"

group "清理重复嵌套目录"
# 个别仓库会在根目录 + 同名子目录里各放一份，会把扫描打断。
while IFS= read -r mkfile; do
  pkg_dir="$(dirname "$mkfile")"
  pkg_name="$(basename "$pkg_dir")"
  nested="$pkg_dir/$pkg_name"
  if [ -d "$nested" ] && [ -f "$nested/Makefile" ]; then
    rm -rf "$nested"
    log "  ✂ 已移除重复嵌套目录: $pkg_name/$pkg_name"
  fi
done < <(find "$PKG_DIR" -mindepth 2 -maxdepth 2 -type f -name Makefile)
endgroup

# ================================================================
# 覆盖 feeds/luci 中的 dae / honk，集成 luci-app-daeuniverse
# ⚠ 必须放在「重建包索引」之前，否则 prepare-tmpinfo 扫不到，
#    defconfig 会把 .config 里的 =y 静默剔除
#
# QiuSimons 仓库结构（容器无根 Makefile，子包带 Makefile）：
#   dae/  honk/  luci-app-daeuniverse/
# 注意子包 luci-app-daeuniverse 与仓库同名，因此容器必须用
# 临时目录名 clone，子包搬完后删容器，避免"mv 目录进自身"冲突。
# ================================================================
group "集成 luci-app-daeuniverse（覆盖 feeds 中的 dae / honk）"
rm -rf feeds/luci/applications/luci-app-dae feeds/luci/applications/luci-app-honk
rm -rf feeds/packages/net/dae feeds/packages/net/honk
rm -rf package/feeds/*/dae package/feeds/*/honk package/feeds/*/luci-app-dae package/feeds/*/luci-app-honk

SRC="$PKG_DIR/.daeuniverse-src"
rm -rf "$SRC"
clone https://github.com/QiuSimons/luci-app-daeuniverse.git "$SRC" "" --depth=1

# ------------------------------------------------------------------
# buildroot 只扫 package/<feed>/<pkg>/Makefile 三层深度，
# 所有带 Makefile 的一级子包提升到 package/custom 顶层（目录名=包名）
# ------------------------------------------------------------------
promoted=0
PROMOTED_NAMES=()
for sub in "$SRC"/*/; do
  sub="${sub%/}"
  name="$(basename "$sub")"
  case "$name" in .*) continue ;; esac          # 跳过隐藏目录
  [ -f "$sub/Makefile" ] || continue
  rm -rf "$PKG_DIR/$name"
  mv "$sub" "$PKG_DIR/$name"
  log "  ⇪ 提升子包: $name"
  PROMOTED_NAMES+=("$name")
  promoted=$((promoted + 1))
done

(( promoted > 0 )) || die "daeuniverse 仓库未找到任何带 Makefile 的子包，仓库结构可能已变"

rm -rf "$SRC"
log "  ✅ 子包提升完成: ${PROMOTED_NAMES[*]}（临时容器已清理）"
endgroup

# ------------------------------------------------------------------
# 预放 honk-core.bin：自动获取最新 Release（含 pre-release）并校验哈希，
# Makefile 检测到已有产物会直接复用，跳过 zig/cargo 工具链源码编译
# ------------------------------------------------------------------
HONK_DIR="$PKG_DIR/honk"
HONK_OUT="$HONK_DIR/files/honk-core.bin"
if [ -s "$HONK_OUT" ]; then
  log "  ↷ honk-core.bin 已存在，跳过预放"
else
  group "预放 honk-core.bin（免 zig 工具链）"
  curl -fsSL --retry 3 -o /tmp/honk-core.tar.gz \
    "https://github.com/daeuniverse/honk/releases/download/v0.1.0-beta.7/honk-core-v0.1.0-beta.7-aarch64-unknown-linux-musl-stock-native-api.tar.gz"
  echo "ca14eb70689aa14c2928e1d7b73454b35005bc2f9581695e2062e3f0c4b5b4ef  /tmp/honk-core.tar.gz" | sha256sum -c -
  rm -rf /tmp/honkpkg && mkdir -p /tmp/honkpkg
  tar -xzf /tmp/honk-core.tar.gz -C /tmp/honkpkg
  core="$(find /tmp/honkpkg -type f -name honk-core -print -quit)"
  [ -n "$core" ] || die "tarball 内未找到 honk-core，release 结构可能已变"
  mkdir -p "$HONK_DIR/files"
  cp "$core" "$HONK_OUT"
  log "  ✅ 已预放 honk-core.bin ($(du -h "$HONK_OUT" | cut -f1))"
  endgroup
fi

# ------------------------------------------------------------------
# PKG_HASH 大写 SKIP 占位改为小写 skip（scripts/download.pl 只识别小写）。
# 大写 SKIP 会触发 "Cannot find appropriate hash command ..."。
# 只匹配纯占位行，不会误伤真实哈希。
# ------------------------------------------------------------------
if [ -d "$PKG_DIR/luci-app-daeuniverse" ] || [ -d "$PKG_DIR/honk" ] || [ -d "$PKG_DIR/dae" ]; then
  group "修正 daeuniverse 家族 Makefile 哈希占位"
  hash_patched=0
  for dir in "$PKG_DIR/luci-app-daeuniverse" "$PKG_DIR/honk" "$PKG_DIR/dae"; do
    [ -d "$dir" ] || continue
    while IFS= read -r -d '' mkfile; do
      if grep -qE '^[[:space:]]*PKG_(HASH|MIRROR_HASH)[[:space:]]*:?=[[:space:]]*SKIP[[:space:]]*$' "$mkfile"; then
        sed -i -E 's/^([[:space:]]*PKG_(HASH|MIRROR_HASH)[[:space:]]*:?=[[:space:]]*)SKIP[[:space:]]*$/\1skip/' "$mkfile"
        log "  ✏ 修正 $(basename "$(dirname "$mkfile")")/Makefile：PKG_*HASH SKIP → skip"
        hash_patched=$((hash_patched + 1))
      fi
    done < <(find "$dir" -type f -name Makefile -print0)
  done
  log "  ✅ Makefile 哈希占位修正: ${hash_patched} 处"
  endgroup
fi

# OpenClash update to latest version
rm -rf feeds/luci/applications/luci-app-openclash

group "集成 luci-theme-fluent（含仪表盘）"
rm -rf /tmp/luci-theme-fluent "$PKG_DIR/luci-theme-fluent" "$PKG_DIR/luci-mod-fluentdashboard"
git clone --depth=1 https://github.com/LazuliKao/luci-theme-fluent.git /tmp/luci-theme-fluent
cp -a /tmp/luci-theme-fluent/package/luci-theme-fluent "$PKG_DIR/luci-theme-fluent"
cp -a /tmp/luci-theme-fluent/package/luci-mod-fluentdashboard "$PKG_DIR/luci-mod-fluentdashboard"
rm -rf /tmp/luci-theme-fluent
log "  ✅ 已提取 luci-theme-fluent 与 luci-mod-fluentdashboard"
endgroup

group "集成 ztb666ai/ponwrt 魔改版 vantage（混合编译包）"
rm -rf feeds/luci/themes/luci-theme-vantage feeds/luci/applications/luci-app-vantage
rm -rf package/feeds/*/luci-theme-vantage package/feeds/*/luci-app-vantage*
rm -rf "$PKG_DIR/luci-theme-vantage" "$PKG_DIR/luci-app-vantage" \
  "$PKG_DIR/luci-app-vantage-aps" "$PKG_DIR/luci-app-vantage-tailscale" "$PKG_DIR/luci-app-vantage-traffic"
# 清理源码自带的 files/ 注入副本，统一改由 package/custom 打包并受 .config 控制
rm -rf files/etc/config/vantage files/etc/config/vantage_theme \
  files/usr/lib/lua/luci/i18n/vantage.zh-cn.lmo \
  files/usr/lib/lua/luci/i18n/vantage-theme.zh-cn.lmo \
  files/usr/share/luci/menu.d/luci-app-vantage.json \
  files/usr/share/rpcd/acl.d/luci-app-vantage.json \
  files/usr/share/rpcd/acl.d/luci-theme-vantage.json \
  files/usr/share/rpcd/ucode/luci.vantage \
  files/usr/share/ucode/luci/template/themes/vantage \
  files/www/luci-static/resources/menu-vantage.js \
  files/www/luci-static/resources/vantage-theme \
  files/www/luci-static/resources/vantage \
  files/www/luci-static/resources/view/vantage \
  files/www/luci-static/vantage

VANTAGE_SRC="$PKG_DIR/.vantage-ztb-src"
rm -rf "$VANTAGE_SRC"
mkdir -p "$VANTAGE_SRC"

VANTAGE_PATHS=(
  "files/etc/config/vantage"
  "files/etc/config/vantage_theme"
  "files/usr/lib/lua/luci/i18n/vantage.zh-cn.lmo"
  "files/usr/lib/lua/luci/i18n/vantage-theme.zh-cn.lmo"
  "files/usr/share/luci/menu.d/luci-app-vantage.json"
  "files/usr/share/rpcd/acl.d/luci-app-vantage.json"
  "files/usr/share/rpcd/acl.d/luci-theme-vantage.json"
  "files/usr/share/rpcd/ucode/luci.vantage"
  "files/usr/share/ucode/luci/template/themes/vantage"
  "files/www/luci-static/resources/menu-vantage.js"
  "files/www/luci-static/resources/vantage-theme"
  "files/www/luci-static/resources/vantage"
  "files/www/luci-static/resources/view/vantage"
  "files/www/luci-static/vantage"
)

if git remote get-url origin 2>/dev/null | grep -qi 'ztb666ai/ponwrt' \
  && git cat-file -e HEAD:files/etc/config/vantage_theme 2>/dev/null; then
  log "  ↷ 当前源码为 ztb666ai/ponwrt，直接从 HEAD 提取魔改版 vantage"
  git archive HEAD "${VANTAGE_PATHS[@]}" | tar -x -C "$VANTAGE_SRC"
  v_commit=$(git rev-parse --short HEAD 2>/dev/null || echo "unknown")
else
  log "  ⤓ 稀疏克隆 ztb666ai/ponwrt (master) 中的魔改版 vantage"
  rm -rf "$VANTAGE_SRC"
  retry 1 3 git clone --depth=1 --filter=blob:none --sparse --single-branch -b master \
    https://github.com/ztb666ai/ponwrt.git "$VANTAGE_SRC"
  git -C "$VANTAGE_SRC" sparse-checkout set --no-cone "${VANTAGE_PATHS[@]/#//}"
  v_commit=$(git -C "$VANTAGE_SRC" rev-parse --short HEAD 2>/dev/null || echo "unknown")
fi
log "  ✅ ztb666ai/ponwrt @ ${v_commit}"

VANTAGE_FILES="$VANTAGE_SRC/files"
[ -f "$VANTAGE_FILES/etc/config/vantage_theme" ] || die "ztb666ai/ponwrt 未找到 vantage_theme 文件"
[ -f "$VANTAGE_FILES/usr/share/rpcd/ucode/luci.vantage" ] || die "ztb666ai/ponwrt 未找到 luci.vantage 文件"

# 1) 打包 luci-theme-vantage
VTHEME_DIR="$PKG_DIR/luci-theme-vantage"
mkdir -p \
  "$VTHEME_DIR/ucode/template/themes" \
  "$VTHEME_DIR/htdocs/luci-static/resources" \
  "$VTHEME_DIR/root/etc/config" \
  "$VTHEME_DIR/root/etc/uci-defaults" \
  "$VTHEME_DIR/root/usr/share/rpcd/acl.d" \
  "$VTHEME_DIR/root/usr/lib/lua/luci/i18n"

cp -a "$VANTAGE_FILES/usr/share/ucode/luci/template/themes/vantage" "$VTHEME_DIR/ucode/template/themes/"
cp -a "$VANTAGE_FILES/www/luci-static/resources/menu-vantage.js" "$VTHEME_DIR/htdocs/luci-static/resources/"
cp -a "$VANTAGE_FILES/www/luci-static/resources/vantage-theme" "$VTHEME_DIR/htdocs/luci-static/resources/"
cp -a "$VANTAGE_FILES/www/luci-static/vantage" "$VTHEME_DIR/htdocs/luci-static/"
cp -a "$VANTAGE_FILES/etc/config/vantage_theme" "$VTHEME_DIR/root/etc/config/"
cp -a "$VANTAGE_FILES/usr/share/rpcd/acl.d/luci-theme-vantage.json" "$VTHEME_DIR/root/usr/share/rpcd/acl.d/"
cp -a "$VANTAGE_FILES/usr/lib/lua/luci/i18n/vantage-theme.zh-cn.lmo" "$VTHEME_DIR/root/usr/lib/lua/luci/i18n/"

cat > "$VTHEME_DIR/root/etc/uci-defaults/30_luci-theme-vantage" <<'EOF'
#!/bin/sh
staged=
undo() {
	for o in $staged; do
		uci -q revert "$o"
	done
	exit 1
}

new=0
if [ -z "$(uci -q get luci.themes.Vantage)" ]; then
	new=1
fi
uci -q set luci.themes.Vantage=/luci-static/vantage || undo
staged=luci.themes.Vantage

if [ "$PKG_UPGRADE" != 1 ] && [ "$new" = 1 ]; then
	uci -q set luci.main.mediaurlbase=/luci-static/vantage || undo
	staged="$staged luci.main.mediaurlbase"
fi

uci -q commit luci || undo
rm -f /etc/config/vantage_theme-opkg /etc/config/vantage_theme.apk-new
exit 0
EOF
chmod +x "$VTHEME_DIR/root/etc/uci-defaults/30_luci-theme-vantage"

cat > "$VTHEME_DIR/Makefile" <<'EOF'
include $(TOPDIR)/rules.mk

PKG_NAME:=luci-theme-vantage
PKG_VERSION:=1.0.20
PKG_RELEASE:=1
PKG_LICENSE:=GPL-3.0-or-later

LUCI_TITLE:=Vantage Theme for LuCI (ztb666ai/ponwrt)
LUCI_DEPENDS:=+luci-base
LUCI_MINIFY_CSS:=0
LUCI_MINIFY_JS:=0

define Package/luci-theme-vantage/conffiles
/etc/config/vantage_theme
endef

define Package/luci-theme-vantage/postrm
#!/bin/sh
[ "$${1:-}" != upgrade ] && [ "$${PKG_UPGRADE:-}" != 1 ] || exit 0
[ -n "$${IPKG_INSTROOT}" ] || {
	if [ "$$(uci -q get luci.main.mediaurlbase)" = "/luci-static/vantage" ]; then
		alt="$$(uci -q get luci.themes.Bootstrap)"
		[ -n "$$alt" ] || alt="$$(uci -q show luci.themes | sed -n "s|^luci\.themes\.[A-Za-z0-9_]*='\(/luci-static/[A-Za-z0-9_.-]*\)'$$|\1|p" | grep -v '^/luci-static/vantage$$' | head -n 1)"
		[ -z "$$alt" ] || uci -q set luci.main.mediaurlbase="$$alt"
	fi
	uci -q delete luci.themes.Vantage
	uci -q delete luci.main.vantage_https
	uci -q commit luci
}
exit 0
endef

# call BuildPackage - OpenWrt buildroot signature
include $(TOPDIR)/feeds/luci/luci.mk
EOF

# 2) 打包 luci-app-vantage
VAPP_DIR="$PKG_DIR/luci-app-vantage"
mkdir -p \
  "$VAPP_DIR/htdocs/luci-static/resources/view" \
  "$VAPP_DIR/root/etc/config" \
  "$VAPP_DIR/root/etc/uci-defaults" \
  "$VAPP_DIR/root/usr/share/luci/menu.d" \
  "$VAPP_DIR/root/usr/share/rpcd/acl.d" \
  "$VAPP_DIR/root/usr/share/rpcd/ucode" \
  "$VAPP_DIR/root/usr/lib/lua/luci/i18n"

cp -a "$VANTAGE_FILES/www/luci-static/resources/vantage" "$VAPP_DIR/htdocs/luci-static/resources/"
cp -a "$VANTAGE_FILES/www/luci-static/resources/view/vantage" "$VAPP_DIR/htdocs/luci-static/resources/view/"
cp -a "$VANTAGE_FILES/etc/config/vantage" "$VAPP_DIR/root/etc/config/"
cp -a "$VANTAGE_FILES/usr/share/luci/menu.d/luci-app-vantage.json" "$VAPP_DIR/root/usr/share/luci/menu.d/"
cp -a "$VANTAGE_FILES/usr/share/rpcd/acl.d/luci-app-vantage.json" "$VAPP_DIR/root/usr/share/rpcd/acl.d/"
cp -a "$VANTAGE_FILES/usr/share/rpcd/ucode/luci.vantage" "$VAPP_DIR/root/usr/share/rpcd/ucode/"
cp -a "$VANTAGE_FILES/usr/lib/lua/luci/i18n/vantage.zh-cn.lmo" "$VAPP_DIR/root/usr/lib/lua/luci/i18n/"

cat > "$VAPP_DIR/root/etc/uci-defaults/30_luci-app-vantage" <<'EOF'
#!/bin/sh
rm -f /etc/config/vantage-opkg /etc/config/vantage.apk-new
exit 0
EOF
chmod +x "$VAPP_DIR/root/etc/uci-defaults/30_luci-app-vantage"

cat > "$VAPP_DIR/Makefile" <<'EOF'
include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-vantage
PKG_VERSION:=1.0.20
PKG_RELEASE:=1
PKG_LICENSE:=GPL-3.0-or-later

LUCI_TITLE:=Vantage Dashboard for LuCI (ztb666ai/ponwrt)
LUCI_DEPENDS:=+luci-base +rpcd-mod-ucode +rpcd-mod-rrdns +ucode-mod-fs +ucode-mod-nl80211 +ucode-mod-rtnl +ucode-mod-ubus +ucode-mod-uci
LUCI_MINIFY_CSS:=0
LUCI_MINIFY_JS:=0

define Package/luci-app-vantage/conffiles
/etc/config/vantage
endef

# call BuildPackage - OpenWrt buildroot signature
include $(TOPDIR)/feeds/luci/luci.mk
EOF

rm -rf "$VANTAGE_SRC"
log "  ✅ 已生成魔改版 vantage 包: luci-theme-vantage, luci-app-vantage"
endgroup

group "集成 nikki 官方 feed"
sed -i '/^src-git[[:space:]]\+nikki[[:space:]]/d' feeds.conf.default
echo "src-git nikki https://github.com/nikkinikki-org/OpenWrt-nikki.git;main" >> feeds.conf.default
./scripts/feeds update nikki
./scripts/feeds install -a -p nikki
log "  ✅ 已注册并安装 nikki feed"
endgroup

group "集成 openwrt-fttr 与 luci-app-fttr (HM2004-DU)"
# 1) 注册并安装 openwrt-fttr 官方 feed（含 h3c-fmcs / h3c-fmcs-firmware / openwrt-fttr）
sed -i '/^src-git[[:space:]]\+fttr[[:space:]]/d' feeds.conf.default
echo "src-git fttr https://github.com/LazuliKao/openwrt-fttr.git" >> feeds.conf.default
./scripts/feeds update fttr
./scripts/feeds install -a -p fttr

# 2) 拉取 luci-app-fttr 的 package 分支（切勿使用 main 分支）
rm -rf "$PKG_DIR/luci-app-fttr"
git clone --depth=1 --single-branch --branch package \
  https://github.com/LazuliKao/luci-app-fttr.git "$PKG_DIR/luci-app-fttr"
log "  ✅ 已集成 openwrt-fttr feed 与 luci-app-fttr (package 分支)"
endgroup

group "重建包索引"
# 必须连 stamp 一起删：prepare-tmpinfo 有 scan_unchanged 优化，
# stamp 不删的话索引不会真正重建
rm -rf tmp/info/.packageinfo-* tmp/info/.files-packageinfo.mk
rm -f tmp/.packageinfo tmp/.targetinfo
rm -f tmp/info/.scan-packageinfo.stamp tmp/info/.scan-targetinfo.stamp
rm -f tmp/.config-package.in tmp/.config-target.in
make -s prepare-tmpinfo OPENWRT_BUILD= 2>&1 | tail -5 || true
[ -s "$PKGINFO" ] || die "$PKGINFO 为空，prepare-tmpinfo 失败"
log "  ✅ tmp/.packageinfo 共 $(grep -c '^Package: ' "$PKGINFO") 个包"
endgroup

group "包索引校验"
INDEX_MISS=()
for d in "$PKG_DIR"/*; do
  [ -d "$d" ] || continue
  n="$(basename "$d")"
  [ -f "$d/Makefile" ] || { log "  ⊘ $n（无根 Makefile，跳过）"; continue; }
  if grep -qx "Package: $n" "$PKGINFO"; then
    log "  ✅ $n"
  else
    log "  ❌ $n 未进索引"
    INDEX_MISS+=("$n")
    for f in "logs/package/$n/dump.txt" "logs/package/custom/$n/dump.txt"; do
      [ -f "$f" ] && { echo "===== $f ====="; tail -25 "$f"; }
    done
  fi
done
endgroup

group "必装插件硬校验"
# config 里已写 =y 的包都必须出现在索引里，否则 defconfig 会静默剔除
CRITICAL_PKGS=(luci-app-airoha-npu luci-app-daeuniverse)

[ -f feeds/luci/luci.mk ] || die "feeds/luci/luci.mk 缺失，LuCI app 无法解析"

HARD_MISS=()
for r in "${CRITICAL_PKGS[@]}"; do
  grep -qx "Package: $r" "$PKGINFO" || HARD_MISS+=("$r")
done
if (( ${#HARD_MISS[@]} > 0 )); then
  for m in "${HARD_MISS[@]}"; do
    echo "::error::必装插件 $m 未进索引，defconfig 会静默剔除 =y"
  done
  exit 1
fi
log "  ✅ 必装插件全部就绪: ${CRITICAL_PKGS[*]}"

# daeuniverse 家族三件套专项兜底（luci-app + 两个核心二进制包）
DAEU_FAMILY=(luci-app-daeuniverse dae honk)
FAM_MISS=()
for r in "${DAEU_FAMILY[@]}"; do
  grep -qx "Package: $r" "$PKGINFO" || FAM_MISS+=("$r")
done
if (( ${#FAM_MISS[@]} > 0 )); then
  for m in "${FAM_MISS[@]}"; do
    echo "::error::daeuniverse 家族包 $m 未进索引（检查目录名 / Makefile 位置 / 子包提升）"
  done
  exit 1
fi
log "  ✅ daeuniverse 家族包就绪: ${DAEU_FAMILY[*]}"
endgroup

# ================================================================
# 输出 GitHub Step Summary，Actions 页面直接看结果
# ================================================================
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "## diy-part1.sh 执行报告"
    echo ""
    echo "| 项目 | 值 |"
    echo "|---|---|"
    echo "| 启用插件 | ${ENABLED_COUNT} / ${#PKG_LIST[@]} |"
    echo "| 索引缺失 | ${INDEX_MISS[*]:-无} |"
    echo "| 必装校验 | ✅ 通过（${CRITICAL_PKGS[*]}） |"
    echo "| daeuniverse 家族 | ✅ 就绪（${DAEU_FAMILY[*]}） |"
    echo "| 耗时 | $(( $(date +%s) - SCRIPT_START ))s |"
  } >> "$GITHUB_STEP_SUMMARY"
fi

log "🎉 diy-part1.sh 执行完毕"
