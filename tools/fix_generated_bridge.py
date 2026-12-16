#!/usr/bin/env python3
"""Repair the Dart FFI layer of the flutter_rust_bridge generated bridge.

Why this exists
---------------
`flutter_rust_bridge_codegen` 1.80.1 maps Rust primitives to `dart:ffi` types by
resolving the `flutter_rust_bridge` crate's aliases. On this host that lookup
silently fails, so `flutter/lib/generated_bridge.dart` comes out wrong:

  * every `bool` argument becomes `ffi.Pointer<bool>` — a pointer, while the Rust
    side really passes a 1 byte `bool`;
  * the `i64` task port of async calls becomes `ffi.Int` (4 bytes instead of 8),
    and pointer-sized values (`usize`) collapse to `ffi.Int` as well;
  * a `typedef bool = ffi.NativeFunction<...>;` is emitted, which shadows Dart's
    built-in `bool` for the whole library, so ~1000 unrelated files fail to type
    check;
  * `store_dart_post_cobject()` loses its `DartPostCObjectFnType` parameter, an
    invalid override of `FlutterRustBridgeWireBase`.

The generated Rust side is correct, so this script re-derives every exported
`extern "C"` signature from `src/bridge_generated.io.rs` (plus the crate's own
`pub extern "C" fn` helpers) and rewrites the Dart side from it. The mapping was
verified against a bridge frb emitted correctly: 314 functions, no disagreement.

Re-running it on a healthy bridge is a no-op, so it belongs in the build right
after the codegen step.

Usage:  python tools/fix_generated_bridge.py [--bridge PATH] [--io PATH]
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_BRIDGE = ROOT / "flutter" / "lib" / "generated_bridge.dart"
DEFAULT_IO = ROOT / "src" / "bridge_generated.io.rs"

# Rust type -> (type inside ffi.NativeFunction, type inside asFunction)
ARG_TYPES = {
    "bool": ("ffi.Bool", "bool"),
    "i32": ("ffi.Int32", "int"),
    "i64": ("ffi.Int64", "int"),
    "u32": ("ffi.Uint32", "int"),
    "u64": ("ffi.Uint64", "int"),
    "i8": ("ffi.Int8", "int"),
    "u8": ("ffi.Uint8", "int"),
    "i16": ("ffi.Int16", "int"),
    "u16": ("ffi.Uint16", "int"),
    "usize": ("ffi.UintPtr", "int"),
    "isize": ("ffi.IntPtr", "int"),
    "f32": ("ffi.Float", "double"),
    "f64": ("ffi.Double", "double"),
    "char": ("ffi.Uint32", "int"),
    # libc aliases used by the c-interop helpers under src/
    "c_int": ("ffi.Int32", "int"),
    "c_uint": ("ffi.Uint32", "int"),
    "c_long": ("ffi.Long", "int"),
    "c_ulong": ("ffi.ULong", "int"),
    "c_short": ("ffi.Short", "int"),
    "c_ushort": ("ffi.UnsignedShort", "int"),
    "c_char": ("ffi.Char", "int"),
    "c_void": ("ffi.Void", "ffi.Pointer<ffi.Void>"),
}
RETURN_TYPES = {
    "support::WireSyncReturn": ("WireSyncReturn", "WireSyncReturn"),
    "(none)": ("ffi.Void", "void"),
}
POINTER_RE = re.compile(r"^\*(?:mut|const)\s*(?P<t>.+)$")

# frb's own runtime entry points: emitted by the crate, so there is no signature
# of ours to read. Values are what a correct frb 1.80.1 bridge uses.
RUNTIME_SIGS = {
    "get_dart_object": (["ffi.UintPtr"], "ffi.Handle", ["int"], "Object"),
    "drop_dart_object": (["ffi.UintPtr"], "ffi.Void", ["int"], "void"),
    "new_dart_opaque": (["ffi.Handle"], "ffi.UintPtr", ["Object"], "int"),
    "init_frb_dart_api_dl": (["ffi.Pointer<ffi.Void>"], "ffi.IntPtr",
                             ["ffi.Pointer<ffi.Void>"], "int"),
    "store_dart_post_cobject": (["DartPostCObjectFnType"], "ffi.Void",
                                ["DartPostCObjectFnType"], "void"),
}

# frb emits this when its primitive mapping breaks; it shadows Dart's built-in
# bool for the entire library, so every Future<bool> changes meaning.
BOGUS_TYPEDEF_RE = re.compile(r"^typedef bool =[\s\S]*?;\n\n", re.M)

POSTCOOBJECT_TYPEDEF = """typedef DartPostCObjectFnType = ffi.Pointer<
    ffi.NativeFunction<
        ffi.Bool Function(DartPort port_id, ffi.Pointer<ffi.Void> message)>>;
