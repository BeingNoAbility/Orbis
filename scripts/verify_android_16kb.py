#!/usr/bin/env python3
"""Verify 16 KB ELF/ZIP alignment and native packaging invariants for Android APK/AAB files.

Usage:
    python3 scripts/verify_android_16kb.py [--require-64bit] path/to/app.apk [path/to/app.aab ...]

Checks performed on every archive:
  1. At least one native library is bundled, and forbidden release ABIs (`x86`, `x86_64`)
     are absent so release artifacts never ship broken third-party AAR ABI splits.
  2. Every bundled ABI contains both `libflutter.so` and `librust_lib_orbis.so`.
  3. Every 64-bit native library (`arm64-v8a`) has all ELF64 `PT_LOAD` segments aligned
     to at least 16384 bytes (0x4000), required by Google Play for Android 15+ 16 KB devices.
  4. For `.apk` files containing 64-bit `.so` libraries, every 64-bit `.so` MUST be stored
     uncompressed (`ZIP_STORED`) AND its local-file-header payload offset MUST be 16 KB
     aligned (`data_offset % 16384 == 0`), matching `useLegacyPackaging = false`.
  5. Every 32-bit native library (`armeabi-v7a`) is a valid ELF32 binary.
  6. For `.aab` bundles (and `arm64` APKs or `--require-64bit`), `arm64-v8a` is required;
     `.aab` bundles must also embed native debug symbols under
     `BUNDLE-METADATA/com.android.tools.build.debugsymbols/`.
"""

from __future__ import annotations

import collections
import os
import struct
import sys
import zipfile
from typing import BinaryIO

PAGE_16KB = 16384
ELF_MAGIC = b"\x7fELF"
ELFCLASS32 = 1
ELFCLASS64 = 2
PT_LOAD = 1
ZIP_LFH_MAGIC = b"PK\x03\x04"

ABIS_64BIT = ("arm64-v8a", "x86_64")
ABIS_32BIT = ("armeabi-v7a", "x86")
FORBIDDEN_RELEASE_ABIS = ("x86", "x86_64")
CORE_RUST_LIB = "librust_lib_orbis.so"
FLUTTER_ENGINE_LIB = "libflutter.so"
DEBUG_SYMBOLS_PREFIX = "BUNDLE-METADATA/com.android.tools.build.debugsymbols/"


def parse_elf64_load_alignments(data: bytes) -> list[int]:
    """Return `p_align` for every `PT_LOAD` segment in an ELF64 binary."""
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


def validate_elf32_header(data: bytes) -> None:
    """Validate that `data` begins with a well-formed ELF32 header."""
    if len(data) < 52 or data[:4] != ELF_MAGIC:
        raise ValueError("not a valid ELF binary")
    if data[4] != ELFCLASS32:
        raise ValueError(f"expected ELFCLASS32 (1), got {data[4]}")


def compute_zip_data_offset(fp: BinaryIO, zinfo: zipfile.ZipInfo) -> int:
    """Compute exact file-payload offset from the ZIP Local File Header (not Central Directory)."""
    fp.seek(zinfo.header_offset)
    lfh = fp.read(30)
    if len(lfh) < 30 or lfh[:4] != ZIP_LFH_MAGIC:
        raise ValueError(f"invalid ZIP local file header at offset {zinfo.header_offset}")
    fname_len, extra_len = struct.unpack_from("<HH", lfh, 26)
    return zinfo.header_offset + 30 + fname_len + extra_len


def extract_so_abi(member: str) -> str | None:
    """Extract Android ABI segment from `<...>/lib/<abi>/<name>.so`, or None."""
    if not member.endswith(".so"):
        return None
    parts = member.split("/")
    for idx, part in enumerate(parts):
        if part == "lib" and idx + 2 < len(parts):
            return parts[idx + 1]
    return None


