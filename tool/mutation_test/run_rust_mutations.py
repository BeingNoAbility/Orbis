#!/usr/bin/env python3
"""Zero-extra-toolchain sandboxed Rust curated mutation runner (21 mutants).

Pure Python 3 standard library only — requires zero Dart/Flutter setup so
`rust-core-linux` can run it directly in parallel with `flutter-verify`.

Guarantees:
  1. Never mutates the live repository: copies `rust/` (excluding `target/`)
     plus `test/fixtures/canonical_path_vectors.json` into an isolated
     temporary sandbox sharing a dedicated `CARGO_TARGET_DIR`.
  2. Symbol-scoped unique-match preflight (`count != 1` exits 2 loudly).
  3. Mandatory unmutated baseline PASS check across every targeted test binary
     before counting any test failure as a mutant kill.
  4. Compile failures (`error[E`, `could not compile`) and toolchain crashes
     are FATAL — ONLY genuine `test result: FAILED.` with `>= 1 failed` counts
     as a real kill.
  5. Enforces 100% real kills (21/21).

Usage:
  python3 tool/mutation_test/run_rust_mutations.py
  python3 tool/mutation_test/run_rust_mutations.py --filter R-PRX
  python3 tool/mutation_test/run_rust_mutations.py --preflight-only
"""

from __future__ import annotations

import argparse
import concurrent.futures
import dataclasses
import os
import re
import shutil
import subprocess
import sys
import threading
import time
from pathlib import Path


@dataclasses.dataclass(frozen=True)
class RustMutant:
    id: str
    module: str
    file_path: str
    symbol: str
    description: str
    target: str
    replacement: str
    cargo_args: tuple[str, ...]


