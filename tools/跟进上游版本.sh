#!/usr/bin/env bash
# 跟进上游 RustDesk 版本 —— 只在用户明确要升级基线版本时才跑。不是日常流程。
#
# 分工（别弄反）：
#   tools/重新出包.sh      改完 Dart/文案想重新出 APK，不碰 git、不碰上游 —— 日常用这个
#   tools/检查APK.py       只自检一个已存在的 APK
#   tools/跟进上游版本.sh  仅当上游出了新版本且确实要跟：拉 tag → 重放定制提交 → 再调上面的出包脚本
#
# 用法：
#   tools/跟进上游版本.sh [选项] <目标版本>        # 例：tools/跟进上游版本.sh 1.5.6
#
# 它做的事（等价于手工升级 1.5.0 → 1.5.5 的全过程）：
#   1 前置检查：工作区干净、上游 remote、toolchain 是否就位
#   2 拉上游 tag（直连失败自动改走本机代理）
#   3 探测基线分支（版本号最高的 ryh* 分支），算出要重放的定制提交
#   4 从 tag 建 ryh-<目标版本>，逐个 cherry-pick -x；冲突就停下给指引
#   5 同步 libs/hbb_common 子模块到新 tag 记录的 commit
#   6 委托 tools/重新出包.sh 拉官方 APK、重生成 bridge、出包并自检
#   7 汇总；加 --push 才推送分支
#
# 选项：
#   --from <分支>   指定基线定制分支（默认：版本号低于目标且最高的 ryh* 分支）
#   --branch <名>   指定要建的新分支（默认 ryh-<目标版本>）
#   --no-build      只做到代码层，不出包（想先看冲突时很有用）
#   --no-verify     跳过产物自检
#   --skip <sha>    不重放某个提交（可重复）
#   --resume        手工解完冲突后接着跑
#   --push          完成后推送分支（默认不推）
#   --proxy <地址>  覆盖默认代理 127.0.0.1:7897；--no-proxy 完全不用代理
#   --dry-run       只打印计划
#
# 约定（这个脚本依赖的前提，改定制时请保持）：
#   * 定制层只放在 ryh* 分支的提交里，Rust 内核零改动，src/lang/ 保持与上游一致
#   * 文案不要写进 src/lang/*.rs —— 官方 librustdesk.so 里查不到 fork 新增的键，
#     写了也不会生效；要加文案就加在 Dart 侧（见 flutter/lib/mobile/widgets/fork_i18n.dart）
#   * 官方 so 与 generated_bridge.dart 必须同版本，出包脚本会强制校验
#
set -euo pipefail

DEFAULT_PROXY="127.0.0.1:7897"
TOOLCHAIN_DIR="C:/Project/toolchain"

cd "$(dirname "$0")/.."
ROOT="$PWD"

usage() { awk 'NR>1 { if ($0 ~ /^#/) { sub(/^# ?/, ""); print; next } exit }' "$0"; }

# 构建 + 自检：一律委托 tools/重新出包.sh，避免两处各写一份链路
build_and_verify() {
    mkdir -p "$ROOT/build"
    local args=()
    [ "$DO_VERIFY" = 1 ] || args+=(--no-verify)
    if [ "$USE_PROXY" = 1 ] && [ -n "$PROXY" ]; then
        args+=(--proxy "$PROXY")
    else
        args+=(--no-proxy)
    fi
    [ -n "${APK_PATH:-}" ] && args+=(--apk "$APK_PATH")
    if ! ./tools/重新出包.sh "${args[@]}" 2>&1 | tee "$ROOT/build/跟进-$TARGET-构建.log" | tail -20; then
        die "出包失败，看 build/跟进-$TARGET-构建.log"
    fi
    BUILT="$(ls -t "$ROOT"/build/RestDesk-"$TARGET"-arm64-custom-release.apk 2>/dev/null | head -1)"
    [ -n "$BUILT" ] || die "没有 $TARGET 的产物，看 build/跟进-$TARGET-构建.log"

    # 重新解析后的锁文件提交上去（保持工作区干净，便于下次跟进）
    if ! git diff --quiet flutter/pubspec.lock 2>/dev/null; then
        git add flutter/pubspec.lock
        git commit -q -m "chore(flutter): pubspec.lock 随本机 pub 解析（$TARGET）"
        ok "已提交 pubspec.lock 重解析结果"
    fi

    say "完成"
    echo "   分支    $NEW_BRANCH（HEAD $(git rev-parse --short HEAD)）"
    echo "   产物    $BUILT"
    if [ -n "${BASE_BRANCH:-}" ]; then
        echo "   旧定制分支 $BASE_BRANCH 保持不动，回退只需 git checkout $BASE_BRANCH"
    fi
    if [ "$DO_PUSH" = 1 ]; then
        say "推送 origin"
        timeout 180 git push origin "$NEW_BRANCH"             && ok "已推送 origin/$NEW_BRANCH" || warn "推送失败，稍后手工 git push origin $NEW_BRANCH"
    else
        echo "   没推送。确认无误后：git push origin $NEW_BRANCH"
    fi
    echo
    echo "以后只改 Dart 想重新出包，用 tools/重新出包.sh，不必再跟上游。"
}

