#!/bin/sh

REPO="${REPO:-189160/luci-app-daeuniverse}"
LANGS="zh-cn zh_Hans zh_cn"
FORCE=0
GH_PROXY="${GH_PROXY:-https://ghfast.top}"
PLANFILE="/tmp/daeuniverse-plan.$$"
DECIDED="/tmp/daeuniverse-decide.$$"
PKGS=""

# 核心服务名（统一为 daeuniverse）与"本次是否更新了核心"标记（供安装后按需重启使用）
CORE_SVC="daeuniverse"
CORE_UPDATED=0
# 本次计划安装的引擎（geo 软链按需建；honk / dae 二者独立）
WANT_HONK=0
WANT_DAE=0

# 自愈：清理 /etc/apk/world 中遗留的裸路径条目。
# 更早版本的脚本用 `apk add /tmp/xxx.apk` 装包，apk 会把这条文件路径原样写进 world，
# 文件删除后每次 apk 操作都报 no such package。这里在开始前统一清除。
# 说明：当前版本写入的是 "包名><身份哈希" 约束，由下面的 world_keep 只去掉会失效的身份哈希、保留包名，
# 不在自愈段做无差别删除，以免误伤用户手工添加的 pin。
if [ -f /etc/apk/world ] && grep -q '/tmp/' /etc/apk/world 2>/dev/null; then
    sed -i '/^\/.*\.apk$/d' /etc/apk/world
    echo "ℹ 已清理 /etc/apk/world 中的失效路径条目"
fi

usage() {
    cat <<'EOF'
用法：
  curl -fsSL "https://raw.githubusercontent.com/189160/luci-app-daeuniverse/main/Auto_Install_Script.sh" | sh -s

参数：
  --repo <OWNER/REPO>   指定 Release 所在仓库（也可 export REPO=... 后运行）
  --repo=<OWNER/REPO>   同上
  --force               版本相同时也强制重装
  --no-proxy            关闭 GitHub 加速，直连下载
  --gh-proxy [URL]      指定 GitHub 加速前缀（默认 https://ghfast.top；也可 export GH_PROXY=...）
  --keep-dep            （已废弃，仅为兼容旧命令保留；不再拆包剔除依赖）
  --keep-core           （已废除）随包核心已含 native_api，原护栏前提不再成立，识别到即报错退出
  --replace-core        （已废除）同上
  -h, --help            显示本帮助
  <包名>...             指定要装的包，留空则装 honk + luci-app-daeuniverse + 中文语言包
                        （dae 按需：sh -s dae 装 dae 核心 + 界面；sh -s honk dae 两个都装）

示例：
  curl -fsSL .../Auto_Install_Script.sh | sh -s
  curl -fsSL .../Auto_Install_Script.sh | sh -s honk
  curl -fsSL .../Auto_Install_Script.sh | sh -s dae
  curl -fsSL .../Auto_Install_Script.sh | sh -s luci-app-daeuniverse
  curl -fsSL .../Auto_Install_Script.sh | sh -s -- --force
EOF
    exit 0
}

die() { echo "✗ $*"; exit 1; }
info() { echo "→ $*"; }
ok() { echo "✓ $*"; }

# GitHub 加速前缀（默认 ghfast.top，--no-proxy 或 GH_PROXY= 关闭）
gurl() {
    if [ -n "$GH_PROXY" ]; then
        printf '%s/%s' "${GH_PROXY%/}" "$1"
    else
        printf '%s' "$1"
    fi
}

while [ $# -gt 0 ]; do
    case "$1" in
        --repo|-r)     REPO="$2"; shift 2 ;;
        --repo=*)      REPO="${1#--repo=}"; shift ;;
        --force)       FORCE=1; shift ;;
        --no-proxy)    GH_PROXY=""; shift ;;
        --gh-proxy)    GH_PROXY="${2:-https://ghfast.top}"; shift 2 ;;
        --gh-proxy=*)  GH_PROXY="${1#--gh-proxy=}"; shift ;;
        --keep-dep)    shift ;;   # 兼容旧命令行：vmlinux-btf 已由 CI 断言保证，无需安装时处理
        # 已废除：随包核心现已含 native_api，原"核心不含该功能"的护栏前提不再成立。
        # 必须显式拒绝 —— 否则会落进 *) 被当成包名，给出"未找到 --keep-core 的 apk"这类误导提示。
        --keep-core|--replace-core)
                       die "$1 已废除：随包核心已含 native_api，无需再保留或替换核心；去掉该参数重跑即可。" ;;
        -h|--help)     usage ;;
        *)             PKGS="$PKGS $1"; shift ;;
    esac