CURATED_RUST_MUTANTS: tuple[RustMutant, ...] = (
    # 1. Canonical Virtual Paths & Basename Guard (2 mutants)
    RustMutant(
        id="R-PATH-01",
        module="models::paths",
        file_path="rust/src/models/paths.rs",
        symbol="normalize_virtual_path_inner",
        description="Disable .. stack pop clamping in normalize_virtual_path_inner",
        target="stack.pop();",
        replacement="let _ = &mut stack;",
        cargo_args=("--test", "canonical_path_contract_tests"),
    ),
    RustMutant(
        id="R-PATH-02",
        module="models::paths",
        file_path="rust/src/models/paths.rs",
        symbol="validate_entry_name",
        description='Allow ".." parent traversal segment in validate_entry_name',
        target='|| name == ".."',
        replacement="|| false",
        cargo_args=("--test", "canonical_path_contract_tests"),
    ),
    # 2. Local Filesystem Path & Self-Nesting Safety (2 mutants)
    RustMutant(
        id="R-LOC-02",
        module="storage::local::paths",
        file_path="rust/src/storage/local/paths.rs",
        symbol="normalize_unc_tail",
        description="Drop UNC share-root .. pop clamping in normalize_unc_tail",
        target="rel.pop();",
        replacement="let _ = &mut rel;",
        cargo_args=("--test", "canonical_path_contract_tests"),
    ),
    RustMutant(
        id="R-LOC-03",
        module="storage::local::ops",
        file_path="rust/src/storage/local/ops.rs",
        symbol="check_self_nesting",
        description="Disable dst-inside-src self-nesting rejection in check_self_nesting",
        target="if dst_resolved.starts_with(&src_canon) && dst_resolved != src_canon {",
        replacement=(
            "if false && dst_resolved.starts_with(&src_canon) "
            "&& dst_resolved != src_canon {"
        ),
        cargo_args=(
            "--test",
            "local_and_relay_tests",
            "local_copy_rejects_self_nesting_through_symlink_into_uncreated_descendant",
        ),
    ),
    # 3. Cryptography AEAD AAD Binding & Constant-Time Tag Comparison (2 mutants)
    RustMutant(
        id="R-CRY-01",
        module="crypto",
        file_path="rust/src/crypto.rs",
        symbol="build_folder_aad",
        description="Drop server_id binding from folder AEAD Associated Data",
        target="aad.extend_from_slice(server_id.as_bytes());",
        replacement="let _ = server_id;",
        cargo_args=("--lib", "crypto"),
    ),
    RustMutant(
        id="R-CRY-02",
        module="crypto",
        file_path="rust/src/crypto.rs",
        symbol="ct_eq",
        description="Accept same-length mismatched bytes in constant-time ct_eq",
        target="a.ct_eq(b).into()",
        replacement="a.len() == b.len()",
        cargo_args=("--lib", "crypto"),
    ),
    # 4. Server Repository Password Scrub (1 mutant)
    RustMutant(
        id="R-SRV-01",
        module="db::repository::servers",
        file_path="rust/src/db/repository/servers.rs",
        symbol="upsert_server",
        description="Skip plaintext password scrub before returning ServerConfig",
        target="config.password.clear();",
        replacement="let _ = &mut config;",
        cargo_args=("--test", "db_tests", "server_crud_round_trip"),
    ),
    # 5. Local Streaming Proxy Auth, Redirect, SSRF & 64-Bit Bounds (4 mutants)
    RustMutant(
        id="R-PRX-01",
        module="proxy",
        file_path="rust/src/proxy/mod.rs",
        symbol="handle_stream",
        description="Bypass proxy bearer access_token check in handle_stream",
        target="if !crate::crypto::ct_eq(token.as_bytes(), state.access_token.as_bytes()) {",
        replacement=(
            "if false && !crate::crypto::ct_eq("
            "token.as_bytes(), state.access_token.as_bytes()) {"
        ),
        cargo_args=(
            "--test",
            "transfer_and_proxy_tests",
            "proxy_rejects_wrong_token_and_unknown_session",
        ),
    ),
    RustMutant(
        id="R-PRX-02",
        module="proxy::http_client",
        file_path="rust/src/proxy/http_client.rs",
        symbol="send_preserving_headers",
        description="Stop stripping Authorization/Cookie on cross-origin 302 redirect",
        target="if !same_origin && is_sensitive_auth_header(&h.name) {",
        replacement="if false && !same_origin && is_sensitive_auth_header(&h.name) {",
        cargo_args=(
            "--test",
            "transfer_and_proxy_tests",
            "proxy_strips_authorization_on_cross_origin_302",
        ),
    ),
    RustMutant(
        id="R-PRX-03",
        module="proxy::http_client",
        file_path="rust/src/proxy/http_client.rs",
        symbol="validate_redirect_target",
        description="Allow cross-host SSRF redirect pivot into loopback addresses",
        target="if is_loopback_host(next_host) && !initial_is_loopback {",
        replacement="if false && is_loopback_host(next_host) && !initial_is_loopback {",
        cargo_args=("--lib", "proxy::http_client"),
    ),
    RustMutant(
        id="R-PRX-04",
        module="proxy::block_cache",
        file_path="rust/src/proxy/block_cache.rs",
        symbol="compute_block_slice_bounds",
        description="Drop 64-bit block_len clamp before usize conversion on >4 GiB ranges",
        target=(
            "    let end_u64 = req_end\n"
            "        .saturating_sub(block_start)\n"
            "        .saturating_add(1)\n"
            "        .min(block_len_u64);"
        ),
        replacement=(
            "    let end_u64 = req_end\n"
            "        .saturating_sub(block_start)\n"
            "        .saturating_add(1);"
        ),
        cargo_args=("--lib", "proxy::block_cache"),
    ),
    # 6. TV QR Pairing PIN Guard (1 mutant)
    RustMutant(
        id="R-PAIR-01",
        module="proxy::pairing",
        file_path="rust/src/proxy/pairing.rs",
        symbol="handle_submit",
        description="Bypass constant-time 6-digit PIN verification in pairing submit",
        target="if !crate::crypto::ct_eq(payload.pin.trim().as_bytes(), state.pin.as_bytes()) {",
        replacement=(
            "if false && !crate::crypto::ct_eq("
            "payload.pin.trim().as_bytes(), state.pin.as_bytes()) {"
        ),
        cargo_args=(
            "--test",
            "pairing_and_archive_tests",
            "pairing_server_validates_token_pin_and_blocks_replay",
        ),
    ),
    # 7. Online ZIP/CBZ Archive Integrity & Status Guards (2 mutants)
    RustMutant(
        id="R-ARC-01",
        module="archive",
        file_path="rust/src/archive/mod.rs",
        symbol="extract_zip_entry",
        description="Skip CRC-32 verification when expected_crc32 == 0 on non-empty entry",
        target="if actual_crc32 != expected_crc32 {",
        replacement="if expected_crc32 != 0 && actual_crc32 != expected_crc32 {",
        cargo_args=(
            "--test",
            "pairing_and_archive_tests",
            "zip_peeker_rejects_non_2xx_head_and_zero_crc32_on_non_empty_entry",
        ),
    ),
    RustMutant(
        id="R-ARC-02",
        module="archive",
        file_path="rust/src/archive/mod.rs",
        symbol="extract_zip_entry",
        description="Bypass 64 MiB MAX_EXTRACT_BYTES zip-bomb cap in extract_zip_entry",
        target="if comp_len > MAX_EXTRACT_BYTES || uncomp_len > MAX_EXTRACT_BYTES {",
        replacement=(
            "if false && (comp_len > MAX_EXTRACT_BYTES "
            "|| uncomp_len > MAX_EXTRACT_BYTES) {"
        ),
        cargo_args=(
            "--test",
            "pairing_and_archive_tests",
            "zip_extract_enforces_64mib_decompression_cap",
        ),
    ),
    # 8. Transfer Downloader, Planner & AIMD Concurrency Safety (4 mutants)
    RustMutant(
        id="R-XFR-01",
        module="transfer::downloader::single",
        file_path="rust/src/transfer/downloader/single.rs",
        symbol="download_single_stream",
        description="Bypass premature-EOF stream error & truncation guard before finalizing .part",
        target=(
            "        let Some(chunk) = next else {\n"
            "            break;\n"
            "        };\n"
            "        let bytes = chunk?;\n"
            "        file.write_all(&bytes)\n"
            "            .await\n"
            "            .map_err(|e| CoreError::Io(format!(\"failed to write {part_path:?}: {e}\")))?;\n"
            "        ctx.rate_limiter.acquire(bytes.len(), &ctx.control).await;\n"
            "        let len_i64 = i64::try_from(bytes.len()).unwrap_or(i64::MAX);\n"
            "        transferred = transferred.saturating_add(len_i64);\n"
            "\n"
            "        let elapsed = last_flush.elapsed();\n"
            "        if elapsed.as_millis() >= PROGRESS_INTERVAL_MS {\n"
            "            let speed = compute_speed_bps(transferred.saturating_sub(last_bytes), elapsed);\n"
            "            last_flush = Instant::now();\n"
            "            last_bytes = transferred;\n"
            "            let tid_u = ctx.task_id.clone();\n"
            "            let ts = now_ms();\n"
            "            ctx.db\n"
            "                .run_blocking(move |db| {\n"
            "                    db.update_transfer_progress(\n"
            "                        &tid_u,\n"
            "                        &crate::db::repository::TransferProgressUpdate {\n"
            "                            transferred_bytes: transferred,\n"
            "                            total_bytes: total,\n"
            "                            status: TransferStatus::Running,\n"
            "                            error_code: None,\n"
            "                            error_message: None,\n"
            "                            updated_at: ts,\n"
            "                        },\n"
            "                    )\n"
            "                })\n"
            "                .await?;\n"
            "            let _ = ctx.tx.send(TransferProgressEvent {\n"
            "                task_id: ctx.task_id.clone(),\n"
            "                transferred_bytes: transferred,\n"
            "                total_bytes: total,\n"
            "                speed_bytes_per_sec: speed,\n"
            "                status: TransferStatus::Running,\n"
            "                error_code: None,\n"
            "                error_message: None,\n"
            "            });\n"
            "        }\n"
            "    }\n"
            "\n"
            "    file.flush()\n"
            "        .await\n"
            "        .map_err(|e| CoreError::Io(format!(\"failed to flush {part_path:?}: {e}\")))?;\n"
            "    drop(file);\n"
            "\n"
            "    if ctx.control.is_cancelled() {\n"
            "        let _ = tokio::fs::remove_file(&part_path).await;\n"
            "        return Err(CoreError::Cancelled);\n"
            "    }\n"
            "    if ctx.control.is_paused() {\n"
            "        return Err(CoreError::Cancelled);\n"
            "    }\n"
            "\n"
            "    // Never finalize a truncated file on premature upstream EOF (especially critical\n"
            "    // when Cut+Paste would subsequently delete the remote source file).\n"
            "    if total > 0 && transferred < total {"
        ),
        replacement=(
            "        let Some(chunk) = next else {\n"
            "            break;\n"
            "        };\n"
            "        let Ok(bytes) = chunk else {\n"
            "            break;\n"
            "        };\n"
            "        file.write_all(&bytes)\n"
            "            .await\n"
            "            .map_err(|e| CoreError::Io(format!(\"failed to write {part_path:?}: {e}\")))?;\n"
            "        ctx.rate_limiter.acquire(bytes.len(), &ctx.control).await;\n"
            "        let len_i64 = i64::try_from(bytes.len()).unwrap_or(i64::MAX);\n"
            "        transferred = transferred.saturating_add(len_i64);\n"
            "\n"
            "        let elapsed = last_flush.elapsed();\n"
            "        if elapsed.as_millis() >= PROGRESS_INTERVAL_MS {\n"
            "            let speed = compute_speed_bps(transferred.saturating_sub(last_bytes), elapsed);\n"
            "            last_flush = Instant::now();\n"
            "            last_bytes = transferred;\n"
            "            let tid_u = ctx.task_id.clone();\n"
            "            let ts = now_ms();\n"
            "            ctx.db\n"
            "                .run_blocking(move |db| {\n"
            "                    db.update_transfer_progress(\n"
            "                        &tid_u,\n"
            "                        &crate::db::repository::TransferProgressUpdate {\n"
            "                            transferred_bytes: transferred,\n"
            "                            total_bytes: total,\n"
            "                            status: TransferStatus::Running,\n"
            "                            error_code: None,\n"
            "                            error_message: None,\n"
            "                            updated_at: ts,\n"
            "                        },\n"
            "                    )\n"
            "                })\n"
            "                .await?;\n"
            "            let _ = ctx.tx.send(TransferProgressEvent {\n"
            "                task_id: ctx.task_id.clone(),\n"
            "                transferred_bytes: transferred,\n"
            "                total_bytes: total,\n"
            "                speed_bytes_per_sec: speed,\n"
            "                status: TransferStatus::Running,\n"
            "                error_code: None,\n"
            "                error_message: None,\n"
            "            });\n"
            "        }\n"
            "    }\n"
            "\n"
            "    file.flush()\n"
            "        .await\n"
            "        .map_err(|e| CoreError::Io(format!(\"failed to flush {part_path:?}: {e}\")))?;\n"
            "    drop(file);\n"
            "\n"
            "    if ctx.control.is_cancelled() {\n"
            "        let _ = tokio::fs::remove_file(&part_path).await;\n"
            "        return Err(CoreError::Cancelled);\n"
            "    }\n"
            "    if ctx.control.is_paused() {\n"
            "        return Err(CoreError::Cancelled);\n"
            "    }\n"
            "\n"
            "    if false && total > 0 && transferred < total {"
        ),
        cargo_args=(
            "--test",
            "transfer_and_proxy_tests",
            "single_stream_rejects_premature_eof",
        ),
    ),
    RustMutant(
        id="R-XFR-02",
        module="transfer::downloader::chunked",
        file_path="rust/src/transfer/downloader/chunked.rs",
        symbol="download_chunked",
        description="Treat mismatched upstream ETag as resumable in chunked downloader",
        target="(Some(old), Some(cur)) => old == cur,",
        replacement="(Some(old), Some(cur)) => { let _ = (old, cur); true }",
        cargo_args=(
            "--test",
            "transfer_and_proxy_tests",
            "transfer_manager_resumes_matching_etag_and_restarts_on_mismatch",
        ),
    ),
    RustMutant(
        id="R-XFR-03",
        module="transfer::planner",
        file_path="rust/src/transfer/planner.rs",
        symbol="plan_chunks",
        description="Introduce off-by-one overlap in chunk end calculation",
        target=".saturating_sub(1)",
        replacement=".saturating_sub(0)",
        cargo_args=("--lib", "transfer::planner"),
    ),
    RustMutant(
        id="R-XFR-04",
        module="transfer::aimd",
        file_path="rust/src/transfer/aimd.rs",
        symbol="on_rate_limited",
        description="Drop .max(1) floor in AIMD rate-limit decrease (deadlocks at 0)",
        target="let next = (cur / 2).max(1);",
        replacement="let next = cur / 2;",
        cargo_args=("--lib", "transfer::aimd"),
    ),
    # 9. OpenList Atomic Overwrite & WebDAV Propstat Filtering (2 mutants)
    RustMutant(
        id="R-OL-01",
        module="storage::openlist::ops",
        file_path="rust/src/storage/openlist/ops.rs",
        symbol="copy_item_atomic",
        description="Delete existing destination before staging copy succeeds",
        target="self.mkdir(&staging_dir).await?;",
        replacement=(
            "if overwrite { let _ = self.delete(&dst_norm, "
            "&[dst_name.to_string()]).await; }\n        "
            "self.mkdir(&staging_dir).await?;"
        ),
        cargo_args=(
            "--test",
            "storage_tests",
            "openlist_copy_overwrite_preserves_destination_if_copy_fails",
        ),
    ),
    RustMutant(
        id="R-DAV-01",
        module="storage::webdav::xml",
        file_path="rust/src/storage/webdav/xml.rs",
        symbol="parse_multistatus_inner",
        description="Merge non-2xx <propstat> blocks into DavEntry instead of filtering",
        target="if ps.is_ok() {",
        replacement="if true || ps.is_ok() {",
        cargo_args=(
            "--test",
            "storage_tests",
            "openlist_and_webdav_reject_invalid_entry_names_and_webdav_filters_403_propstat",
        ),
    ),
    # 10. SQLite Schema v5 -> v6 cover_path Migration (1 mutant)
    RustMutant(
        id="R-DB-V6-01",
        module="db",
        file_path="rust/src/db/mod.rs",
        symbol="configure_and_migrate",
        description="Skip SQLite v5 -> v6 cover_path migration block",
        target="if version < 6 {",
        replacement="if false && version < 6 {",
        cargo_args=(
            "--test",
            "db_tests",
            "migrates_v5_schema_to_v6_and_round_trips_cover_path",
        ),
    ),
)