# ---------- 参数 ----------
TARGET=""; BASE_BRANCH=""; NEW_BRANCH=""; PROXY="$DEFAULT_PROXY"; USE_PROXY=1
DO_BUILD=1; DO_VERIFY=1; DO_PUSH=0; DRY_RUN=0; RESUME=0; SKIP_LIST=""; APK_PATH=""
while [ $# -gt 0 ]; do
    case "$1" in
        --from)        BASE_BRANCH="$2"; shift 2 ;;
        --branch)      NEW_BRANCH="$2"; shift 2 ;;
        --proxy)       PROXY="$2"; shift 2 ;;
        --no-proxy)    USE_PROXY=0; shift ;;
        --no-build)    DO_BUILD=0; shift ;;
        --no-verify)   DO_VERIFY=0; shift ;;
        --push)        DO_PUSH=1; shift ;;
        --dry-run)     DRY_RUN=1; shift ;;
        --resume)      RESUME=1; shift ;;
        --skip)        SKIP_LIST="${SKIP_LIST:+$SKIP_LIST,}$2"; shift 2 ;;
        --apk)         APK_PATH="$2"; shift 2 ;;
        -h|--help)     usage; exit 0 ;;
        -*)            echo "未知选项：$1"; usage; exit 2 ;;
        *)             TARGET="$1"; shift ;;
    esac
done

say()  { printf '\n\033[1m== %s\033[0m\n' "$*"; }
ok()   { printf '   ✓ %s\n' "$*"; }
warn() { printf '   ! %s\n' "$*"; }
die()  { printf '\n\033[31m✗ %s\033[0m\n' "$*"; exit 1; }

# ---------- 通用：直连优先，失败回退代理 ----------
export GIT_TERMINAL_PROMPT=0