typedef DartPort = ffi.Int64;"""

POSTCOOBJECT_METHOD = """  void store_dart_post_cobject(
    DartPostCObjectFnType ptr,
  ) {
    return _store_dart_post_cobject(
      ptr,
    );
  }

  late final _store_dart_post_cobjectPtr =
      _lookup<ffi.NativeFunction<ffi.Void Function(DartPostCObjectFnType)>>(
          'store_dart_post_cobject');
  late final _store_dart_post_cobject = _store_dart_post_cobjectPtr
      .asFunction<void Function(DartPostCObjectFnType)>();"""

STRUCT_RE = re.compile(r"pub struct (\w+) \{([\s\S]*?)\n\}")
FIELD_RE = re.compile(r"^\s*(\w+)\s*:\s*(.+?),?\s*$", re.M)
EXTERN_FN_RE = re.compile(r'pub (?:unsafe )?extern "C" fn (\w+)\s*\(')


def split_top_level(text: str) -> list[str]:
    items, depth, cur = [], 0, ""
    for ch in text:
        if ch in "<([":
            depth += 1
        elif ch in ">)]":
            depth -= 1
        if ch == "," and depth == 0:
            items.append(cur.strip())
            cur = ""
        else:
            cur += ch
    if cur.strip():
        items.append(cur.strip())
    return items


def close_paren(src: str, i: int) -> int:
    depth = 0
    for j in range(i, len(src)):
        if src[j] == "(":
            depth += 1
        elif src[j] == ")":
            depth -= 1
            if depth == 0:
                return j
    return -1


def parse_signatures(io_path: Path) -> dict[str, tuple[list[tuple[str, str]], str]]:
    """name -> ([(arg_name, rust_type)], rust_return or '(none)').

    The generated Rust glue is authoritative; the crate's own `pub extern "C"`
    helpers (e.g. `rustdesk_core_main`) are added afterwards.
    """
    out: dict[str, tuple[list[tuple[str, str]], str]] = {}
    for path in [io_path] + sorted(io_path.parent.glob("*.rs")) + \
            sorted((io_path.parent / "client").glob("*.rs")):
        if not path.exists():
            continue
        src = path.read_text(encoding="utf-8", errors="ignore")
        for m in EXTERN_FN_RE.finditer(src):
            name, i = m.group(1), m.end() - 1
            if name in out:
                continue
            end = close_paren(src, i)
            if end < 0:
                continue
            args = []
            for item in split_top_level(src[i + 1:end]):
                if ":" in item:
                    n, t = item.split(":", 1)
                    args.append((n.strip(), t.strip()))
            tail = re.match(r"\s*\)\s*->\s*([^{\n]+?)\s*\{",
                            src[end:end + 200].replace("\n", " "))
            out[name] = (args, tail.group(1).strip() if tail else "(none)")
    return out


def rust_to_ffi(rust_type: str, by_value: frozenset = frozenset()) -> str:
    """Rust type -> the `dart:ffi` spelling."""
    t = re.sub(r"\s+", "", rust_type)
    m = POINTER_RE.match(t)
    if m:
        return f"ffi.Pointer<{rust_to_ffi(m.group('t'), by_value)}>"
    if t in ARG_TYPES:
        return ARG_TYPES[t][0]
    inner = t.split("::")[-1]
    if inner in ("c_void", "void"):
        return "ffi.Void"
    if inner in by_value or inner.startswith(("wire_", "_")) or inner[:1].isupper():
        return inner
    raise KeyError(rust_type)


def dart_of(rust_type: str, by_value: frozenset = frozenset()) -> tuple[str, str]:
    """(type for ffi.NativeFunction, type for asFunction) of one Rust type."""
    t = re.sub(r"\s+", "", rust_type)
    if t in ARG_TYPES:
        return ARG_TYPES[t]
    m = POINTER_RE.match(t)
    if m:
        inner = dart_of(m.group("t"), by_value)[0]
        return f"ffi.Pointer<{inner}>", f"ffi.Pointer<{inner}>"
    inner = t.split("::")[-1]
    if inner in ("c_void", "void"):
        return "ffi.Void", "ffi.Pointer<ffi.Void>"
    if inner in by_value or inner.startswith(("wire_", "_")) or inner[:1].isupper():
        return inner, inner
    raise KeyError(rust_type)


def ret_types(rust_ret: str, by_value: frozenset = frozenset()) -> tuple[str, str]:
    if rust_ret in RETURN_TYPES:
        return RETURN_TYPES[rust_ret]
    return dart_of(rust_ret, by_value)


def fix_leftover_bools(src: str) -> tuple[str, int]:
    """Safety net for `ffi.Pointer<bool>` the signature pass did not reach.

    Every function is laid out as header -> params -> `_lookup<ffi.NativeFunction<..>>`
    -> `.asFunction<..>`, so the nearest marker says whether a type belongs to the
    C signature (`ffi.Bool`) or to Dart (`bool`).
    """
    mode, n, out = "dart", 0, []
    for line in src.split("\n"):
        if re.match(r"^  \S.*\($", line):
            mode = "dart"
        if "_lookup<" in line or "ffi.NativeFunction<" in line:
            mode = "ffi"
        if ".asFunction<" in line:
            mode = "dart"
        if "ffi.Pointer<bool>" in line:
            line = line.replace("ffi.Pointer<bool>",
                                "ffi.Bool" if mode == "ffi" else "bool")
            n += 1
        out.append(line)
    return "\n".join(out), n


def rewrite_signature(src: str, name: str, fargs: list[str], dargs: list[str],
                      ffi_ret: str, dart_ret: str, arg_names: list[str]) -> tuple[str, int]:
    """Replace one function's Dart wire method, lookup and typed callable."""
    hit = 0
    # zero-argument methods keep their header on one line
    src, n = re.subn("\\n  [\\w.<>]+ " + re.escape(name) + r"\(\) \{",
                     f"\\n  {dart_ret} {name}() {{", src, count=1)
    if n:
        hit += 1
    m = re.search("\n  [\\w.<>]+ " + re.escape(name) +
                  r"\(\n((?: {4}[^\n]*\n)*)  \) \{", src)
    if m:
        names = [ln.strip().rstrip(",").split()[-1]
                 for ln in m.group(1).splitlines() if ln.strip()]
        if len(names) != len(dargs):
            names = arg_names
        params = "".join(f"    {t} {n},\n" for t, n in zip(dargs, names))
        src = src[:m.start()] + f"\n  {dart_ret} {name}(\n{params}  ) {{" + src[m.end():]
        hit += 1

    pat = re.compile("late final _" + re.escape(name) +
                     r"Ptr\s*=\s*_lookup<[^;]*?>\(\s*'" + re.escape(name) + r"'\s*\);")
    repl = (f"late final _{name}Ptr = _lookup<ffi.NativeFunction<"
            f"{ffi_ret} Function({', '.join(fargs)})>>('{name}');")
    src, n = pat.subn(repl, src, count=1)
    hit += n

    pat = re.compile("late final _" + re.escape(name) + r"\s*=\s*_" + re.escape(name) +
                     r"Ptr\s*\.?\s*asFunction<[^;]*?>\(\s*\);")
    repl = (f"late final _{name} = _{name}Ptr"
            f".asFunction<{dart_ret} Function({', '.join(dargs)})>();")
    src, n = pat.subn(repl, src, count=1)
    hit += n
    return src, hit