done

echo "╔══════════════════════════════════════════════╗"
echo "║   luci-app-daeuniverse 一键安装（apk）       ║"
echo "╚══════════════════════════════════════════════╝"

case "$REPO" in
    ""|YOUR_OWNER/YOUR_REPO)
        die "未设置仓库。请把脚本里的 REPO 改成你的仓库，或这样运行：
     curl -fsSL .../Auto_Install_Script.sh | sh -s -- --repo OWNER/REPO" ;;
esac
echo "仓库: https://github.com/$REPO"

command -v curl >/dev/null 2>&1 || die "缺少 curl，请先安装：apk add curl"
command -v apk  >/dev/null 2>&1 || die "未检测到 apk。本仓库只发布 apk 包，请使用 OpenWrt 24.10+ / 25.x 的 apk 体系固件。"

ARCH=$(apk --print-arch 2>/dev/null)
[ -n "$ARCH" ] || die "无法获取系统架构（apk --print-arch 失败）"
echo "架构: $ARCH"

if [ ! -f /sys/kernel/btf/vmlinux ]; then
    echo "⚠ 未发现 /sys/kernel/btf/vmlinux：当前内核可能未开启 CONFIG_DEBUG_INFO_BTF。"
    echo "  honk / dae 仍能装上，但无法启动。请换用带 BTF 的内核（如官方 24.10+ 默认配置）。"
fi

# ------------------------------------------------- 获取最新 Release（不走 GitHub API，避免 403）
info "查询最新 Release ..."

# 候选 URL：先直连，再走加速站。
# 加速站只镜像 assets 下载与 /releases/latest 的重定向；releases 列表页走代理一律返回空
# （实测 2026-09-27），所以两条通道都要试，不能只靠代理。
rel_urls() {
    printf '%s\n' "https://github.com/$REPO$1"
    if [ -n "$GH_PROXY" ]; then
        printf '%s\n' "$(gurl "https://github.com/$REPO$1")"
    fi
    return 0
}

get_latest_tag() {
    for u in $(rel_urls /releases/latest); do
        loc=$(curl -fsSI --max-time 20 "$u" 2>/dev/null \
            | tr -d '\r' | sed -n 's#^[Ll]ocation: .*/releases/tag/##p')
        [ -n "$loc" ] && { printf '%s' "$loc"; return 0; }
    done
    for u in $(rel_urls /releases); do
        page=$(curl -fsSL --max-time 30 "$u" 2>/dev/null)
        loc=$(printf '%s' "$page" | grep -oE '/releases/tag/[^"?]+' | head -1 | sed 's#.*/tag/##')
        [ -n "$loc" ] && { printf '%s' "$loc"; return 0; }
    done
    return 1
}

list_assets() {
    tag="$1"
    # 直连优先、加速站兜底：加速站对 expanded_assets 这类 HTML 页可能返回空或整站不可达，
    # 而直连在多数网络可用。与 get_latest_tag 保持同一双通道策略，任一通道拿到即返回。
    for u in $(rel_urls "/releases/expanded_assets/$tag"); do
        out=$(curl -fsSL --max-time 30 "$u" 2>/dev/null \
            | grep -oE "href=\"/$REPO/releases/download/$tag/[^\"]+\.apk\"" \
            | sed "s#^href=\"/#https://github.com/#; s#\"\$##" | sort -u)
        [ -n "$out" ] && { printf '%s\n' "$out"; return 0; }
    done
    return 1
}

TAG=$(get_latest_tag) || die "获取 Release 失败，请检查网络或仓库名是否正确"
echo "最新版本: $TAG"

