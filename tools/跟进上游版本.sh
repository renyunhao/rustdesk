#!/usr/bin/env bash
# 跟进上游 RustDesk 版本 —— 把本地定制层整体搬到新的上游 tag 上，并出包自检。
#
# 用法：
#   tools/跟进上游版本.sh [选项] <目标版本>          # 例：tools/跟进上游版本.sh 1.5.6
#   tools/跟进上游版本.sh --verify-only build/xxx.apk  # 只跑产物自检
#   tools/跟进上游版本.sh --rehearse                   # 不动 git，只重跑构建+自检
#
# 它做的事（等价于手工升级 1.5.0 → 1.5.5 的全过程）：
#   1 前置检查：工作区干净、上游 remote、toolchain 是否就位
#   2 拉上游 tag（直连失败自动改走本机代理）
#   3 探测基线分支（版本号最高的 ryh* 分支），算出要重放的定制提交
#   4 从 tag 建 ryh-<目标版本>，逐个 cherry-pick -x；冲突就停下给指引
#   5 同步 libs/hbb_common 子模块到新 tag 记录的 commit
#   6 缺官方 APK 时下载 rustdesk-<ver>-aarch64-signed.apk（so 的来源）
#   7 调 build_android_custom.sh 重生成 bridge + 出包
#   8 自检产物：包名 / 版本 / 签名 / so CRC / FFI 符号 / 本地文案
#   9 汇总；加 --push 才推送分支
#
# 选项：
#   --from <分支>   指定基线定制分支（默认：版本号低于目标且最高的 ryh* 分支）
#   --branch <名>   指定要建的新分支（默认 ryh-<目标版本>）
#   --no-build      只做到代码层，不出包（想先看冲突时很有用）
#   --no-verify     跳过产物自检
#   --rehearse      不碰 git，直接重跑当前分支的构建 + 自检
#   --verify-only <apk>  只自检一个已有 APK
#   --skip <sha>    不重放某个提交（可重复）
#   --resume        手工解完冲突后接着跑
#   --push          完成后推送分支（默认不推）
#   --proxy <地址>  覆盖默认代理 127.0.0.1:7897；--no-proxy 完全不用代理
#   --dry-run       只打印计划
#
# 约定（这个脚本依赖的前提，改定制时请保持）：
#   * 定制层只放在 ryh* 分支的提交里，Rust 内核零改动，src/lang/ 保持与上游一致
#   * 文案不要写进 src/lang/*.rs —— 官方 librustdesk.so 里查不到 fork 新增的键，
#     写了也不会生效；要加文案就加在 Dart 侧（见 keyboard_panel.dart）
#   * 官方 so 与 generated_bridge.dart 必须同版本，脚本第 7 步会强制校验
#
set -euo pipefail

DEFAULT_PROXY="127.0.0.1:7897"
TOOLCHAIN_DIR="C:/Project/toolchain"
BUILD_SCRIPT="build_android_custom.sh"

cd "$(dirname "$0")/.."
ROOT="$PWD"

usage() { awk 'NR>1 { if ($0 ~ /^#/) { sub(/^# ?/, ""); print; next } exit }' "$0"; }

# 官方 APK（so 来源）
prepare_official_apk() {
    OFFICIAL_APK="${APK_PATH:-$TOOLCHAIN_DIR/rustdesk-$TARGET-aarch64-signed.apk}"
    say "准备官方 APK（librustdesk.so 来源）"
    if [ ! -f "$OFFICIAL_APK" ]; then
        url="https://github.com/rustdesk/rustdesk/releases/download/$TARGET/rustdesk-$TARGET-aarch64-signed.apk"
        echo "   本地没有，下载：$url"
        mkdir -p "$TOOLCHAIN_DIR"
        fetch_url "$url" "$OFFICIAL_APK" || die "下载失败。手工下载该 APK 放到 $OFFICIAL_APK 再重跑"
    fi
    ok "$OFFICIAL_APK（$(stat -c %s "$OFFICIAL_APK") 字节）"
}

