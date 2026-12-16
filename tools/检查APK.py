#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""定制 APK 产物自检。

只检查"已经打好的包"，不碰 git、不构建、不下载。日常出包后用它在 10 秒内判断
这个包能不能装、装了会不会崩，而不是等真机点开才发现。

用法：
    python tools/检查APK.py build/RestDesk-1.5.5-arm64-custom-release.apk
    python tools/检查APK.py <apk> --official <官方同版本apk> --compare <旧定制apk>
    python tools/检查APK.py <apk> --expect-text 自动旋转 --expect-text 横屏

检查项（任一硬失败 → 退出码 1）：
    1 包名 / versionName / versionCode / 应用名 / ABI      （aapt2）
    2 versionName 是否与代码树 Cargo.toml 一致
    3 签名有效，且与旧定制包同证书                            （决定能否覆盖安装）
    4 librustdesk.so 与官方同版本 APK 逐字节一致              （防"新 Dart + 旧 so"）
    5 generated_bridge.dart 引用的 native 符号都在 so 里      （防 FFI 崩溃）
    6 定制文案确实进了 libapp.so（中文在 AOT 快照里是 UTF-16）
"""

import argparse
import glob
import os
import re
import subprocess
import sys
import zipfile

# Android 走不到的桌面/移动端专用查找，缺席属正常
KNOWN_UNUSED_SYMBOLS = {"rustdesk_core_main_args", "rustdesk_is_disable_installation"}

# 默认期望出现在包里的 fork 文案（见 flutter/lib/mobile/widgets/fork_i18n.dart）
DEFAULT_EXPECTED_TEXTS = ["输入法", "快捷键", "电脑键盘", "自动旋转", "横屏", "竖屏"]

TOOLCHAIN_APK_GLOB = r"C:/Project/toolchain/rustdesk-{ver}-aarch64-signed.apk"


def run(cmd):
    """返回 (stdout, returncode)。缺可执行文件时不抛异常，交给调用方判定。"""
    if not cmd or not cmd[0]:
        return "", 127
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, errors="ignore")
        return p.stdout or "", p.returncode
    except OSError:
        return "", 127


def find_build_tools():
    """取 ANDROID_HOME 下版本号最大的 build-tools 里的 aapt2 / apksigner。"""
    sdk = os.environ.get("ANDROID_HOME") or os.path.expanduser(
        "~/AppData/Local/Android/Sdk")
    dirs = sorted(
        glob.glob(os.path.join(sdk, "build-tools", "*")),
        key=lambda p: [int(x) for x in re.findall(r"\d+", os.path.basename(p))])
    aapt2 = apksigner = None
    for d in reversed(dirs):
        a = os.path.join(d, "aapt2.exe")
        s = os.path.join(d, "apksigner.bat")
        aapt2 = aapt2 or (a if os.path.exists(a) else None)
        apksigner = apksigner or (s if os.path.exists(s) else None)
    return aapt2, apksigner


def cert_sha(apksigner, apk):
    out, rc = run([apksigner, "verify", "--verbose", "--print-certs", apk])
    m = re.search(r"certificate SHA-256 digest: ([0-9a-f]+)", out)
    return (m.group(1) if m else None), (rc == 0 and "Verifies" in out)


def main():
    ap = argparse.ArgumentParser(description="定制 APK 产物自检")
    ap.add_argument("apk")
    ap.add_argument("--official", help="官方同版本 APK（比对 librustdesk.so）")
    ap.add_argument("--root", help="仓库根目录，默认取脚本所在目录的上一级")
    ap.add_argument("--compare", help="用于比对签名的旧定制 APK，默认取 build/ 里另一个包")
    ap.add_argument("--expect-text", action="append", default=[],
                    help="必须出现在包里的文案，可重复")
    args = ap.parse_args()

    root = args.root or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    if not os.path.exists(args.apk):
        print(f"   ✗ 找不到 APK：{args.apk}")
        return 1

    fails, warns = [], []
    aapt2, apksigner = find_build_tools()

    # ---- 1/2 包信息 ----
    badge, _ = run([aapt2, "dump", "badging", args.apk])
    m = re.search(r"package: name='([^']+)'.*?versionCode='(\d+)'\s*versionName='([^']+)'",
                  badge)
    vname = None
    if m:
        pkg, vcode, vname = m.group(1), int(m.group(2)), m.group(3)
        print(f"   包名 {pkg} | versionName {vname} | versionCode {vcode}")
        if "custom" not in pkg:
            fails.append(f"包名丢了 .custom 后缀：{pkg}")
        cargo = os.path.join(root, "Cargo.toml")
        if os.path.exists(cargo):
            tree = re.search(r'^version = "([^"]+)"',
                             open(cargo, encoding="utf-8").read(), re.M)
            if tree and tree.group(1) != vname:
                fails.append(f"versionName {vname} != 代码树 {tree.group(1)}")
    else:
        warns.append("aapt2 没拿到包信息（缺 build-tools？）")
    label = re.search(r"application-label:'([^']+)'", badge)
    abi = re.search(r"native-code: '([^']+)'", badge)
    print(f"   应用名 {label.group(1) if label else '?'} | ABI "
          f"{abi.group(1) if abi else '?'}")

    # ---- 3 签名 ----
    sha, verifies = cert_sha(apksigner, args.apk)
    if not verifies:
        fails.append("apksigner 校验未通过（build-tools 没找到或签名无效）")
    compare = args.compare
    if not compare:
        others = [p for p in glob.glob(os.path.join(root, "build", "RestDesk-*-custom-release.apk"))
                  if os.path.basename(p) != os.path.basename(args.apk)]
        compare = max(others, key=os.path.getmtime) if others else None
    if sha and compare and os.path.exists(compare):
        csha, _ = cert_sha(apksigner, compare)
        if csha:
            same = csha == sha
            print(f"   签名 {sha[:12]}… 与 {os.path.basename(compare)[:30]} "
                  f"{'一致 → 可覆盖安装' if same else '不一致 → 要先卸载，数据会掉!'}")
            if not same:
                fails.append("签名与旧定制包不一致，覆盖安装会失败")
    elif sha:
        print(f"   签名 {sha[:12]}…（没有旧包可比对签名）")

    # ---- 4 so 与官方一致 ----
    official = args.official
    if not official and vname:
        guess = TOOLCHAIN_APK_GLOB.format(ver=vname)
        official = guess if os.path.exists(guess) else None
    if official and os.path.exists(official):
        n = "lib/arm64-v8a/librustdesk.so"
        b_i = zipfile.ZipFile(args.apk).getinfo(n)
        o_i = zipfile.ZipFile(official).getinfo(n)
        same = b_i.CRC == o_i.CRC and b_i.file_size == o_i.file_size
        print(f"   librustdesk.so CRC {hex(b_i.CRC)} vs 官方 {hex(o_i.CRC)} → "
              f"{'一致' if same else '不一致!'}")
        if not same:
            fails.append("librustdesk.so 不是官方同版本二进制（新 Dart 配旧 so 会崩）")
    else:
        warns.append("没有官方 APK，跳过 librustdesk.so 比对（--official 指定）")

    # ---- 5 FFI 符号 ----
    so_path = os.path.join(root, "flutter", "android", "app", "src", "main",
                           "jniLibs", "arm64-v8a", "librustdesk.so")
    bridge = os.path.join(root, "flutter", "lib", "generated_bridge.dart")
    if os.path.exists(so_path) and os.path.exists(bridge):
        data = open(so_path, "rb").read()
        text = open(bridge, encoding="utf-8", errors="ignore").read()
        names = set(re.findall(r"'((?:wire|ffi|rustdesk)_[A-Za-z0-9_]+)'", text))
        absent = sorted(x for x in names if x.encode() not in data)
        bad = [x for x in absent if x not in KNOWN_UNUSED_SYMBOLS]
        print(f"   bridge 引用 {len(names)} 个 native 符号，缺席 {len(absent)} 个"
              f"{'' if bad else '（均为 Android 走不到的）'}")
        if bad:
            fails.append("FFI 符号缺席：" + ", ".join(bad))
    else:
        warns.append("缺 jniLibs/librustdesk.so 或 generated_bridge.dart，跳过 FFI 比对")

    # ---- 6 定制文案 ----
    expected = args.expect_text or DEFAULT_EXPECTED_TEXTS
    try:
        app = zipfile.ZipFile(args.apk).read("lib/arm64-v8a/libapp.so")
    except KeyError:
        app = b""
        warns.append("包里读不到 libapp.so，跳过文案检查")
    if app:
        def hit(s):
            return app.count(s.encode("utf-16-le")) or app.count(s.encode("utf-8"))
        missing = [s for s in expected if not hit(s)]
        print("   定制文案 " + " / ".join(f"{s}{'✓' if hit(s) else '✗'}" for s in expected)
              + f"｜包体 {os.path.getsize(args.apk)/1048576:.2f} MiB")
        if missing:
            fails.append("包里缺定制文案：" + ", ".join(missing))

    for w in warns:
        print("   !", w)
    for f in fails:
        print("   ✗", f)
    print("   自检结论：" + ("全部通过" if not fails else f"{len(fails)} 项不合格"))
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