_TEST_FAILED_RE = re.compile(
    r"test result:\s+FAILED\.\s+\d+\s+passed;\s+(\d+)\s+failed;"
)
_TEST_OK_RE = re.compile(
    r"test result:\s+ok\.\s+(\d+)\s+passed;\s+0\s+failed;"
)


def _skip_rust_non_code(source: str, idx: int) -> int:
    """Advance past Rust line/block comments, strings, raw strings, and char literals."""
    n = len(source)
    ch = source[idx]
    if ch == "/" and idx + 1 < n:
        nxt = source[idx + 1]
        if nxt == "/":
            nl = source.find("\n", idx + 2)
            return n if nl < 0 else nl + 1
        if nxt == "*":
            depth = 1
            cur = idx + 2
            while cur + 1 < n and depth > 0:
                if source[cur : cur + 2] == "/*":
                    depth += 1
                    cur += 2
                elif source[cur : cur + 2] == "*/":
                    depth -= 1
                    cur += 2
                else:
                    cur += 1
            return cur
    if ch == "r" and idx + 1 < n and source[idx + 1] in ('"', "#"):
        hashes = 0
        cur = idx + 1
        while cur < n and source[cur] == "#":
            hashes += 1
            cur += 1
        if cur < n and source[cur] == '"':
            end_seq = '"' + ("#" * hashes)
            end = source.find(end_seq, cur + 1)
            return n if end < 0 else end + len(end_seq)
    if ch == '"':
        cur = idx + 1
        while cur < n:
            if source[cur] == "\\":
                cur += 2
                continue
            if source[cur] == '"':
                return cur + 1
            cur += 1
        return n
    if ch == "'":
        # Distinguish char literals ('a', '\n', '\x00') from Rust lifetimes ('a).
        if idx + 2 < n and source[idx + 1] != "\\" and source[idx + 2] == "'":
            return idx + 3
        if idx + 1 < n and source[idx + 1] == "\\":
            cur = idx + 2
            while cur < n and source[cur] != "'":
                cur += 1
            return min(n, cur + 1)
    return idx


