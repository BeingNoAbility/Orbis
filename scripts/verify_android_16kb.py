#!/usr/bin/env python3
"""Verify 16 KB ELF page-size alignment and native packaging invariants for Android APK/AAB files.

Usage:
    python3 scripts/verify_android_16kb.py path/to/app.apk [path/to/app.aab ...]

Checks performed on every archive:
  1. Every 64-bit native library (`arm64-v8a` and `x86_64`) has all `PT_LOAD`
     segments aligned to at least 16384 bytes (0x4000), required by Google Play
     for Android 15+ 16 KB page-size devices.
  2. Core Rust library `librust_lib_orbis.so` is present in the 64-bit ABI set.
  3. For `.aab` bundles, verifies native debug symbols (`SYMBOL_TABLE`) are
     embedded under `BUNDLE-METADATA/com.android.tools.build.debugsymbols/`.
"""

from __future__ import annotations

import collections
import os
import struct
import sys
import zipfile

PAGE_16KB = 16384
ELF_MAGIC = b"\x7fELF"
ELFCLASS64 = 2
PT_LOAD = 1
ABIS_64BIT = ("arm64-v8a", "x86_64")
CORE_RUST_LIB = "librust_lib_orbis.so"
FLUTTER_ENGINE_LIB = "libflutter.so"


def parse_elf64_load_alignments(data: bytes) -> list[int]:
    if len(data) < 64 or data[:4] != ELF_MAGIC:
        raise ValueError("not a valid ELF binary")
    if data[4] != ELFCLASS64:
        raise ValueError(f"expected ELFCLASS64 (2), got {data[4]}")
    endian = "<" if data[5] == 1 else ">"
    e_phoff = struct.unpack_from(f"{endian}Q", data, 32)[0]
    e_phentsize = struct.unpack_from(f"{endian}H", data, 54)[0]
    e_phnum = struct.unpack_from(f"{endian}H", data, 56)[0]
    aligns: list[int] = []
    for i in range(e_phnum):
        off = e_phoff + i * e_phentsize
        if off + 56 > len(data):
            raise ValueError("truncated ELF program header table")
        p_type = struct.unpack_from(f"{endian}I", data, off)[0]
        if p_type == PT_LOAD:
            p_align = struct.unpack_from(f"{endian}Q", data, off + 48)[0]
            aligns.append(p_align)
    return aligns


def extract_so_abi(member: str) -> str | None:
    if not member.endswith(".so"):
        return None
    parts = member.split("/")
    for idx, part in enumerate(parts):
        if part == "lib" and idx + 2 < len(parts):
            return parts[idx + 1]
    return None


def verify_archive(archive_path: str) -> bool:
    if not os.path.isfile(archive_path):
        print(f"FAIL: archive not found: {archive_path}", file=sys.stderr)
        return False

    is_aab = archive_path.lower().endswith(".aab")
    ok = True
    checked_64bit = 0
    found_debug_symbols = False
    libs_by_abi: dict[str, set[str]] = collections.defaultdict(set)

    with zipfile.ZipFile(archive_path, "r") as zf:
        names = sorted(zf.namelist())
        for name in names:
            if name.startswith("BUNDLE-METADATA/com.android.tools.build.debugsymbols/"):
                found_debug_symbols = True
            abi = extract_so_abi(name)
            if abi is None:
                continue
            libs_by_abi[abi].add(os.path.basename(name))
            if abi not in ABIS_64BIT:
                continue
            checked_64bit += 1
            data = zf.read(name)
            try:
                aligns = parse_elf64_load_alignments(data)
            except ValueError as exc:
                print(f"FAIL {archive_path}::{name}: {exc}", file=sys.stderr)
                ok = False
                continue
            if not aligns or any(a < PAGE_16KB for a in aligns):
                hex_aligns = [hex(a) for a in aligns]
                print(
                    f"FAIL {archive_path}::{name}: PT_LOAD p_align={hex_aligns} (< 0x4000)",
                    file=sys.stderr,
                )
                ok = False
            else:
                hex_aligns = [hex(a) for a in aligns]
                print(f"OK   {name} p_align={hex_aligns}")

    if checked_64bit == 0:
        print(
            f"FAIL: no 64-bit native libraries found in {archive_path}",
            file=sys.stderr,
        )
        ok = False

    # Every bundled ABI must contain both Flutter engine and Rust core; catches
    # orphan third-party AAR ABI splits (e.g. x86_64 without libflutter.so).
    for abi, libs in sorted(libs_by_abi.items()):
        missing = [lib for lib in (FLUTTER_ENGINE_LIB, CORE_RUST_LIB) if lib not in libs]
        if missing:
            print(
                f"FAIL: incomplete ABI '{abi}' in {archive_path} (missing {missing}; found {sorted(libs)})",
                file=sys.stderr,
            )
            ok = False

    if is_aab and not found_debug_symbols:
        print(
            f"FAIL: missing BUNDLE-METADATA/com.android.tools.build.debugsymbols/ in {archive_path}",
            file=sys.stderr,
        )
        ok = False

    status = "PASS" if ok else "FAIL"
    print(
        f"[{status}] {archive_path}: {checked_64bit} 64-bit .so checked, "
        f"abis={sorted(libs_by_abi.keys())}"
        + (f", debugSymbols={found_debug_symbols}" if is_aab else "")
    )
    return ok


def main(argv: list[str]) -> int:
    if not argv:
        print(
            "Usage: python3 scripts/verify_android_16kb.py <apk-or-aab> [...]",
            file=sys.stderr,
        )
        return 2
    all_ok = True
    for path in argv:
        if not verify_archive(path):
            all_ok = False
    return 0 if all_ok else 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