def verify_archive(archive_path: str, *, require_64bit: bool = False) -> bool:
    if not os.path.isfile(archive_path):
        print(f"FAIL: archive not found: {archive_path}", file=sys.stderr)
        return False

    lower_name = os.path.basename(archive_path).lower()
    is_aab = lower_name.endswith(".aab")
    is_apk = lower_name.endswith(".apk")
    must_have_64bit = require_64bit or is_aab or ("arm64" in lower_name)

    ok = True
    checked_64bit = 0
    checked_32bit = 0
    found_debug_symbols = False
    libs_by_abi: dict[str, set[str]] = collections.defaultdict(set)

    with open(archive_path, "rb") as raw_fp, zipfile.ZipFile(raw_fp, "r") as zf:
        for zinfo in sorted(zf.infolist(), key=lambda info: info.filename):
            name = zinfo.filename
            if name.startswith(DEBUG_SYMBOLS_PREFIX):
                found_debug_symbols = True
            abi = extract_so_abi(name)
            if abi is None:
                continue
            libs_by_abi[abi].add(os.path.basename(name))

            if abi in FORBIDDEN_RELEASE_ABIS:
                print(
                    f"FAIL {archive_path}::{name}: forbidden release ABI '{abi}' bundled",
                    file=sys.stderr,
                )
                ok = False
                continue

            data = zf.read(zinfo)
            if abi in ABIS_64BIT:
                checked_64bit += 1
                try:
                    aligns = parse_elf64_load_alignments(data)
                except ValueError as exc:
                    print(f"FAIL {archive_path}::{name}: {exc}", file=sys.stderr)
                    ok = False
                    continue
                elf_ok = True
                if not aligns or any(a < PAGE_16KB for a in aligns):
                    hex_aligns = [hex(a) for a in aligns]
                    print(
                        f"FAIL {archive_path}::{name}: PT_LOAD p_align={hex_aligns} (< 0x4000)",
                        file=sys.stderr,
                    )
                    ok = False
                    elf_ok = False
                if is_apk:
                    if zinfo.compress_type != zipfile.ZIP_STORED:
                        print(
                            f"FAIL {archive_path}::{name}: compress_type={zinfo.compress_type} "
                            f"(expected ZIP_STORED=0 for 16 KB APK alignment)",
                            file=sys.stderr,
                        )
                        ok = False
                    else:
                        try:
                            data_offset = compute_zip_data_offset(raw_fp, zinfo)
                        except ValueError as exc:
                            print(f"FAIL {archive_path}::{name}: {exc}", file=sys.stderr)
                            ok = False
                        else:
                            if data_offset % PAGE_16KB != 0:
                                print(
                                    f"FAIL {archive_path}::{name}: ZIP data_offset={hex(data_offset)} "
                                    f"is not 16 KB aligned (mod 0x4000 = {hex(data_offset % PAGE_16KB)})",
                                    file=sys.stderr,
                                )
                                ok = False
                            elif elf_ok:
                                hex_aligns = [hex(a) for a in aligns]
                                print(
                                    f"OK   {name} p_align={hex_aligns} "
                                    f"zip_offset={hex(data_offset)} (ZIP_STORED)"
                                )
                elif elf_ok:
                    hex_aligns = [hex(a) for a in aligns]
                    print(f"OK   {name} p_align={hex_aligns}")
            elif abi in ABIS_32BIT:
                checked_32bit += 1
                try:
                    validate_elf32_header(data)
                except ValueError as exc:
                    print(f"FAIL {archive_path}::{name}: {exc}", file=sys.stderr)
                    ok = False
                else:
                    print(f"OK   {name} (ELF32)")

    if not libs_by_abi:
        print(
            f"FAIL: no native libraries found in {archive_path}",
            file=sys.stderr,
        )
        ok = False

    if must_have_64bit and checked_64bit == 0:
        print(
            f"FAIL: no 64-bit native libraries found in {archive_path}",
            file=sys.stderr,
        )
        ok = False

    for abi, libs in sorted(libs_by_abi.items()):
        if abi in FORBIDDEN_RELEASE_ABIS:
            continue
        missing = [lib for lib in (FLUTTER_ENGINE_LIB, CORE_RUST_LIB) if lib not in libs]
        if missing:
            print(
                f"FAIL: incomplete ABI '{abi}' in {archive_path} "
                f"(missing {missing}; found {sorted(libs)})",
                file=sys.stderr,
            )
            ok = False

    if is_aab and not found_debug_symbols:
        print(
            f"FAIL: missing {DEBUG_SYMBOLS_PREFIX} in {archive_path}",
            file=sys.stderr,
        )
        ok = False

    status = "PASS" if ok else "FAIL"
    print(
        f"[{status}] {archive_path}: {checked_64bit} 64-bit .so, {checked_32bit} 32-bit .so checked, "
        f"abis={sorted(libs_by_abi.keys())}"
        + (f", debugSymbols={found_debug_symbols}" if is_aab else "")
    )
    return ok


def main(argv: list[str]) -> int:
    require_64bit = False
    paths: list[str] = []
    for arg in argv:
        if arg == "--require-64bit":
            require_64bit = True
        else:
            paths.append(arg)
    if not paths:
        print(
            "Usage: python3 scripts/verify_android_16kb.py [--require-64bit] <apk-or-aab> [...]",
            file=sys.stderr,
        )
        return 2
    all_ok = True
    for path in paths:
        if not verify_archive(path, require_64bit=require_64bit):
            all_ok = False
    return 0 if all_ok else 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