def _find_rust_symbol_span(source: str, symbol: str) -> tuple[int, int] | None:
    """Locate the balanced `{ ... }` body span of Rust function `symbol`."""
    pattern = re.compile(
        rf"(?:^|\n)[ \t]*(?:pub(?:\([^)]*\))?\s+)?(?:const\s+)?(?:async\s+)?"
        rf"fn\s+{re.escape(symbol)}\s*(?:<[^>]*>)?\s*\("
    )
    for match in pattern.finditer(source):
        # Walk from the opening `(` of params to the function body `{` at depth 0.
        open_paren = match.end() - 1
        n = len(source)
        i = open_paren
        paren_depth = 0
        angle_depth = 0
        body_open = -1
        while i < n:
            skipped = _skip_rust_non_code(source, i)
            if skipped != i:
                i = skipped
                continue
            ch = source[i]
            if ch == "(":
                paren_depth += 1
            elif ch == ")":
                paren_depth -= 1
            elif paren_depth == 0:
                if ch == "<":
                    angle_depth += 1
                elif ch == ">" and angle_depth > 0:
                    angle_depth -= 1
                elif ch == "{" and angle_depth == 0:
                    body_open = i
                    break
                elif ch == ";" and angle_depth == 0:
                    break
            i += 1
        if body_open < 0:
            continue

        brace_depth = 0
        j = body_open
        while j < n:
            skipped = _skip_rust_non_code(source, j)
            if skipped != j:
                j = skipped
                continue
            if source[j] == "{":
                brace_depth += 1
            elif source[j] == "}":
                brace_depth -= 1
                if brace_depth == 0:
                    return (body_open, j + 1)
            j += 1
    return None