git_up() { # git <args...> against upstream, retrying through the proxy
    local proxy_args=()
    [ "$USE_PROXY" = 1 ] && [ -n "$PROXY" ] && proxy_args=(-c "http.proxy=http://$PROXY" -c "https.proxy=http://$PROXY")
    if git "$@" >/dev/null 2>&1; then return 0; fi
    if [ ${#proxy_args[@]} -gt 0 ]; then
        warn "直连没通，改走代理 $PROXY 重试"
        git "${proxy_args[@]}" "$@"
        return $?
    fi
    git "$@"
}

fetch_url() { # <url> <outfile>
    local url="$1" out="$2"
    if curl -fL --retry 2 -m 600 -o "$out" "$url" >/dev/null 2>&1; then return 0; fi
    if [ "$USE_PROXY" = 1 ] && [ -n "$PROXY" ]; then
        warn "直连下载失败，改走代理 $PROXY 重试"
        curl -fL --retry 2 -m 600 -x "http://$PROXY" -o "$out" "$url"
        return $?
    fi
    return 1
}

git_try_out() { # 须要 stdout 的 git 命令：直连优先，空结果再走代理
    local out="" proxy_args=()
    [ "$USE_PROXY" = 1 ] && [ -n "$PROXY" ] && proxy_args=(-c "http.proxy=http://$PROXY" -c "https.proxy=http://$PROXY")
    out="$(git "$@" 2>/dev/null || true)"
    if [ -z "$out" ] && [ ${#proxy_args[@]} -gt 0 ]; then
        out="$(git "${proxy_args[@]}" "$@" 2>/dev/null || true)"
    fi
    printf '%s' "$out"
}

fetch_tag() { # <tag> —— 浅拉一个 tag（含其 tree）
    local t="$1"
    if git rev-parse -q --verify "refs/tags/$t^{commit}" >/dev/null; then
        ok "tag $t 已在本地"
        return 0
    fi
    say "拉取上游 tag $t"
    git_up fetch --depth=1 upstream "refs/tags/$t:refs/tags/$t"
    git rev-parse -q --verify "refs/tags/$t^{commit}" >/dev/null || die "tag $t 拉取失败"
    ok "tag $t @ $(git rev-parse --short "refs/tags/$t^{commit}")"
}

ver_lt() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" = "$1" ]; }

# .gitignore 冲突：两边规则都要，按并集合（行序不影响语义）
merge_ignore_union() {
    local tmp; tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' RETURN
    git show :1:.gitignore > "$tmp/base"  2>/dev/null || : > "$tmp/base"
    git show :2:.gitignore > "$tmp/ours"  2>/dev/null || : > "$tmp/ours"
    git show :3:.gitignore > "$tmp/theirs" 2>/dev/null || : > "$tmp/theirs"
    cp "$tmp/ours" "$tmp/out"
    git merge-file --union "$tmp/out" "$tmp/base" "$tmp/theirs" >/dev/null 2>&1 || {
        # --union 失败时退回“上游 + 本地新增行”
        cat "$tmp/theirs" > "$tmp/out"
        comm -23 <(sort -u "$tmp/ours") <(sort -u "$tmp/theirs") >> "$tmp/out"
    }
    cp "$tmp/out" .gitignore
}

branch_version() { git show "$1:Cargo.toml" 2>/dev/null | sed -n 's/^version = "\([^"]*\)"/\1/p' | head -1; }

pick_base_branch() {
    local best="" bestv="" v
    for b in $(git for-each-ref --format='%(refname:short)' refs/heads | grep -E '^ryh'); do
        [ "$b" = "$NEW_BRANCH" ] && continue
        v="$(branch_version "$b")"
        [ -z "$v" ] && continue
        ver_lt "$v" "$TARGET" || continue
        if [ -z "$bestv" ] || ver_lt "$bestv" "$v"; then bestv="$v"; best="$b"; fi
    done
    [ -n "$best" ] || die "找不到版本号低于 $TARGET 的 ryh* 定制分支；用 --from <分支> 指定基线"
    BASE_BRANCH="$best"; BASE_VERSION="$bestv"
}

[ -n "$TARGET" ] || { usage; exit 2; }
case "$TARGET" in [0-9]*) ;; *) die "目标版本要写成 x.y.z，比如 1.5.6" ;; esac
NEW_BRANCH="${NEW_BRANCH:-ryh-$TARGET}"

say "第 0 步：前置检查"
git remote get-url upstream >/dev/null 2>&1 || git remote add upstream https://github.com/rustdesk/rustdesk.git \
    || die "没有 upstream remote，手工加：git remote add upstream https://github.com/rustdesk/rustdesk.git"
if [ "$RESUME" != 1 ]; then
    [ -n "$(git status --porcelain -uno)" ] && die "工作区有未提交的改动（已跟踪文件），先提交或 stash 再跑"
fi
[ "$(git rev-parse -q --verify "refs/tags/$TARGET^{commit}" >/dev/null && echo yes || echo no)" = yes ] || \
    warn "本地还没有 tag $TARGET，稍后拉取"
if [ "$RESUME" != 1 ] && git rev-parse -q --verify "refs/heads/$NEW_BRANCH" >/dev/null; then
    die "分支 $NEW_BRANCH 已存在。要重跑：先切到别的分支（git switch master 或旧的 ryh-* 分支），再 git branch -D $NEW_BRANCH；中断后接着跑用 --resume"
fi
if [ -z "$BASE_BRANCH" ]; then pick_base_branch; else BASE_VERSION="$(branch_version "$BASE_BRANCH")"; fi
[ -n "$BASE_VERSION" ] || die "分支 $BASE_BRANCH 的 Cargo.toml 里没有 version"
ver_lt "$BASE_VERSION" "$TARGET" || die "$BASE_BRANCH 基线是 $BASE_VERSION，不低于目标 $TARGET"
if [ "$DO_BUILD" = 1 ]; then
    [ -x "/c/Project/toolchain/flutter/bin/flutter.bat" ] || [ -d "$TOOLCHAIN_DIR/flutter" ] || warn "没找到 flutter，构建步骤可能失败"
    [ -f "$ROOT/tools/重新出包.sh" ] || die "缺少 tools/重新出包.sh（出包与自检都委托给它）"
fi
ok "基线分支 $BASE_BRANCH（$BASE_VERSION） → 目标 $TARGET，新分支 $NEW_BRANCH"

# 待重放的定制提交
fetch_tag "$BASE_VERSION"
COMMITS="$(git rev-list --reverse "$BASE_VERSION..$BASE_BRANCH" | tr '\n' ' ')"
[ -n "${COMMITS// /}" ] || die "$BASE_BRANCH 相对 tag $BASE_VERSION 没有定制提交"

say "要重放的定制提交"
PLAN=""
for c in $COMMITS; do
    short="$(git rev-parse --short "$c")"; subj="$(git log -1 --format=%s "$c")"
    files="$(git show --name-only --format= "$c" | tr '\n' ' ')"
    case ",$SKIP_LIST," in *",$short,"*|*",$c,"*) warn "按 --skip 跳过 $short $subj"; continue ;; esac
    # 只改 pubspec.lock 的提交不重放：锁文件跟着新上游 + 本机 pub 重新解析更可靠
    if [ "$(git show --name-only --format= "$c" | wc -l)" = 1 ] \
       && [[ "$files" == *"flutter/pubspec.lock"* ]]; then
        warn "跳过 $short $subj（锁文件稍后由 flutter pub get 重解析）"
        continue
    fi
    printf '   %-9s %s\n' "$short" "$subj"
    PLAN="$PLAN $c"
done

if [ "$DRY_RUN" = 1 ]; then
    if ! git rev-parse -q --verify "refs/tags/$TARGET^{commit}" >/dev/null; then
        probe="$(git_try_out ls-remote --tags upstream "refs/tags/$TARGET")"
        if [ -n "$probe" ]; then
            echo "   tag $TARGET 上游已存在（本地还没拉，正式跑时会自动拉）"
        else
            warn "上游没有 tag $TARGET——先确认版本号再说（上游最新的几个：$(git_try_out ls-remote --tags upstream | awk -F/ 'NF>2{print $NF}' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -V -u | tail -4 | tr '\n' ' ')）"
        fi
    fi
    say "dry-run：不改动仓库。计划 = 从 $TARGET 建 $NEW_BRANCH，重放 $(echo $PLAN | wc -w) 个提交，然后$([ "$DO_BUILD" = 1 ] && echo 出包+自检 || echo 停在代码层)"
    exit 0
fi

if [ "$RESUME" != 1 ]; then
    say "建分支 $NEW_BRANCH"
    fetch_tag "$TARGET"
    git checkout -q -b "$NEW_BRANCH" "refs/tags/$TARGET"
    ok "HEAD = $(git log -1 --oneline)"
fi

cherry_pick_all() {
    local c short subj conflicted
    for c in $PLAN; do
        short="$(git rev-parse --short "$c")"; subj="$(git log -1 --format=%s "$c")"
        APPLIED="$(git log --format=%B HEAD 2>/dev/null || true)"
        case "$APPLIED" in *"cherry picked from commit $c"*)
                ok "已在分支上 $short $subj（自动跳过）"
                continue ;;
        esac
        if git cherry-pick -x "$c" >/dev/null 2>&1; then
            ok "重放 $short $subj"
            continue
        fi
        conflicted="$(git diff --name-only --diff-filter=U)"
        if [ "$conflicted" = "flutter/pubspec.lock" ]; then
            # 锁文件不值得手解：取目标 tag 的版本，背后交给 flutter pub get 重解析
            git checkout --ours flutter/pubspec.lock && git add flutter/pubspec.lock
            git -c core.editor=true cherry-pick --continue >/dev/null 2>&1 \
                || die "pubspec.lock 自动消解后 cherry-pick 仍未完成，请 git status 查看"
            ok "重放 $short $subj（pubspec.lock 冲突自动取上游）"
            continue
        fi
        if [ "$conflicted" = ".gitignore" ] && merge_ignore_union; then
            git add .gitignore
            git -c core.editor=true cherry-pick --continue >/dev/null 2>&1 \
                || die ".gitignore 自动合后 cherry-pick 仍未完成，请 git status 查看"
            ok "重放 $short $subj（.gitignore 按并集自动合）"
            continue
        fi
        nonlang="$(printf '%s\n' "$conflicted" | grep -vc '^src/lang/' || true)"
        if [ -n "$conflicted" ] && [ "$nonlang" = 0 ]; then
            # 语言键写进 src/lang/ 在官方 so 里不会生效，这种改动一律不往上游跟
            git checkout --ours -- src/lang && git add src/lang
            git -c core.editor=true cherry-pick --continue >/dev/null 2>&1 \
                || die "src/lang 自动取上游后 cherry-pick 仍未完成，请 git status 查看"
            warn "重放 $short $subj：src/lang 的定制冲突已取上游版本（官方 so 里本来就不生效）"
            warn "   该提交里没冲突的语言键仍会被带进来，稍后可 git checkout $TARGET -- src/lang 清掉"
            continue
        fi
        warn "重放 $short $subj 冲突"
        git status --short | sed 's/^/      /'
        extra_flag=""
        [ "$DO_BUILD" = 0 ] && extra_flag=" --no-build"
        die "冲突没解决（标 UU 的文件需要手工合）。
   处理完：git add -A && git cherry-pick --continue
   然后续跑（已重放的提交会自动跳过）：
      tools/跟进上游版本.sh --resume --from $BASE_BRANCH$extra_flag $TARGET
   或者放弃：git cherry-pick --abort && git checkout $BASE_BRANCH && git branch -D $NEW_BRANCH"
    done
}