# 拉取 Release 的 SHA256SUMS 用于下载后的完整性校验（旧 Release 可能未附此文件，容错处理）
SUMS=""
SUMS_FILE="/tmp/daeuniverse-SHA256SUMS.$$"
for u in $(rel_urls "/releases/download/$TAG/SHA256SUMS"); do
    if curl -fsSL --max-time 30 -o "$SUMS_FILE" "$u" 2>/dev/null && [ -s "$SUMS_FILE" ]; then
        SUMS="$SUMS_FILE"
        echo "校验文件: 已取得 SHA256SUMS"
        break
    fi
done
if [ -z "$SUMS" ]; then
    rm -f "$SUMS_FILE"
    SUMS=""
    echo "⚠ 未取得 SHA256SUMS：本次跳过完整性校验（该 Release 可能未附校验文件）"
fi

URLS=$(list_assets "$TAG")
[ -n "$URLS" ] || die "Release $TAG 中没有找到 .apk 文件"

# ----------------------------------------------------------- 版本工具
strip_arch_suffix() {
    v="$1"
    for a in "$ARCH" x86_64 x86_64v3 aarch64 aarch64_generic all noarch; do
        case "$v" in *"-$a") v="${v%-$a}" ;; esac
    done
    printf '%s' "$v"
}