build_and_verify() {
    mkdir -p "$ROOT/build"
    prepare_official_apk

    say "构建 APK"
    # cargo 可能需要拉 git 依赖（1.5.5 把 default-net 换成了 rustdesk-org/netdev）；
    # 代理不可达时不设环境变量，避免 cargo 直接因连不上代理而失败。
    if [ "$USE_PROXY" = 1 ] && [ -n "$PROXY" ] && curl -s -m 5 -x "http://$PROXY" -o /dev/null https://api.github.com 2>/dev/null; then
        export HTTPS_PROXY="http://$PROXY" HTTP_PROXY="http://$PROXY"
        echo "   cargo 代理 $PROXY 可用"
    else
        echo "   未使用代理（直连）；cargo 拉不下 git 依赖时加 --proxy host:port"
    fi
    ./"$BUILD_SCRIPT" 2>&1 | tee "$ROOT/build/跟进-$TARGET-构建.log" | tail -25
    BUILT="$(ls -t "$ROOT"/build/RestDesk-"$TARGET"-arm64-custom-release.apk 2>/dev/null | head -1)"
    [ -n "$BUILT" ] || die "构建脚本没产出 $TARGET 的 APK，看 build/跟进-$TARGET-构建.log"
    ok "产物 $BUILT"

    # 重新解析后的锁文件提交上去（保持工作区干净，便于下次跟进）
    if ! git diff --quiet flutter/pubspec.lock 2>/dev/null; then
        git add flutter/pubspec.lock
        git commit -q -m "chore(flutter): pubspec.lock 随本机 pub 解析（$TARGET）"
        ok "已提交 pubspec.lock 重解析结果"
    fi

    say "产物自检"
    VERIFY_TARGET="$BUILT"
    if [ "$DO_VERIFY" = 1 ]; then run_verify; else warn "按 --no-verify 跳过"; fi

    say "完成"
    echo "   分支    $NEW_BRANCH（HEAD $(git rev-parse --short HEAD)）"
    echo "   产物    $BUILT"
    echo "   构建日志 $ROOT/build/跟进-$TARGET-构建.log"
    if [ -n "${BASE_BRANCH:-}" ]; then
        echo "   旧定制分支 $BASE_BRANCH 保持不动，回退只需 git checkout $BASE_BRANCH"
    fi
    if [ "$DO_PUSH" = 1 ]; then
        say "推送 origin"
        timeout 180 git push origin "$NEW_BRANCH" && ok "已推送 origin/$NEW_BRANCH" || warn "推送失败，稍后手工 git push origin $NEW_BRANCH"
    else
        echo "   没推送。确认无误后：git push origin $NEW_BRANCH"
    fi
    echo
    echo "真机回归重点：横屏缩放后单指平移与点击落点、输入法成对标点、组合键与修饰键残留、"
    echo "旋转锁定的恢复、覆盖安装后数据是否保留（签名必须与旧包一致）。"
}

# ---------- 参数 ----------
TARGET=""; BASE_BRANCH=""; NEW_BRANCH=""; PROXY="$DEFAULT_PROXY"; USE_PROXY=1
DO_BUILD=1; DO_VERIFY=1; DO_PUSH=0; DRY_RUN=0; RESUME=0; REHEARSE=0; SKIP_LIST=""; APK_PATH=""
VERIFY_ONLY=""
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
        --rehearse)    REHEARSE=1; shift ;;
        --skip)        SKIP_LIST="${SKIP_LIST:+$SKIP_LIST,}$2"; shift 2 ;;
        --apk)         APK_PATH="$2"; shift 2 ;;
        --verify-only) VERIFY_ONLY="$2"; shift 2 ;;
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

# ---------- 产物自检 ----------
run_verify() {
    local reference=""
    reference="$(ls -t "$ROOT"/build/RestDesk-*-arm64-custom-release.apk 2>/dev/null | grep -v "$(basename "$VERIFY_TARGET")" | head -1 || true)"
    python - "$VERIFY_TARGET" "$OFFICIAL_APK" "$ROOT" "$reference" <<'PY'
import os, re, glob, subprocess, sys, zipfile, hashlib

built, official, root, ref = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
fails, warns = [], []

def run(cmd, **kw):
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, errors="ignore", **kw)
        return p.stdout or "", p.returncode
    except OSError:
        return "", 127

# 找 build-tools 里最新的 aapt2 / apksigner
sdk = os.environ.get("ANDROID_HOME") or os.path.expanduser("~/AppData/Local/Android/Sdk")
defs = sorted(glob.glob(os.path.join(sdk, "build-tools", "*")), key=lambda p: [int(x) for x in re.findall(r"\d+", os.path.basename(p))])
aapt2 = apksigner = None
for d in reversed(defs):
    a = os.path.join(d, "aapt2.exe"); s = os.path.join(d, "apksigner.bat")
    aapt2 = aapt2 or (a if os.path.exists(a) else None)
    apksigner = apksigner or (s if os.path.exists(s) else None)

# 1) 包信息
badge, _ = run([aapt2, "dump", "badging", built]) if aapt2 else ("", 127)
m = re.search(r"package: name='([^']+)'.*?versionCode='(\d+)'\s*versionName='([^']+)'", badge)
if m:
    pkg, vcode, vname = m.group(1), int(m.group(2)), m.group(3)
    print(f"   包名 {pkg} | versionName {vname} | versionCode {vcode}")
    tree_ver = re.search(r'^version = "([^"]+)"', open(os.path.join(root, "Cargo.toml"), encoding="utf-8").read(), re.M).group(1)
    if vname != tree_ver: fails.append(f"versionName {vname} != 代码树 {tree_ver}")
    if "custom" not in pkg:  fails.append(f"包名丢了 .custom 后缀：{pkg}")
else:
    warns.append("aapt2 没拿到包信息（缺 build-tools？）")
label = re.search(r"application-label:'([^']+)'", badge)
print(f"   应用名 {label.group(1) if label else '?'}")
abi = re.search(r"native-code: '([^']+)'", badge)
print(f"   ABI {abi.group(1) if abi else '?'}")