if [ "$RESUME" = 1 ]; then
    say "续跑 $NEW_BRANCH"
    git rev-parse -q --verify "refs/heads/$NEW_BRANCH" >/dev/null || die "分支 $NEW_BRANCH 不存在，先正常跑一次"
    [ "$(git rev-parse --abbrev-ref HEAD)" = "$NEW_BRANCH" ] || git checkout -q "$NEW_BRANCH"
    ok "HEAD = $(git log -1 --oneline)"
    if git rev-parse -q --verify CHERRY_PICK_HEAD >/dev/null; then
        [ -n "$(git diff --name-only --diff-filter=U)" ] && die "还有未解决的冲突文件，先 git add 再 --continue"
        git -c core.editor=true cherry-pick --continue >/dev/null 2>&1 || warn "序列里还有后续提交，下面逐个重放"
        ok "接上了中断的 cherry-pick"
    fi
fi

say "重放定制提交"
cherry_pick_all

# 锁文件统一取上游版本，交给 build 脚本里的 pub get 重解析
say "对齐 pubspec.lock"
git checkout "$TARGET" -- flutter/pubspec.lock 2>/dev/null && ok "pubspec.lock 取上游 $TARGET" || warn "没有 flutter/pubspec.lock，跳过"

# 子模块
say "同步子模块"
git submodule sync --quiet >/dev/null 2>&1 || true
if git_up submodule update --init --depth=1 libs/hbb_common; then
    ok "libs/hbb_common @ $(git submodule status libs/hbb_common | awk '{print $1}' | tr -d ' +-')"
else
    warn "子模块同步失败（只影响 cargo metadata，不影响 Dart 出包）"
fi

# 与上游的差异应当只剩定制层；src/lang 必须干净
say "检查定制面"
LANGDIFF="$(git diff --name-only "refs/tags/$TARGET"..HEAD -- src/lang | wc -l)"
if [ "$LANGDIFF" = 0 ]; then ok "src/lang/ 与上游零差异"; else warn "src/lang/ 出现 $LANGDIFF 个改动文件（官方 so 里不会生效，建议迁到 Dart 侧）"; fi
git diff --stat "refs/tags/$TARGET"..HEAD | tail -1 | sed 's/^/   定制层合计:/'
if [ "$DO_BUILD" = 0 ]; then
    say "按 --no-build 停在代码层"
    echo "   分支：$NEW_BRANCH"
    echo "   接着出包：tools/重新出包.sh（不碰 git，直接重编打包）"
    echo "   确认无误后：git push origin $NEW_BRANCH"
    exit 0
fi

build_and_verify