# 核心资产名是 PKG_VERSION 形态（honk-2026.11.25_beta7-x86_64.apk），界面/i18n 包仍是 x.y.z-rN
asset_ver() {
    f=$(basename "$1")
    n="$2"
    f=${f%.apk}
    v=${f#"$n"-}
    strip_arch_suffix "$v"
}

# 核心资产名是 PKG_VERSION 形态，而已装侧 apk 元数据是 PKG_VERSION-PKG_RELEASE
# （2026.11.25_beta7-r1）⇒ 比较前把已装侧的 -rN 剥掉
strip_rel() { printf '%s' "$1" | sed -E 's/-r[0-9]+$//'; }

apk_installed_ver() {
    apk list --installed 2>/dev/null | awk -v p="$1-" -v a="$ARCH" '
        $1 ~ "^" p {
            v=$1; sub("^" p, "", v)
            if (v ~ ("-" a "$")) v=substr(v,1,length(v)-length(a)-1)
            n=split("x86_64 x86_64v3 aarch64 aarch64_generic all noarch", ar, " ")
            for (i=1;i<=n;i++) if (v ~ ("-" ar[i] "$")) { v=substr(v,1,length(v)-length(ar[i])-1); break }
            print v; exit
        }'
}

norm_ver() { printf '%s' "$1" | tr -d '~._-'; }

# --------------------------------------------------------- 挑选包（写入 PLANFILE：每行 "URL|包名"）
# 架构标签按包名区分：dae 核心的 x86 资产标签是 x86_64v3，honk 是 x86_64，其余是 all/noarch
select_pkg() {
    pkg="$1"
    label="$ARCH"
    [ "$pkg" = "dae" ] && [ "$ARCH" = "x86_64" ] && label="x86_64v3"

    cands=$(echo "$URLS" | grep -E "/${pkg}[-_][^\"/]*\.apk$")
    [ -n "$cands" ] || return 1
    best=$(echo "$cands" | grep -i -- "$label" | head -1)
    [ -z "$best" ] && best=$(echo "$cands" | grep -Ei '[-_](all|noarch)[-_.]' | head -1)
    [ -z "$best" ] && best=$(echo "$cands" | head -1)
    echo "$best"
}

plan_has() {
    grep -q "^[^|]*|$1$" "$PLANFILE" 2>/dev/null
}

add_pkg() {
    u=$(select_pkg "$1") || u=""
    if [ -n "$u" ]; then
        echo "$u|$1" >> "$PLANFILE"
    else
        echo "⚠ 未找到 $1 的 apk，跳过"
        return 1
    fi
}

add_i18n() {
    for lang in $LANGS; do
        u=$(select_pkg "luci-i18n-daeuniverse-${lang}") || u=""
        if [ -n "$u" ]; then echo "$u|luci-i18n-daeuniverse-${lang}" >> "$PLANFILE"; return 0; fi
    done
    echo "⚠ 未找到中文语言包，界面将是英文"
    return 1
}

# 从 apk 文件名解析包名：luci-app-daeuniverse-2.0.0-r1.apk -> luci-app-daeuniverse；
# honk-2026.11.25_beta7-x86_64.apk -> honk（先剥架构、再去掉末尾以数字开头的版本段）
pkg_name_of() {
    b=$(basename "$1"); b=${b%.apk}
    b=$(strip_arch_suffix "$b")
    printf '%s' "$b" | sed -E 's/-[0-9][0-9A-Za-z._+~-]*$//'
}

# 把 apk 安装本地文件时写入的 "包名><身份哈希" 规范化为纯包名。
# 背景：apk-add(8) —— "If a file is added, a constraint against the package identity
# hash will be add"；.apk 文件删除后该约束即失效，后续 apk 操作都报 no such package。
# 也不用 --force-broken-world（那会无差别删约束直到可求解，风险更大）。
# 不能整行删除 —— 那一行是包在 /etc/apk/world（期望状态）里的成员身份，
# 删掉后包会退出期望状态，其后任何一次 apk add 都会把它当作非期望状态收敛掉。
# 只去掉会失效的身份哈希即可。
world_keep() {
    n="$1"
    [ -n "$n" ] || return 0
    [ -f /etc/apk/world ] || return 0
    if grep -qxF "$n" /etc/apk/world 2>/dev/null; then
        sed -i "\|^${n}><|d" /etc/apk/world 2>/dev/null || true
    else
        sed -i "\|^${n}><|s|^${n}><.*|${n}|" /etc/apk/world 2>/dev/null || true
    fi
}

install_local_apk() {
    f="$1"
    [ -f "$f" ] || return 1
    n=$(pkg_name_of "$f")

    # 安装前先规范化同名残留约束，避免失效的身份哈希约束让整个事务失败
    world_keep "$n"

    # </dev/null：本函数是在 `while read ... < "$DECIDED"` 里被调的，
    # 若 apk 去读 stdin（交互提示等）会把待装清单后面的行吃掉
    if ! apk add --allow-untrusted "$f" </dev/null; then
        echo "  ✗ $(basename "$f") 安装失败，请看上面的 apk 报错"
        return 1
    fi

    # 装完即规范化：apk 会把 "包名><身份哈希" 约束写进 world，留着 hash 下次会报 no such package
    world_keep "$n"
    ok "$(basename "$f") 安装完成"
    return 0
}

# 用 Release 的 SHA256SUMS 校验下载到的文件（纯 shell 解析，不依赖 awk）。
# 未取得校验文件、或校验文件里没有该文件名时跳过（见上方 SUMS 处理）。
verify_sha256() {
    f="$1"
    name=$(basename "$f")
    [ -n "$SUMS" ] || return 0

    want=""
    while read -r h n; do
        # 兼容 sha256sum 清单里的 "./" 前缀与二进制模式的 "*" 前缀
        n="${n#\*}"
        n="${n#./}"
        [ "$n" = "$name" ] && { want="$h"; break; }
    done < "$SUMS"

    if [ -z "$want" ]; then
        echo "  ⚠ SHA256SUMS 中未列出 $name，跳过校验"
        return 0
    fi

    got=$(sha256sum "$f" 2>/dev/null | cut -d' ' -f1)
    if [ "$got" != "$want" ]; then
        echo "  ✗ $name SHA256 校验失败（期望 $want / 实际 $got）"
        return 1
    fi
    echo "  ✓ $name SHA256 校验通过"
    return 0
}

install_url() {
    url="$1"
    [ -n "$url" ] || return 1
    file=$(basename "$url")
    info "下载 $file"
    # 直连优先、加速站兜底：与取列表/取校验文件同一策略，避免某站点网络下加速站不可达导致下载失败。
    ok=0
    for u in "$url" "$(gurl "$url")"; do
        [ -n "$u" ] || continue
        if curl -fsSL --max-time 300 --retry 2 -o "/tmp/$file" "$u"; then ok=1; break; fi
    done
    [ "$ok" = 1 ] || { echo "✗ 下载失败"; return 1; }

    verify_sha256 "/tmp/$file" || { rm -f "/tmp/$file"; return 1; }

    echo "  ⬇ 安装 $file"
    install_local_apk "/tmp/$file" || { rm -f "/tmp/$file"; return 1; }
    return 0
}

# --------------------------------------------------------- 更新核心后按需重启
# 仅当本次确实安装/更新了核心包（honk/dae 任一），且服务已启用时才接管重启：
#   - 已启用且正在运行 -> 重启，让新版本生效
#   - 已启用但未运行   -> 启动，让新版本生效
#   - 未启用（多为全新安装、尚未配置节点）-> 不自动启动，避免启动一个没配好节点的核心而报错
# 前提检查用 OpenWrt procd 的 enabled/running，不做无差别启动。
restart_core_if_needed() {
    [ "$CORE_UPDATED" -eq 1 ] || return 0
    initscript="/etc/init.d/$CORE_SVC"
    [ -x "$initscript" ] || return 0

    if ! "$initscript" enabled >/dev/null 2>&1; then
        echo "  ℹ $CORE_SVC 尚未启用，跳过自动重启（配置并启用后才会运行新版本）"
        return 0
    fi

    running=0
    "$initscript" running >/dev/null 2>&1 && running=1
    if [ "$running" -eq 1 ]; then
        echo "  ↻ $CORE_SVC 正在运行，重启以应用新核心 ..."
    else
        echo "  ↻ $CORE_SVC 已启用但未运行，启动以应用新核心 ..."
    fi
    if "$initscript" restart; then
        ok "$CORE_SVC 已应用新版本"
    else
        echo "⚠ $CORE_SVC 重启失败，请检查配置与日志：logread | grep $CORE_SVC"
    fi
}

# --------------------------------------------------------- 计算待装清单
: > "$PLANFILE"; : > "$DECIDED"

add_pkg_nodup() {
    plan_has "$1" && return 0
    add_pkg "$1"
}

if [ -n "$PKGS" ]; then
    for p in $PKGS; do
        case "$p" in
            honk) WANT_HONK=1 ;;
            dae)  WANT_DAE=1 ;;
        esac
    done
    for p in $PKGS; do
        add_pkg_nodup "$p"
    done
    # 指定了核心（honk/dae）时，补统一界面 + 中文语言包；只装界面（luci-app-daeuniverse）则不补
    if [ "$WANT_HONK" -eq 1 ] || [ "$WANT_DAE" -eq 1 ]; then
        add_pkg_nodup luci-app-daeuniverse
        add_i18n
    fi
