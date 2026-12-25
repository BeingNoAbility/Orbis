#!/usr/bin/env python3
"""Unit tests for scripts/verify_android_16kb.py."""

from __future__ import annotations

import os
import struct
import tempfile
import unittest
import zipfile

try:
    from scripts import verify_android_16kb as verifier
except ImportError:
    import verify_android_16kb as verifier


def build_elf64(load_alignments: list[int], *, little_endian: bool = True) -> bytes:
    """Construct a minimal valid ELF64 binary with the specified PT_LOAD alignments."""
    endian = "<" if little_endian else ">"
    e_phoff = 64
    e_phentsize = 56
    e_phnum = len(load_alignments)

    ident = bytearray(16)
    ident[0:4] = b"\x7fELF"
    ident[4] = verifier.ELFCLASS64
    ident[5] = 1 if little_endian else 2
    ident[6] = 1

    header = bytes(ident) + struct.pack(
        f"{endian}HHIQQQIHHHHHH",
        3,  # ET_DYN
        183,  # EM_AARCH64
        1,
        0,
        e_phoff,
        0,
        0,
        64,
        e_phentsize,
        e_phnum,
        0,
        0,
        0,
    )
    phdrs = bytearray()
    for align in load_alignments:
        phdrs.extend(
            struct.pack(
                f"{endian}IIQQQQQQ",
                verifier.PT_LOAD,
                5,
                0,
                0,
                0,
                0x1000,
                0x1000,
                align,
            )
        )
    return header + bytes(phdrs)


def build_elf32() -> bytes:
    """Construct a minimal valid ELF32 binary header."""
    data = bytearray(64)
    data[0:4] = b"\x7fELF"
    data[4] = verifier.ELFCLASS32
    data[5] = 1
    data[6] = 1
    return bytes(data)


def write_zip_with_alignment(
    path: str,
    entries: list[tuple[str, bytes, int, bool]],
) -> None:
    """Write a ZIP archive with optional 16 KB alignment via Local File Header extra padding.

    Each entry is `(filename, payload, compress_type, align_16kb)`.
    """
    local_chunks: list[bytes] = []
    central_records: list[bytes] = []
    offset = 0

    for filename, payload, compress_type, align_16kb in entries:
        fname_bytes = filename.encode("utf-8")
        if compress_type == zipfile.ZIP_DEFLATED:
            import zlib

            compressor = zlib.compressobj(level=6, wbits=-zlib.MAX_WBITS)
            comp_data = compressor.compress(payload) + compressor.flush()
        else:
            comp_data = payload

        crc = zipfile.crc32(payload) & 0xFFFFFFFF
        extra = b""
        if align_16kb:
            base_data_offset = offset + 30 + len(fname_bytes)
            rem = base_data_offset % verifier.PAGE_16KB
            pad = (verifier.PAGE_16KB - rem) % verifier.PAGE_16KB
            extra = b"\x00" * pad

        lfh = struct.pack(
            "<4sHHHHHIIIHH",
            b"PK\x03\x04",
            20,
            0,
            compress_type,
            0,
            0,
            crc,
            len(comp_data),
            len(payload),
            len(fname_bytes),
            len(extra),
        )
        local_chunks.append(lfh + fname_bytes + extra + comp_data)

        # Intentionally leave central-directory extra empty (just like zipalign does)
        # to verify compute_zip_data_offset reads the Local File Header, not Central Dir.
        cdh = struct.pack(
            "<4sHHHHHHIIIHHHHHII",
            b"PK\x01\x02",
            20,
            20,
            0,
            compress_type,
            0,
            0,
            crc,
            len(comp_data),
            len(payload),
            len(fname_bytes),
            0,
            0,
            0,
            0,
            0,
            offset,
        )
        central_records.append(cdh + fname_bytes)
        offset += len(lfh) + len(fname_bytes) + len(extra) + len(comp_data)

    cd_offset = offset
    cd_blob = b"".join(central_records)
    eocd = struct.pack(
        "<4sHHHHIIH",
        b"PK\x05\x06",
        0,
        0,
        len(entries),
        len(entries),
        len(cd_blob),
        cd_offset,
        0,
    )
    with open(path, "wb") as fp:
        for chunk in local_chunks:
            fp.write(chunk)
        fp.write(cd_blob)
        fp.write(eocd)