# 2) 签名（能不能覆盖安装）
certs, vrc = run([apksigner, "verify", "--verbose", "--print-certs", built]) if apksigner else ("", 127)
sha = re.search(r"certificate SHA-256 digest: ([0-9a-f]+)", certs)
verifies = vrc == 0 and "Verifies" in certs
if not verifies: fails.append("apksigner 校验未通过（build-tools 没找到或签名无效）")
if ref:
    rcerts, _ = run([apksigner, "verify", "--verbose", "--print-certs", ref])
    rsha = re.search(r"certificate SHA-256 digest: ([0-9a-f]+)", rcerts)
    if sha and rsha:
        same = sha.group(1) == rsha.group(1)
        print(f"   签名 {sha.group(1)[:12]}… 与旧包 {os.path.basename(ref)[:28]} {'一致 → 可覆盖安装' if same else '不一致 → 卸载重装才会掉数据!'}")
        if not same: fails.append("签名与旧定制包不一致，覆盖安装会失败")
elif sha:
    print(f"   签名 {sha.group(1)[:12]}…（build/ 里没有旧包可比对）")

# 3) so 必须是同版本官方的
z_b = zipfile.ZipFile(built); z_o = zipfile.ZipFile(official)
n = "lib/arm64-v8a/librustdesk.so"
b_i, o_i = z_b.getinfo(n), z_o.getinfo(n)
same = b_i.CRC == o_i.CRC and b_i.file_size == o_i.file_size
print(f"   librustdesk.so CRC {hex(b_i.CRC)} vs 官方 {hex(o_i.CRC)} → {'一致' if same else '不一致!'}")
if not same: fails.append("librustdesk.so 不是官方同版本二进制")
so = z_b.read(n)

# 4) bridge 引用的 native 符号都在 so 里（版本错配会直接崩）
d = open(os.path.join(root, "flutter", "lib", "generated_bridge.dart"), encoding="utf-8", errors="ignore").read()
names = set(re.findall(r"'((?:wire|ffi|rustdesk)_[A-Za-z0-9_]+)'", d))
absent = sorted(x for x in names if x.encode() not in so)
KNOWN_UNUSED = {"rustdesk_core_main_args", "rustdesk_is_disable_installation"}
bad = [x for x in absent if x not in KNOWN_UNUSED]
print(f"   bridge 引用 {len(names)} 个 native 符号，缺席 {len(absent)} 个{'' if bad else '（均为 Android 走不到的）'}")
if bad: fails.append("FFI 符号缺席：" + ", ".join(bad))

# 5) Dart 侧定制文案确实进了包（中文在 AOT 快照里是 UTF-16）
app = z_b.read("lib/arm64-v8a/libapp.so")
for s in ["输入法", "快捷键", "电脑键盘"]:
    if app.count(s.encode("utf-16-le")) == 0:
        fails.append(f"包里缺定制文案 {s}")
hit = [s for s in ["输入法", "快捷键", "电脑键盘"] if app.count(s.encode("utf-16-le"))]
print("   定制文案 " + (" / ".join("%s✓" % s for s in hit) if hit else "一个都没找到!")
      + f"｜包体 {os.path.getsize(built)/1048576:.2f} MiB")

for w in warns: print("   !", w)
for f in fails: print("   ✗", f)
print("   自检结论：" + ("全部通过" if not fails else "%d 项不合格" % len(fails)))
sys.exit(1 if fails else 0)
PY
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

# ---------- 只重跑构建+自检（不动 git）----------
if [ "$REHEARSE" = 1 ]; then
    TARGET="$(branch_version HEAD)"
    [ -n "$TARGET" ] || die "当前分支的 Cargo.toml 没有 version"
    NEW_BRANCH="$(git rev-parse --abbrev-ref HEAD)"
    [ -n "$(git status --porcelain -uno)" ] && die "工作区不干净，rehearse 不予执行"
    say "rehearse：不改分支，直接重跑 $TARGET 的构建与产物自检"
    build_and_verify
    exit $?
fi


# ---------- 只跑自检 ----------
if [ -n "$VERIFY_ONLY" ]; then
    [ -f "$VERIFY_ONLY" ] || die "找不到 APK：$VERIFY_ONLY"
    VERIFY_TARGET="$VERIFY_ONLY" TARGET="$(branch_version HEAD)"
    OFFICIAL_APK="${APK_PATH:-$TOOLCHAIN_DIR/rustdesk-$TARGET-aarch64-signed.apk}"
    [ -f "$OFFICIAL_APK" ] || die "缺少对照的官方 APK：$OFFICIAL_APK（用 --apk 指定）"
    say "自检产物 $VERIFY_TARGET"
    run_verify
    exit $?
fi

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
    [ -f "$ROOT/$BUILD_SCRIPT" ] || die "缺少 $BUILD_SCRIPT"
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
            warn "   这个提交里没冲突的语言键可仍会带进来，稍后用 git checkout $TARGET -- src/lang 清掉"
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
    echo "   接着出包：./$BUILD_SCRIPT（或去掉 --no-build 重跑本脚本，它会自己拉官方 APK）"
    echo "   确认无误后：git push origin $NEW_BRANCH"
    exit 0
fi

build_and_verify