def repair_structs(src: str, io_src: str) -> tuple[str, int]:
    """Re-derive the `wire_*` struct layouts from the generated Rust structs."""
    fixed = 0
    by_value = frozenset(re.findall(r"final class (\w+)", src))
    for m in STRUCT_RE.finditer(io_src):
        name, body = m.group(1), m.group(2)
        fields = [(f, t.strip()) for f, t in FIELD_RE.findall(body)]
        if not fields:
            continue
        cls = re.search(r"final class " + re.escape(name) +
                        r" extends ffi\.Struct \{([\s\S]*?)\n\}", src)
        if not cls:
            continue
        names = re.findall(r"external [\w.<>]+ (\w+);", cls.group(1))
        if len(names) != len(fields):
            names = [f for f, _ in fields]
        rows = []
        for (fname, ftype), dname in zip(fields, names):
            ffi_t, dart_t = dart_of(ftype, by_value)
            if ffi_t.startswith("ffi.Pointer"):
                rows.append(f"  external {ffi_t} {dname};")
            else:
                kw = ("external bool" if dart_t == "bool" else
                      "external double" if dart_t == "double" else "external int")
                rows.append(f"  @{ffi_t}()\n  {kw} {dname};")
        block = f"final class {name} extends ffi.Struct {{\n" + "\n\n".join(rows) + "\n}"
        if block != cls.group(0):
            src = src[:cls.start()] + block + src[cls.end():]
            fixed += 1
    return src, fixed


