#!/usr/bin/env bash
# 重新出包 —— 日常改完 Dart 只要重编打包时用这个。**不碰 git、不同步上游。**
#
# 用法：
#   tools/重新出包.sh                    # 完整链路：so → bridge → 构建 → 产物自检
#   tools/重新出包.sh --skip-bridge      # 没改 src/flutter_ffi.rs 时可跳过 bridge 重生成，快很多
#   tools/重新出包.sh --no-verify        # 只出包不自检
#   tools/重新出包.sh --apk <官方apk>    # 指定 librustdesk.so 来源（默认按 Cargo.toml 版本找）
#
# 与 tools/跟进上游版本.sh 的分工：
#   重新出包.sh        当前代码树 → APK（改文案、改面板、修 bug 用它）
#   跟进上游版本.sh    换上游基线版本时才用（拉 tag、重放定制提交），且只在明确要求跟进上游时执行
#
# 步骤：
#   1 按 Cargo.toml 的 version 定位官方 APK（librustdesk.so 的来源），缺了就下载
#   2 调 build_android_custom.sh：抽 so → 重生成 generated_bridge.dart → 修 frb 映射
#     → build_runner → 校验 FFI 符号 → flutter build apk → 复制到 build/
#   3 跑 tools/检查APK.py 做产物自检（包名/签名/so CRC/FFI/文案）
#   4 若 pubspec.lock 被 pub 改动，只提示不自动提交（提交属于 git 操作，交给你决定）
#
set -euo pipefail

DEFAULT_PROXY="127.0.0.1:7897"
TOOLCHAIN_DIR="C:/Project/toolchain"
BUILD_SCRIPT="build_android_custom.sh"

cd "$(dirname "$0")/.."
ROOT="$PWD"

say()  { printf '\n\033[1m== %s\033[0m\n' "$*"; }
ok()   { printf '   ✓ %s\n' "$*"; }
warn() { printf '   ! %s\n' "$*"; }
die()  { printf '\n\033[31m✗ %s\033[0m\n' "$*"; exit 1; }

usage() { awk 'NR>1 { if ($0 ~ /^#/) { sub(/^# ?/, ""); print; next } exit }' "$0"; }

PROXY="$DEFAULT_PROXY"; USE_PROXY=1; DO_VERIFY=1; OFFICIAL=""
while [ $# -gt 0 ]; do
    case "$1" in
        --skip-bridge) export SKIP_BRIDGE=1; shift ;;
        --no-verify)   DO_VERIFY=0; shift ;;
        --apk)         OFFICIAL="$2"; shift 2 ;;
        --proxy)       PROXY="$2"; shift 2 ;;
        --no-proxy)    USE_PROXY=0; shift ;;
        -h|--help)     usage; exit 0 ;;
        *)             usage; die "未知参数：$1" ;;
    esac
done

VERSION="$(sed -n 's/^version = "\([^"]*\)"/\1/p' "$ROOT/Cargo.toml" | head -1)"
[ -n "$VERSION" ] || die "Cargo.toml 里没有 version"
[ -f "$ROOT/$BUILD_SCRIPT" ] || die "缺少 $BUILD_SCRIPT"

say "当前代码树版本 $VERSION"
[ "${SKIP_BRIDGE:-}" = "1" ] && warn "SKIP_BRIDGE=1：沿用现有 generated_bridge.dart（改过 src/flutter_ffi.rs 就别用这个开关）"

# 1. 官方 APK = librustdesk.so 的来源
OFFICIAL="${OFFICIAL:-$TOOLCHAIN_DIR/rustdesk-$VERSION-aarch64-signed.apk}"
if [ ! -f "$OFFICIAL" ]; then
    url="https://github.com/rustdesk/rustdesk/releases/download/$VERSION/rustdesk-$VERSION-aarch64-signed.apk"
    say "本地没有官方 APK，下载 $VERSION"
    mkdir -p "$TOOLCHAIN_DIR"
    if curl -fL --retry 2 -m 600 -o "$OFFICIAL" "$url" >/dev/null 2>&1; then :; elif [ "$USE_PROXY" = 1 ]; then
        warn "直连失败，改走代理 $PROXY"
        curl -fL --retry 2 -m 600 -x "http://$PROXY" -o "$OFFICIAL" "$url" \
            || die "下载失败：$url（手工下载后放到 $OFFICIAL）"
    else
        die "下载失败：$url"
    fi
fi
ok "so 来源 $OFFICIAL"

# 2. 构建
mkdir -p "$ROOT/build"
say "构建 APK"
./"$BUILD_SCRIPT" 2>&1 | tee "$ROOT/build/出包-$VERSION-$(date +%H%M).log" | tail -20

BUILT="$(ls -t "$ROOT"/build/RestDesk-"$VERSION"-arm64-custom-release.apk 2>/dev/null | head -1)"
[ -n "$BUILT" ] || die "没找到 $VERSION 的产物，看 build/ 下的出包日志"
ok "产物 $BUILT（$(stat -c %s "$BUILT") 字节）"

# 3. 自检
if [ "$DO_VERIFY" = 1 ]; then
    say "产物自检"
    python "$ROOT/tools/检查APK.py" "$BUILT" --official "$OFFICIAL" --root "$ROOT" \
        || die "自检不合格，这个包别装"
fi

# 4. 锁文件变动只提示
if ! git diff --quiet -- flutter/pubspec.lock 2>/dev/null; then
    warn "flutter/pubspec.lock 被 pub 改动了。本脚本不替你提交，确认后再："
    echo "      git add flutter/pubspec.lock && git commit -m \"chore(flutter): pubspec.lock 随本机 pub 解析（$VERSION）\""
fi

say "完成"
echo "   $BUILT"
echo "   签名与旧包一致时可直接覆盖安装，不掉数据。"