class VerifyAndroid16KbTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp_dir = self._tmp.name

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_valid_arm64_apk_with_16kb_elf_and_16kb_zip_offset_passes(self) -> None:
        apk = os.path.join(self.tmp_dir, "orbis-android-arm64.apk")
        elf = build_elf64([16384, 65536])
        write_zip_with_alignment(
            apk,
            [
                ("AndroidManifest.xml", b"manifest", zipfile.ZIP_DEFLATED, False),
                ("lib/arm64-v8a/libflutter.so", elf, zipfile.ZIP_STORED, True),
                ("lib/arm64-v8a/librust_lib_orbis.so", elf, zipfile.ZIP_STORED, True),
                ("lib/arm64-v8a/libmedia3ext.so", elf, zipfile.ZIP_STORED, True),
            ],
        )
        self.assertTrue(verifier.verify_archive(apk))

    def test_arm64_apk_with_4kb_elf_alignment_fails(self) -> None:
        apk = os.path.join(self.tmp_dir, "orbis-android-arm64.apk")
        elf_ok = build_elf64([16384])
        elf_bad = build_elf64([16384, 4096])
        write_zip_with_alignment(
            apk,
            [
                ("lib/arm64-v8a/libflutter.so", elf_ok, zipfile.ZIP_STORED, True),
                ("lib/arm64-v8a/librust_lib_orbis.so", elf_bad, zipfile.ZIP_STORED, True),
            ],
        )
        self.assertFalse(verifier.verify_archive(apk))

    def test_arm64_apk_with_compressed_so_fails(self) -> None:
        apk = os.path.join(self.tmp_dir, "orbis-android-arm64.apk")
        elf = build_elf64([16384])
        write_zip_with_alignment(
            apk,
            [
                ("lib/arm64-v8a/libflutter.so", elf, zipfile.ZIP_STORED, True),
                ("lib/arm64-v8a/librust_lib_orbis.so", elf, zipfile.ZIP_DEFLATED, True),
            ],
        )
        self.assertFalse(verifier.verify_archive(apk))

    def test_arm64_apk_with_unaligned_zip_offset_fails(self) -> None:
        apk = os.path.join(self.tmp_dir, "orbis-android-arm64.apk")
        elf = build_elf64([16384])
        write_zip_with_alignment(
            apk,
            [
                ("AndroidManifest.xml", b"abc", zipfile.ZIP_STORED, False),
                ("lib/arm64-v8a/libflutter.so", elf, zipfile.ZIP_STORED, False),
                ("lib/arm64-v8a/librust_lib_orbis.so", elf, zipfile.ZIP_STORED, True),
            ],
        )
        self.assertFalse(verifier.verify_archive(apk))

    def test_valid_armv7_apk_passes_abi_completeness_and_elf32(self) -> None:
        apk = os.path.join(self.tmp_dir, "orbis-android-armv7.apk")
        elf32 = build_elf32()
        write_zip_with_alignment(
            apk,
            [
                ("lib/armeabi-v7a/libflutter.so", elf32, zipfile.ZIP_STORED, False),
                ("lib/armeabi-v7a/librust_lib_orbis.so", elf32, zipfile.ZIP_STORED, False),
            ],
        )
        self.assertTrue(verifier.verify_archive(apk))

    def test_armv7_apk_missing_rust_lib_fails(self) -> None:
        apk = os.path.join(self.tmp_dir, "orbis-android-armv7.apk")
        elf32 = build_elf32()
        write_zip_with_alignment(
            apk,
            [
                ("lib/armeabi-v7a/libflutter.so", elf32, zipfile.ZIP_STORED, False),
            ],
        )
        self.assertFalse(verifier.verify_archive(apk))

    def test_forbidden_x86_64_abi_in_release_artifact_fails(self) -> None:
        apk = os.path.join(self.tmp_dir, "orbis-android-arm64.apk")
        elf = build_elf64([16384])
        write_zip_with_alignment(
            apk,
            [
                ("lib/arm64-v8a/libflutter.so", elf, zipfile.ZIP_STORED, True),
                ("lib/arm64-v8a/librust_lib_orbis.so", elf, zipfile.ZIP_STORED, True),
                ("lib/x86_64/libmedia3ext.so", elf, zipfile.ZIP_STORED, True),
            ],
        )
        self.assertFalse(verifier.verify_archive(apk))

    def test_valid_play_aab_with_debug_symbols_passes_and_missing_symbols_fails(self) -> None:
        aab_ok = os.path.join(self.tmp_dir, "orbis-play-release.aab")
        elf64 = build_elf64([16384])
        elf32 = build_elf32()
        write_zip_with_alignment(
            aab_ok,
            [
                ("base/lib/arm64-v8a/libflutter.so", elf64, zipfile.ZIP_DEFLATED, False),
                ("base/lib/arm64-v8a/librust_lib_orbis.so", elf64, zipfile.ZIP_DEFLATED, False),
                ("base/lib/armeabi-v7a/libflutter.so", elf32, zipfile.ZIP_DEFLATED, False),
                ("base/lib/armeabi-v7a/librust_lib_orbis.so", elf32, zipfile.ZIP_DEFLATED, False),
                (
                    "BUNDLE-METADATA/com.android.tools.build.debugsymbols/arm64-v8a/librust_lib_orbis.so.sym",
                    b"sym",
                    zipfile.ZIP_DEFLATED,
                    False,
                ),
            ],
        )
        self.assertTrue(verifier.verify_archive(aab_ok))

        aab_no_sym = os.path.join(self.tmp_dir, "orbis-play-nosym.aab")
        write_zip_with_alignment(
            aab_no_sym,
            [
                ("base/lib/arm64-v8a/libflutter.so", elf64, zipfile.ZIP_DEFLATED, False),
                ("base/lib/arm64-v8a/librust_lib_orbis.so", elf64, zipfile.ZIP_DEFLATED, False),
            ],
        )
        self.assertFalse(verifier.verify_archive(aab_no_sym))


if __name__ == "__main__":
    unittest.main()