def apply_mutant_strictly(source: str, mutant: RustMutant) -> str:
    """Apply `mutant` strictly inside its named symbol, failing loudly if count != 1."""
    if mutant.target == mutant.replacement:
        raise ValueError(
            f"Mutant {mutant.id} has identical target and replacement."
        )
    span = _find_rust_symbol_span(source, mutant.symbol)
    if span is None:
        raise ValueError(
            f"Mutant {mutant.id}: fn `{mutant.symbol}` not found in {mutant.file_path}."
        )
    start, end = span
    body = source[start:end]
    count = body.count(mutant.target)
    if count != 1:
        raise ValueError(
            f"Mutant {mutant.id} target in {mutant.file_path}::{mutant.symbol} "
            f"matched {count} times (expected exactly 1)!"
        )
    mutated_body = body.replace(mutant.target, mutant.replacement, 1)
    return source[:start] + mutated_body + source[end:]


def _sync_file_if_changed(src: Path, dst: Path) -> None:
    data = src.read_bytes()
    if dst.is_file() and dst.read_bytes() == data:
        return
    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_bytes(data)


def _sync_tree(src_dir: Path, dst_dir: Path, ignore_names: set[str]) -> None:
    dst_dir.mkdir(parents=True, exist_ok=True)
    expected: set[str] = set()
    for entry in src_dir.iterdir():
        if entry.name in ignore_names or entry.is_symlink():
            continue
        expected.add(entry.name)
        target = dst_dir / entry.name
        if entry.is_dir():
            if target.is_file():
                target.unlink()
            _sync_tree(entry, target, ignore_names)
        elif entry.is_file():
            if target.is_dir():
                shutil.rmtree(target)
            _sync_file_if_changed(entry, target)
    for existing in list(dst_dir.iterdir()):
        if existing.name not in expected:
            if existing.is_dir():
                shutil.rmtree(existing)
            else:
                existing.unlink()