else
    # 默认只装 honk 核心（主力引擎）+ 统一界面；dae 按需（sh -s dae）。
    WANT_HONK=1
    add_pkg honk
    add_pkg luci-app-daeuniverse
    add_i18n
fi

if [ ! -s "$PLANFILE" ]; then die "没有可安装的包"; fi

echo ""
echo "版本检查："
echo "  本地已装  vs  最新 Release"
while IFS='|' read -r u n; do
    [ -n "$u" ] || continue
    newv=$(asset_ver "$u" "$n")
    oldv=$(apk_installed_ver "$n")
    # 核心资产名是 PKG_VERSION 形态，已装侧 apk 元数据是 PKG_VERSION-PKG_RELEASE ⇒ 两侧都剥 -rN。
    # 两侧都剥是为了兼容「资产名仍带 -rN」的既发 Release（改名只对之后发布的资产生效）。
    case "$n" in
        honk|dae)
            newv=$(strip_rel "$newv"); oldv=$(strip_rel "$oldv")
            ;;
    esac
    if [ -n "$oldv" ] && [ "$(norm_ver "$oldv")" = "$(norm_ver "$newv")" ] && [ "$FORCE" -eq 0 ]; then
        echo "  · $n  $oldv == $newv  已是最新，跳过"
        # 已安装却可能不在 /etc/apk/world（旧版本脚本曾整行删除 world 条目）：补登记回去。
        # 否则该包已退出「期望状态」，之后任何一次 apk add 都会把它连带清除。
        if [ -f /etc/apk/world ] && ! grep -qxF "$n" /etc/apk/world 2>/dev/null; then
            echo "$n" >> /etc/apk/world
            echo "    ↑ 该包此前不在 /etc/apk/world，已补登记"
        fi
    else
        echo "  · $n  ${oldv:-未安装} → $newv"
        echo "$u|$n" >> "$DECIDED"
    fi