def check_ports(src: str, sigs: dict) -> list[str]:
    """Async wire functions take an i64 port: none may stay 4 bytes wide."""
    bad = []
    for name, (args, _ret) in sigs.items():
        if not args or args[0][0].rstrip("_") != "port":
            continue
        m = re.search(r"_lookup<(?P<body>[^;]*?)>\(\s*'" + re.escape(name) + r"'\);",
                      src, re.S)
        if not m or "Function(" not in m.group("body"):
            continue
        first = re.split(r"[,)>\s]", m.group("body").split("Function(", 1)[-1].strip(),
                         maxsplit=1)[0]
        if first != "ffi.Int64":
            bad.append(f"{name}: {first}")
    return bad


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--bridge", default=str(DEFAULT_BRIDGE))
    ap.add_argument("--io", default=str(DEFAULT_IO))
    a = ap.parse_args()
    bridge, io = Path(a.bridge), Path(a.io)
    if not bridge.exists() or not io.exists():
        sys.exit(f"missing input: {bridge if not bridge.exists() else io}")

    io_src = io.read_text(encoding="utf-8", errors="ignore")
    src = bridge.read_text(encoding="utf-8")
    by_value = frozenset(re.findall(r"final class (\w+)", src))
    sigs = parse_signatures(io)

    stats = {"methods": 0, "lookups": 0, "runtime": 0, "structs": 0,
             "typedef": 0, "leftover_bool": 0, "unmatched": []}
    try:
        for name, (args, ret) in sigs.items():
            if f"_{name}Ptr" not in src:
                continue
            ffi_ret, dart_ret = ret_types(ret, by_value)
            fargs, dargs, names = [], [], []
            for n, t in args:
                f, d = dart_of(t, by_value)
                fargs.append(f)
                dargs.append(d)
                names.append(n)
            src, hit = rewrite_signature(src, name, fargs, dargs, ffi_ret, dart_ret, names)
            stats["methods"] += 1 if hit >= 3 else 0
            stats["lookups"] += hit
            if hit < 3:
                stats["unmatched"].append(f"{name}({hit}/3)")

        for name, (fargs, ffi_ret, dargs, dart_ret) in RUNTIME_SIGS.items():
            if f"_{name}Ptr" not in src:
                continue
            src, hit = rewrite_signature(src, name, fargs, dargs, ffi_ret, dart_ret,
                                         ["ptr", "handle", "obj"][:len(fargs)] or ["x"])
            stats["runtime"] += 1 if hit else 0

        src, n = BOGUS_TYPEDEF_RE.subn("\n", src)
        stats["typedef"] = n
        if "typedef DartPostCObjectFnType" not in src:
            for anchor in ("typedef XserverRegion = XID;", "const int VIDEO_QUEUE_SIZE"):
                k = src.find(anchor)
                if k >= 0:
                    src = src[:k] + POSTCOOBJECT_TYPEDEF + "\n\n" + src[k:]
                    break
        src, stats["structs"] = repair_structs(src, io_src)
        src, extra = fix_leftover_bools(src)
        stats["leftover_bool"] = extra
    except KeyError as e:
        sys.exit(f"fix_generated_bridge: unmapped Rust type {e}, refusing to write")

    problems = []
    if "Pointer<bool>" in src:
        problems.append(f"{src.count('Pointer<bool>')} 'ffi.Pointer<bool>' left")
    if re.search(r"^typedef bool =", src, re.M):
        problems.append("shadowing 'typedef bool' still present")
    bad_ports = check_ports(src, sigs)
    if bad_ports:
        problems.append("4 byte port in: " + ", ".join(bad_ports[:6]))
    if problems:
        sys.exit("fix_generated_bridge failed: " + "; ".join(problems))

    if src != bridge.read_text(encoding="utf-8"):
        bridge.write_text(src, encoding="utf-8")
    print(f"fix_generated_bridge: {stats['methods']} wire fns rewritten, "
          f"{stats['lookups']} statements, {stats['runtime']} frb runtime fns, "
          f"{stats['structs']} structs, typedef removed={stats['typedef']}, "
          f"{stats['leftover_bool']} leftover bools"
          + (f", incomplete: {stats['unmatched'][:5]}" if stats["unmatched"] else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