def stage_rust_sandbox(repo_root: Path, sandbox_root: Path) -> Path:
    """Sync `rust/` (excluding `target/`) and shared path fixture into an isolated sandbox."""
    src_rust = repo_root / "rust"
    dst_rust = sandbox_root / "rust"
    _sync_tree(src_rust, dst_rust, {"target", ".DS_Store"})

    # Only `rlib` is needed for `cargo test --lib/--test`; dropping `cdylib` and
    # `staticlib` + setting `debug = 0` inside the isolated sandbox skips
    # re-linking a shared object, re-archiving a ~150 MB staticlib, and copying
    # massive DWARF debug tables on every single mutant.
    sandbox_cargo_toml = dst_rust / "Cargo.toml"
    cargo_text = (src_rust / "Cargo.toml").read_text(encoding="utf-8")
    cargo_text = re.sub(
        r'crate-type\s*=\s*\[[^\]]*\]',
        'crate-type = ["rlib"]',
        cargo_text,
        count=1,
    )
    if "[profile.dev]" not in cargo_text:
        cargo_text += "\n[profile.dev]\ndebug = 0\n"
    if not sandbox_cargo_toml.is_file() or sandbox_cargo_toml.read_text(encoding="utf-8") != cargo_text:
        sandbox_cargo_toml.write_text(cargo_text, encoding="utf-8")

    fixture_src = repo_root / "test" / "fixtures" / "canonical_path_vectors.json"
    if fixture_src.is_file():
        fixture_dst = sandbox_root / "test" / "fixtures" / "canonical_path_vectors.json"
        _sync_file_if_changed(fixture_src, fixture_dst)
    return sandbox_root


