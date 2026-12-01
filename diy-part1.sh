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
rm -rf feeds/luci/applications/luci-app-dae
rm -rf feeds/luci/applications/luci-app-honk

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
group "预放 honk-core.bin（自动获取最新版，免 zig 工具链）"
HONK_REL_JSON=$(curl -fsSL --retry 3 "https://api.github.com/repos/daeuniverse/honk/releases?per_page=5")
[ -n "$HONK_REL_JSON" ] || die "无法获取 daeuniverse/honk 的 GitHub Releases 列表"

IFS=' ' read -r HONK_TAG HONK_URL HONK_SHA256 <<EOF
$(python3 -c '
import json, sys

releases = json.loads(sys.stdin.read())
for rel in releases:
    if rel.get("draft"):
        continue
    tag = rel.get("tag_name", "")
    # 优先匹配 stock-native-api，若未来改名则回退匹配任意 aarch64-unknown-linux-musl 的 tar.gz
    assets = [a for a in rel.get("assets", []) if "aarch64-unknown-linux-musl" in a["name"] and a["name"].endswith(".tar.gz")]
    if not assets:
        continue
    preferred = [a for a in assets if "stock-native-api" in a["name"]]
    target = preferred[0] if preferred else assets[0]
    digest = target.get("digest") or ""
    sha = digest.split(":", 1)[1] if digest.startswith("sha256:") else ""
    print(f"{tag} {target[\"browser_download_url\"]} {sha}")
    break
' <<< "$HONK_REL_JSON")
EOF

  [ -n "$HONK_URL" ] || die "未在最新 Release 中找到适配 aarch64-unknown-linux-musl 的 honk-core 压缩包"
  log "  ↓ 匹配到最新版本: $HONK_TAG"

  curl -fsSL --retry 3 -o /tmp/honk-core.tar.gz "$HONK_URL"

  # 优先使用 GitHub API 自带的 digest 校验；若无 digest 则尝试下载同名 .sha256 文件校验
  if [ -n "$HONK_SHA256" ]; then
    echo "$HONK_SHA256  /tmp/honk-core.tar.gz" | sha256sum -c -
  elif curl -fsSL --retry 3 -o /tmp/honk-core.tar.gz.sha256 "${HONK_URL}.sha256"; then
    EXPECTED_SHA=$(awk '{print $1}' /tmp/honk-core.tar.gz.sha256)
    echo "$EXPECTED_SHA  /tmp/honk-core.tar.gz" | sha256sum -c -
  else
    log "  ⚠️ 当前 Release 未提供 SHA256 摘要，跳过哈希校验"
  fi

  rm -rf /tmp/honkpkg && mkdir -p /tmp/honkpkg
  tar -xzf /tmp/honk-core.tar.gz -C /tmp/honkpkg
  core="$(find /tmp/honkpkg -type f -name honk-core -print -quit)"
  [ -n "$core" ] || die "tarball 内未找到 honk-core，release 结构可能已变"
  rm -f "$HONK_OUT"
  mkdir -p "$HONK_DIR/files"
  cp "$core" "$HONK_OUT"
  chmod +x "$HONK_OUT"

  # 同步更新 honk/Makefile 中的 PKG_VERSION，确保打包出来的软件包版本号与内核一致
  if [ -f "$HONK_DIR/Makefile" ]; then
    CLEAN_VER="${HONK_TAG#v}"
    sed -i -E "s|^PKG_VERSION:=.*|PKG_VERSION:=${CLEAN_VER}|" "$HONK_DIR/Makefile"
  fi

  log "  ✅ 已预放 honk-core.bin ($HONK_TAG, $(du -h "$HONK_OUT" | cut -f1))"
  endgroup

# ------------------------------------------------------------------
# 自动同步 daeuniverse/dae 最新 Release 版本号到 dae/Makefile
# ------------------------------------------------------------------
DAE_DIR="$PKG_DIR/dae"
if [ -f "$DAE_DIR/Makefile" ]; then
  group "更新 dae/Makefile 至官方最新 Release"
  DAE_REL_JSON=$(curl -fsSL --retry 3 "https://api.github.com/repos/daeuniverse/dae/releases?per_page=5")
  DAE_TAG=$(python3 -c '
import json, sys
for rel in json.loads(sys.stdin.read()):
    if not rel.get("draft"):
        print(rel.get("tag_name", ""))
        break
' <<< "$DAE_REL_JSON")

  if [ -n "$DAE_TAG" ]; then
    DAE_VER="${DAE_TAG#v}"
    OLD_VER=$(grep -E '^PKG_VERSION:=' "$DAE_DIR/Makefile" | cut -d'=' -f2)
    sed -i -E "s|^PKG_VERSION:=.*|PKG_VERSION:=${DAE_VER}|" "$DAE_DIR/Makefile"
    sed -i -E "s|^PKG_HASH:=.*|PKG_HASH:=skip|" "$DAE_DIR/Makefile"
    sed -i -E "s|^PKG_MIRROR_HASH:=.*|PKG_MIRROR_HASH:=skip|" "$DAE_DIR/Makefile"
    log "  ✅ dae/Makefile 版本已更新: ${OLD_VER:-未知} → ${DAE_VER}"
  else
    log "  ⚠️ 未能获取 dae 最新版本，保留 Makefile 默认版本"
  fi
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
git clone --depth=1 -b dev https://github.com/vernesong/OpenClash.git \
          feeds/luci/applications/luci-app-openclash

group "重建包索引"
# 必须连 stamp 一起删：prepare-tmpinfo 有 scan_unchanged 优化，
# stamp 不删的话索引不会真正重建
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
