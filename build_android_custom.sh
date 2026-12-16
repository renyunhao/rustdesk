#!/usr/bin/env bash
# Rebuild the custom RustDesk Android APK (arm64-v8a).
#
# The Rust layer is NOT rebuilt. librustdesk.so and libc++_shared.so are taken
# from the official aarch64 APK of the SAME version as the Dart tree, and dropped
# into jniLibs, so the whole vcpkg / NDK / cargo-ndk toolchain is not needed.
# Only the Dart code is recompiled, which is where all the customisations live.
#
# IMPORTANT: the two must move together.
#   flutter/lib/generated_bridge.dart  <- generated from ./src/flutter_ffi.rs
#   jniLibs/arm64-v8a/librustdesk.so   <- from the official APK of that version
# A 1.5.5 Dart tree linked against a 1.5.0 .so crashes as soon as a new wire_
# function is reached (1.5.5 added main_get_default_keyboard_shortcuts,
# main_reload_keyboard_shortcuts, main_renew_trusted_devices). The script below
# regenerates the bridge and then verifies every symbol it references exists.
#
# Requirements already installed under C:/Project/toolchain:
#   flutter 3.24.5, jdk-17.0.2, rustup (only used by gradle's cargo metadata),
#   frb/flutter_rust_bridge_codegen.exe (= flutter_rust_bridge 1.80, still the
#   version pinned by upstream 1.5.5), and the official APK named below.
#
# Environment notes:
#   * codegen runs `cargo metadata` on the workspace, and 1.5.5 turned
#     `default-net` into a git dependency (rustdesk-org/netdev), so cargo needs
#     reach GitHub on the first run — with a proxy: HTTPS_PROXY=http://127.0.0.1:7897
#   * SKIP_BRIDGE=1 reuses flutter/lib/generated_bridge.dart as-is (only safe
#     when src/flutter_ffi.rs is unchanged since the last run).
#
# Signing: release build is signed with the custom key in
#   flutter/android/app/rustdesk-custom.jks (config via flutter/android/key.properties,
#   which is git-ignored). Keep that keystore + password safe — the same signature is
#   required for any future over-the-air update of an installed copy.
set -e

# Version of the upstream tree this branch is based on (Cargo.toml).
VERSION="$(sed -n 's/^version = "\([^"]*\)"/\1/p' "$(dirname "$0")/Cargo.toml" | head -1)"
OFFICIAL_APK="/c/Project/toolchain/rustdesk-${VERSION}-aarch64-signed.apk"
FRB_CODEGEN="/c/Project/toolchain/frb/flutter_rust_bridge_codegen.exe"

export PATH="/c/Project/toolchain/flutter/bin:/c/Project/toolchain/jdk-17.0.2/bin:$HOME/.cargo/bin:$PATH"
export JAVA_HOME="C:/Project/toolchain/jdk-17.0.2"
export ANDROID_HOME="C:/Users/renyunhao/AppData/Local/Android/Sdk"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
export PUB_HOSTED_URL=https://pub.flutter-io.cn

cd "$(dirname "$0")"
ROOT="$PWD"
JNI="$ROOT/flutter/android/app/src/main/jniLibs/arm64-v8a"
echo "== version $VERSION =="

# 1. Native libraries: refresh them from the official APK when they are missing
#    or built from another version.
if [ ! -f "$OFFICIAL_APK" ]; then
    echo "!! $OFFICIAL_APK not found."
    echo "   Download it from https://github.com/rustdesk/rustdesk/releases/tag/$VERSION"
    echo "   (rustdesk-${VERSION}-aarch64-signed.apk) and put it in C:/Project/toolchain."
    exit 1
fi
python - "$OFFICIAL_APK" "$JNI" <<'PY'
import os, sys, zipfile, shutil
apk, dst = sys.argv[1], sys.argv[2]
z = zipfile.ZipFile(apk)
for name in ('lib/arm64-v8a/librustdesk.so', 'lib/arm64-v8a/libc++_shared.so'):
    info = z.getinfo(name)
    out = os.path.join(dst, os.path.basename(name))
    # CRC (not just size): two different builds can easily ship same-size .so,
    # and a stale one is exactly the failure this script exists to prevent.
    if os.path.exists(out) and os.path.getsize(out) == info.file_size:
        import binascii
        with open(out, 'rb') as fh:
            crc = binascii.crc32(fh.read()) & 0xffffffff
        if crc == info.CRC:
            print(f"   keep {os.path.basename(out)} ({os.path.getsize(out)} bytes, crc ok)")
            continue
    with z.open(name) as src, open(out, 'wb') as fh:
        shutil.copyfileobj(src, fh)
    print(f"   extracted {os.path.basename(out)} ({os.path.getsize(out)} bytes)")
PY

cd "$ROOT/flutter"
# pub get first: build_runner below needs .dart_tool/package_config.json.
flutter pub get
cd "$ROOT"

# 2. Bridge: regenerate from this tree's Rust API. Needs cargo (metadata only),
#    not a cross toolchain.
if [ "$SKIP_BRIDGE" != "1" ]; then
    "$FRB_CODEGEN" \
        --rust-input ./src/flutter_ffi.rs \
        --dart-output ./flutter/lib/generated_bridge.dart
    # frb 1.80.1 mis-maps bool/i64/usize on this host (see the tool's docstring),
    # so re-derive the Dart FFI signatures from src/bridge_generated.io.rs.
    python tools/fix_generated_bridge.py
    # The codegen ran build_runner on the *unfixed* bridge, which leaves a stale
    # generated_bridge.freezed.dart (e.g. EventToUI.texture's bool field typed as
    # NativeFunction<Int Function(Pointer<Int>)>) and the Kotlin/Dart compile then
    # dies on it. Regenerate from the fixed declarations.
    (cd flutter && dart run build_runner build --delete-conflicting-outputs)
fi

# 3. Fail early on an FFI/native mismatch instead of shipping a crashing APK.
python - "$ROOT/flutter/lib/generated_bridge.dart" "$JNI/librustdesk.so" <<'PY'
import re, sys
bridge, lib = sys.argv[1], sys.argv[2]
text = open(bridge, encoding='utf-8', errors='ignore').read()
data = open(lib, 'rb').read()
names = set(re.findall(r"'((?:wire|ffi|rustdesk)_[A-Za-z0-9_]+)'", text))
missing = sorted(n for n in names if n.encode() not in data)
# Android never reaches these two: no flutter console entry point, Windows-only probe.
KNOWN_UNUSED = {'rustdesk_core_main_args', 'rustdesk_is_disable_installation'}
unknown = [m for m in missing if m not in KNOWN_UNUSED]
print(f"   bridge references {len(names)} native symbols, {len(missing)} absent from librustdesk.so")
if unknown:
    print("   MISSING:", ', '.join(unknown))
    sys.exit("librustdesk.so does not match generated_bridge.dart")
PY

cd flutter
flutter build apk --release --target-platform android-arm64
OUT="$ROOT/build/RestDesk-${VERSION}-arm64-custom-release.apk"
mkdir -p "$ROOT/build"
cp build/app/outputs/flutter-apk/app-release.apk "$OUT"
echo "APK: $OUT"