done < "$PLANFILE"
echo ""

if [ ! -s "$DECIDED" ]; then
    echo "✅ 所有包已是最新版本，无需操作（--force 可强制重装）"
    rm -f "$PLANFILE" "$DECIDED"
    exit 0
fi

echo "即将安装："
while IFS='|' read -r u n; do echo "  · $(basename "$u")"; done < "$DECIDED"
echo ""

FAILED=""
while IFS='|' read -r u n; do
    if install_url "$u"; then
        case "$n" in
            honk|dae) CORE_UPDATED=1 ;;
        esac
    else
        FAILED="$FAILED $(basename "$u")"
    fi
done < "$DECIDED"
rm -f "$PLANFILE" "$DECIDED"

# 卸载旧界面包：luci-app-honk / luci-app-dae 已被 luci-app-daeuniverse 替代。
# 核心包（honk/dae）在 /etc/apk/world 里独立登记，卸载界面包不会连带删核心。
echo ""
for op in luci-app-honk luci-app-dae luci-i18n-honk-zh-cn luci-i18n-dae-zh-cn; do
    if apk list --installed 2>/dev/null | grep -q "^${op} "; then
        info "卸载旧界面包 ${op} ..."
        apk del "$op" >/dev/null 2>&1 || true
    fi
done

echo ""
info "刷新 LuCI 缓存 ..."
rm -rf /tmp/luci-indexcache /tmp/luci-modulecache 2>/dev/null
/etc/init.d/rpcd restart    >/dev/null 2>&1
/etc/init.d/uhttpd restart  >/dev/null 2>&1

echo ""
info "准备 geo 数据（/usr/share/v2ray）..."
# honk 与 dae 都经 DAE_LOCATION_ASSET=/usr/share/v2ray 直读 v2ray-geoip/geosite 的原生位置，
# 不再建 /usr/share/honk、/usr/share/dae 软链。缺数据时补装，不建链。
if [ ! -f /usr/share/v2ray/geoip.dat ] || [ ! -f /usr/share/v2ray/geosite.dat ]; then
    info "缺少 geo 数据，尝试自动补装 v2ray-geoip / v2ray-geosite ..."
    if ! apk add --allow-untrusted v2ray-geoip v2ray-geosite >/dev/null 2>&1; then
        echo "⚠ 源中无法安装 v2ray-geoip / v2ray-geosite；若规则用到 geoip:/geosite:，"
        echo "  请确认软件源包含这两个包（apk search -x v2ray-geoip v2ray-geosite）后重试。"
    fi
fi
if [ -f /usr/share/v2ray/geoip.dat ] && [ -f /usr/share/v2ray/geosite.dat ]; then
    ok "geo 数据就绪（/usr/share/v2ray）"
else
    echo "⚠ 仍然缺少 geo 数据；未配置 geoip:/geosite: 规则时可忽略本提示。"
fi

echo ""
info "核心已更新，按服务启用状态决定是否重启 ..."
restart_core_if_needed

echo ""
if [ -n "$FAILED" ]; then
    echo "✗ 以下包安装失败：$FAILED"
    exit 1
fi
echo "✅ 完成！"
echo ""
echo "下一步："
echo "  1. LuCI 界面：服务 → DAE Universe（若看不到请清浏览器缓存或重新登录）"
echo "  2. 命令行启用：uci set daeuniverse.config.enabled=1; uci set daeuniverse.config.core=honk; uci commit daeuniverse; /etc/init.d/daeuniverse start"
echo "  3. geo 数据缺失时会自动补装 v2ray-geoip/v2ray-geosite 并建好软链"
echo "  4. 首次使用请先在 Node Settings 页签（或 /etc/daeuniverse/honk/config.d/node.dae、/etc/daeuniverse/dae/config.d/node.dae）"
echo "     把示例节点/订阅替换成自己的，再启用服务，否则核心会拒绝启动"
