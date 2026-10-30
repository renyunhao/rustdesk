#!/usr/bin/env bash
# Rebuild the custom RustDesk Android APK (arm64-v8a).
#
# The Rust layer is NOT rebuilt. librustdesk.so and libc++_shared.so are taken
# from the official 1.5.0 aarch64 APK and dropped into jniLibs, so the whole
# vcpkg / NDK / cargo-ndk toolchain is not needed. Only the Dart code is
# recompiled, which is where all the customisations live.
#
# Requirements already installed under C:/Project/toolchain:
#   flutter 3.24.5, jdk-17.0.2, rustup (only used by gradle's cargo metadata)
#
# Signing: release build is signed with the custom key in
#   flutter/android/app/rustdesk-custom.jks (config via flutter/android/key.properties,
#   which is git-ignored). Keep that keystore + password safe — the same signature is
#   required for any future over-the-air update of an installed copy.
set -e

export PATH="/c/Project/toolchain/flutter/bin:/c/Project/toolchain/jdk-17.0.2/bin:$HOME/.cargo/bin:$PATH"
export JAVA_HOME="C:/Project/toolchain/jdk-17.0.2"
export ANDROID_HOME="C:/Users/renyunhao/AppData/Local/Android/Sdk"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
export PUB_HOSTED_URL=https://pub.flutter-io.cn

cd "$(dirname "$0")/flutter"

flutter pub get
flutter build apk --release --target-platform android-arm64

echo "APK: $(pwd)/../build/RestDesk-1.5.0-arm64-custom-release.apk"