def run_cargo_test(
    sandbox_rust_dir: Path,
    cargo_args: tuple[str, ...],
    env: dict[str, str],
) -> tuple[int, str]:
    cmd = ["cargo", "test", *cargo_args]
    proc = subprocess.run(
        cmd,
        cwd=sandbox_rust_dir,
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        check=False,
    )
    return proc.returncode, proc.stdout


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Orbis zero-extra-toolchain curated Rust mutation runner (21 mutants)."
    )
    parser.add_argument(
        "--filter",
        default=None,
        help="Run only mutants whose id, module, or symbol matches substring (case-insensitive).",
    )
    parser.add_argument(
        "--preflight-only",
        action="store_true",
        help="Validate symbol-scoped unique target matches without running cargo test.",
    )
    parser.add_argument(
        "--jobs",
        type=int,
        default=2,
        help="Number of parallel isolated Cargo worker sandboxes (default: 2, max: 4).",
    )
    parser.add_argument(
        "--target-dir",
        default=None,
        help=(
            "Override base CARGO_TARGET_DIR for sandbox workers "
            "(defaults to $ORBIS_RUST_MUT_TARGET_DIR or <repo>/rust/target/mutation_sandbox)."
        ),
    )
    return parser.parse_args(argv)


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    repo_root = Path.cwd()

    if args.filter:
        needle = args.filter.lower()
        selected = [
            m
            for m in CURATED_RUST_MUTANTS
            if needle in m.id.lower()
            or needle in m.module.lower()
            or needle in m.symbol.lower()
        ]
    else:
        selected = list(CURATED_RUST_MUTANTS)

    if not selected:
        print(f'FATAL: No Rust mutants matched filter "{args.filter}".', file=sys.stderr)
        return 2

    # 1. Symbol-scoped unique-match preflight (count != 1 fails loudly).
    for mutant in selected:
        target_path = repo_root / mutant.file_path
        if not target_path.is_file():
            print(
                f"FATAL: Mutant {mutant.id} file not found: {mutant.file_path}",
                file=sys.stderr,
            )
            return 2
        source = target_path.read_text(encoding="utf-8")
        try:
            apply_mutant_strictly(source, mutant)
        except ValueError as exc:
            print(f"FATAL: {exc}", file=sys.stderr)
            return 2

    module_count = len({m.module for m in selected})
    print(
        f"Preflight PASS: {len(selected)}/{len(selected)} Rust mutants "
        f"uniquely anchored inside named symbols across {module_count} modules.",
        flush=True,
    )
    if args.preflight_only:
        return 0

    # Use a dedicated isolated target directory (inside gitignored `rust/target/`
    # so `Swatinem/rust-cache` preserves it across CI runs without touching the
    # main debug/release build artifacts).
    if args.target_dir:
        base_target_dir = Path(args.target_dir).resolve()
    elif os.environ.get("ORBIS_RUST_MUT_TARGET_DIR"):
        base_target_dir = Path(os.environ["ORBIS_RUST_MUT_TARGET_DIR"]).resolve()
    else:
        base_target_dir = (repo_root / "rust" / "target" / "mutation_sandbox").resolve()
    base_target_dir.mkdir(parents=True, exist_ok=True)

    worker_count = max(1, min(args.jobs, 4, len(selected)))
    worker_dirs = [base_target_dir / f"w{i}" for i in range(worker_count)]
    worker_sandboxes = [wd / "_sandbox_src" for wd in worker_dirs]

    overall_start = time.monotonic()
    for wd, sb in zip(worker_dirs, worker_sandboxes):
        wd.mkdir(parents=True, exist_ok=True)
        stage_rust_sandbox(repo_root, sb)

    def _worker_env(target_dir: Path) -> dict[str, str]:
        env = os.environ.copy()
        env["CARGO_TARGET_DIR"] = str(target_dir)
        env["CARGO_TERM_COLOR"] = "never"
        return env

    print(
        f"Orbis Rust Sandboxed Mutation Audit: {len(selected)} curated mutants "
        f"(workers={worker_count}, workspace untouched, base={base_target_dir})...",
        flush=True,
    )

    # 2. Mandatory Unmutated Baseline Sanity Gate across every unique test target.
    grouped_filters: dict[tuple[str, ...], list[str]] = {}
    for m in selected:
        if m.cargo_args[0] == "--test":
            bin_spec = m.cargo_args[:2]
            filters = list(m.cargo_args[2:])
        else:
            bin_spec = ("--lib",)
            filters = list(m.cargo_args[1:])
        bucket = grouped_filters.setdefault(bin_spec, [])
        for flt in filters:
            if flt not in bucket:
                bucket.append(flt)

    prebuild_args: list[str] = ["--no-run"]
    for bin_spec in sorted(grouped_filters):
        prebuild_args.extend(bin_spec)
    print(
        f"  [BASELINE] Pre-building and verifying {len(grouped_filters)} "
        "unmutated test binary(ies) in sandbox...",
        flush=True,
    )
    base_start = time.monotonic()

    # Pre-build every worker's isolated Cargo target dir in parallel so workers
    # never contend on `.cargo-lock` during the mutation sweep.
    with concurrent.futures.ThreadPoolExecutor(max_workers=worker_count) as pool:
        prebuild_futs = [
            pool.submit(
                run_cargo_test,
                sb / "rust",
                tuple(prebuild_args),
                _worker_env(wd),
            )
            for wd, sb in zip(worker_dirs, worker_sandboxes)
        ]
        for idx, fut in enumerate(prebuild_futs):
            pre_rc, pre_out = fut.result()
            if pre_rc != 0:
                print(
                    f"FATAL: Unmutated baseline compilation FAILED in worker {idx} "
                    f"(exit={pre_rc})!",
                    file=sys.stderr,
                )
                print(pre_out, file=sys.stderr)
                return 2

    w0_rust = worker_sandboxes[0] / "rust"
    w0_env = _worker_env(worker_dirs[0])
    for bin_spec in sorted(grouped_filters):
        filters = grouped_filters[bin_spec]
        cmd_args = (*bin_spec, "--", *filters) if filters else bin_spec
        rc, out = run_cargo_test(w0_rust, cmd_args, w0_env)
        if rc != 0:
            print(
                f"FATAL: Unmutated baseline FAILED for `cargo test {' '.join(cmd_args)}` "
                f"(exit={rc})!",
                file=sys.stderr,
            )
            print(out, file=sys.stderr)
            return 2
        ok_matches = [int(m.group(1)) for m in _TEST_OK_RE.finditer(out)]
        if sum(ok_matches) == 0:
            print(
                f"FATAL: Unmutated baseline ran 0 tests for "
                f"`cargo test {' '.join(cmd_args)}`!",
                file=sys.stderr,
            )
            print(out, file=sys.stderr)
            return 2
    base_elapsed = time.monotonic() - base_start
    print(
        f"  [BASELINE] PASS ({base_elapsed:.1f}s) — launching mutation sweep...",
        flush=True,
    )

    # 3. Execute every mutant across isolated parallel worker sandboxes.
    lock = threading.Lock()
    abort_event = threading.Event()
    fatal_messages: list[str] = []
    survived: list[RustMutant] = []
    killed_count = 0
    next_index = 0

    def _run_worker(worker_idx: int) -> None:
        nonlocal next_index, killed_count
        sandbox_rust = worker_sandboxes[worker_idx] / "rust"
        env = _worker_env(worker_dirs[worker_idx])
        while not abort_event.is_set():
            with lock:
                if next_index >= len(selected):
                    return
                mutant = selected[next_index]
                next_index += 1

            rel_in_rust = Path(mutant.file_path).relative_to("rust")
            sandbox_file = sandbox_rust / rel_in_rust
            original = sandbox_file.read_text(encoding="utf-8")
            mutated = apply_mutant_strictly(original, mutant)
            m_start = time.monotonic()
            try:
                sandbox_file.write_text(mutated, encoding="utf-8")
                rc, out = run_cargo_test(sandbox_rust, mutant.cargo_args, env)
            finally:
                sandbox_file.write_text(original, encoding="utf-8")
            m_elapsed = time.monotonic() - m_start

            # Compilation errors / toolchain crashes are FATAL — NEVER count as killed!
            if "error[E" in out or "could not compile" in out:
                with lock:
                    fatal_messages.append(
                        f"FATAL: Mutant {mutant.id} caused a Rust compilation failure "
                        f"(fake kill forbidden):\n{out}"
                    )
                abort_event.set()
                return

            failed_counts = [int(m.group(1)) for m in _TEST_FAILED_RE.finditer(out)]
            total_failed = sum(failed_counts)
            if rc != 0 and total_failed < 1:
                with lock:
                    fatal_messages.append(
                        f"FATAL: Toolchain/runtime crash while testing mutant {mutant.id} "
                        f"(exit={rc}, failed_tests={total_failed}):\n{out}"
                    )
                abort_event.set()
                return

            killed = rc != 0 and total_failed >= 1
            tag = "KILLED  " if killed else "SURVIVED"
            with lock:
                if killed:
                    killed_count += 1
                else:
                    survived.append(mutant)
                print(
                    f"  [{tag}] {mutant.id:<9} ({m_elapsed:.1f}s, {total_failed} failed) "
                    f"{mutant.module}::{mutant.symbol}: {mutant.description}",
                    flush=True,
                )

    with concurrent.futures.ThreadPoolExecutor(max_workers=worker_count) as pool:
        futs = [pool.submit(_run_worker, idx) for idx in range(worker_count)]
        for fut in futs:
            fut.result()

    if fatal_messages:
        for msg in fatal_messages:
            print(msg, file=sys.stderr)
        return 2

    total_elapsed = time.monotonic() - overall_start
    rate = (killed_count * 100.0) / len(selected)
    print("", flush=True)
    print(
        f"Rust Mutation Score: {killed_count} / {len(selected)} killed "
        f"({rate:.1f}%) in {total_elapsed:.1f}s.",
        flush=True,
    )
    if survived:
        print(
            f"FAIL: {len(survived)} critical Rust mutant(s) SURVIVED:",
            file=sys.stderr,
        )
        for s in survived:
            print(f"  - {s.id} [{s.module}]: {s.description}", file=sys.stderr)
        return 1
    print(
        "PASS: 100% of curated Rust security & domain mutants killed!",
        flush=True,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
