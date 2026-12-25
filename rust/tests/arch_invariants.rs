//! Rust architectural invariants gate (zero allowlists, zero ratchets).
//!
//! Enforces across every hand-written `.rs` file in `rust/src/`:
//! 1. Non-test LOC `<= 800` per file (excluding generated `frb_generated.rs`).
//! 2. Zero `#[allow(` outside `rust/src/lib.rs` (sole `mod frb_generated;` item)
//!    and `rust/src/sys/` (sole `#[allow(unsafe_code)]` leaf).
//! 3. Zero `unsafe` keyword outside `rust/src/sys/` and `frb_generated.rs`.
//! 4. Zero `std::fs::` calls directly inside `async fn` outside `spawn_blocking`.
//! 5. Zero `::*` wildcard imports in production code (excluding `#[cfg(test)]`).
//! 6. Zero archaeology comments (`Phase \d`, `Sprint [A-Z]`, `Root Cause #`,
//!    `v\d+\.\d+\.\d+ fix`, `P[012]-\d`).

use std::path::{Path, PathBuf};

const MAX_NON_TEST_LOC: usize = 800;

fn collect_rs_files(dir: &Path, out: &mut Vec<PathBuf>) {
    let entries =
        std::fs::read_dir(dir).unwrap_or_else(|e| panic!("failed reading {}: {e}", dir.display()));
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            collect_rs_files(&path, out);
        } else if path.extension().and_then(|e| e.to_str()) == Some("rs") {
            out.push(path);
        }
    }
}

fn src_files() -> Vec<(String, PathBuf)> {
    let src_root = Path::new(env!("CARGO_MANIFEST_DIR")).join("src");
    let mut files = Vec::new();
    collect_rs_files(&src_root, &mut files);
    files.sort();
    files
        .into_iter()
        .map(|p| {
            let rel = p
                .strip_prefix(&src_root)
                .unwrap()
                .to_string_lossy()
                .replace('\\', "/");
            (rel, p)
        })
        .collect()
}

/// Returns the non-test prefix of `source` (everything before a top-level `#[cfg(test)]`).
fn non_test_portion(source: &str) -> &str {
    for (idx, line) in source.lines().enumerate() {
        if line.trim() == "#[cfg(test)]" {
            let byte_offset: usize = source.split_inclusive('\n').take(idx).map(str::len).sum();
            return source.get(..byte_offset).unwrap_or(source);
        }
    }
    source
}

fn contains_word_unsafe(line: &str) -> bool {
    let code = line.split("//").next().unwrap_or("");
    let bytes = code.as_bytes();
    let needle = b"unsafe";
    let mut i = 0usize;
    while i + needle.len() <= bytes.len() {
        if &bytes[i..i + needle.len()] == needle {
            let before_ok =
                i == 0 || !(bytes[i - 1].is_ascii_alphanumeric() || bytes[i - 1] == b'_');
            let after_idx = i + needle.len();
            let after_ok = after_idx == bytes.len()
                || !(bytes[after_idx].is_ascii_alphanumeric() || bytes[after_idx] == b'_');
            if before_ok && after_ok {
                return true;
            }
        }
        i += 1;
    }
    false
}

/// Exact matcher for tightened archaeology comment patterns:
/// `Phase \d | Sprint [A-Z] | Root Cause # | v\d+\.\d+\.\d+ fix | P[012]-\d`
fn matches_archaeology_pattern(text: &str) -> Option<&'static str> {
    let bytes = text.as_bytes();

    // `Phase \d`
    for (pos, _) in text.match_indices("Phase ") {
        if bytes.get(pos + 6).is_some_and(u8::is_ascii_digit) {
            return Some("Phase <digit>");
        }
    }
    // `Sprint [A-Z]`
    for (pos, _) in text.match_indices("Sprint ") {
        if bytes.get(pos + 7).is_some_and(u8::is_ascii_uppercase) {
            return Some("Sprint <A-Z>");
        }
    }
    // `Root Cause #`
    if text.contains("Root Cause #") {
        return Some("Root Cause #");
    }
    // `P[012]-\d`
    for prefix in ["P0-", "P1-", "P2-"] {
        for (pos, _) in text.match_indices(prefix) {
            let prev_ok = pos == 0
                || !bytes
                    .get(pos - 1)
                    .is_some_and(|b| b.is_ascii_alphanumeric() || *b == b'_');
            if prev_ok && bytes.get(pos + 3).is_some_and(u8::is_ascii_digit) {
                return Some("P[012]-<digit>");
            }
        }
    }
    // `v\d+\.\d+\.\d+ fix`
    for (pos, _) in text.match_indices('v') {
        let prev_ok = pos == 0
            || !bytes
                .get(pos - 1)
                .is_some_and(|b| b.is_ascii_alphanumeric() || *b == b'_');
        if !prev_ok {
            continue;
        }
        let mut cur = pos + 1;
        let mut dots = 0usize;
        let mut digits_in_seg = 0usize;
        while let Some(&b) = bytes.get(cur) {
            if b.is_ascii_digit() {
                digits_in_seg += 1;
                cur += 1;
            } else if b == b'.' && digits_in_seg > 0 && dots < 2 {
                dots += 1;
                digits_in_seg = 0;
                cur += 1;
            } else {
                break;
            }
        }
        if dots == 2 && digits_in_seg > 0 && text.get(cur..).is_some_and(|r| r.starts_with(" fix"))
        {
            return Some("vX.Y.Z fix");
        }
    }

    None
}

#[test]
fn non_test_loc_is_within_800_lines_for_every_src_file() {
    let mut violations = Vec::new();
    for (rel, path) in src_files() {
        if rel == "frb_generated.rs" {
            continue;
        }
        let content = std::fs::read_to_string(&path).unwrap();
        let prod = non_test_portion(&content);
        let loc = prod.lines().count();
        if loc > MAX_NON_TEST_LOC {
            violations.push(format!(
                "{rel}: {loc} non-test LOC (limit {MAX_NON_TEST_LOC})"
            ));
        }
    }
    assert!(
        violations.is_empty(),
        "Files exceeding {MAX_NON_TEST_LOC} non-test LOC:\n{}",
        violations.join("\n")
    );
}

#[test]
fn zero_unauthorized_allows_and_zero_unsafe_outside_sys() {
    let mut violations = Vec::new();
    for (rel, path) in src_files() {
        if rel == "frb_generated.rs" {
            continue;
        }
        let content = std::fs::read_to_string(&path).unwrap();
        let prod = non_test_portion(&content);
        let is_sys = rel.starts_with("sys/");

        for (idx, line) in prod.lines().enumerate() {
            let trimmed = line.trim();
            let line_no = idx + 1;
            if trimmed.starts_with("//") {
                continue;
            }
            if trimmed.contains("#[allow(") || trimmed.contains("#![allow(") {
                if rel == "lib.rs" {
                    // Only allowed on `mod frb_generated;` inside lib.rs.
                    continue;
                }
                if is_sys && trimmed == "#[allow(unsafe_code)]" {
                    continue;
                }
                violations.push(format!("{rel}:{line_no}: unauthorized allow: {trimmed}"));
            }
            if !is_sys && contains_word_unsafe(trimmed) {
                violations.push(format!(
                    "{rel}:{line_no}: unsafe outside rust/src/sys/: {trimmed}"
                ));
            }
        }
    }
    assert!(
        violations.is_empty(),
        "Unauthorized allow/unsafe violations:\n{}",
        violations.join("\n")
    );
}

#[test]
fn zero_wildcard_imports_in_production_src() {
    let mut violations = Vec::new();
    for (rel, path) in src_files() {
        if rel == "frb_generated.rs" {
            continue;
        }
        let content = std::fs::read_to_string(&path).unwrap();
        let prod = non_test_portion(&content);
        for (idx, line) in prod.lines().enumerate() {
            let code = line.split("//").next().unwrap_or("").trim();
            if code.starts_with("use ") && code.contains("::*") {
                violations.push(format!("{rel}:{}: wildcard import: {code}", idx + 1));
            }
        }
    }
    assert!(
        violations.is_empty(),
        "Wildcard imports found in production rust/src/:\n{}",
        violations.join("\n")
    );
}

#[test]
fn zero_blocking_std_fs_directly_inside_async_fn() {
    let mut violations = Vec::new();
    for (rel, path) in src_files() {
        if rel == "frb_generated.rs" {
            continue;
        }
        let content = std::fs::read_to_string(&path).unwrap();
        let prod = non_test_portion(&content);
        let mut in_async_fn = false;
        let mut async_brace_depth: i32 = 0;
        let mut in_spawn_blocking = false;
        let mut blocking_depth: i32 = 0;

        for (idx, line) in prod.lines().enumerate() {
            let code = line.split("//").next().unwrap_or("");
            if !in_async_fn && code.contains("async fn ") {
                in_async_fn = true;
                async_brace_depth = 0;
            }
            if in_async_fn {
                if code.contains("spawn_blocking(") {
                    in_spawn_blocking = true;
                    blocking_depth = async_brace_depth;
                }
                let opens = i32::try_from(code.bytes().filter(|&b| b == b'{').count()).unwrap();
                let closes = i32::try_from(code.bytes().filter(|&b| b == b'}').count()).unwrap();
                if code.contains("std::fs::") && !in_spawn_blocking {
                    violations.push(format!(
                        "{rel}:{}: blocking std::fs:: directly inside async fn: {}",
                        idx + 1,
                        code.trim()
                    ));
                }
                async_brace_depth += opens - closes;
                if in_spawn_blocking && async_brace_depth <= blocking_depth && closes > 0 {
                    in_spawn_blocking = false;
                }
                if async_brace_depth <= 0 && closes > 0 {
                    in_async_fn = false;
                    in_spawn_blocking = false;
                }
            }
        }
    }
    assert!(
        violations.is_empty(),
        "Blocking std::fs:: found inside async fn:\n{}",
        violations.join("\n")
    );
}

#[test]
fn zero_archaeology_comments_in_src() {
    // Self-check regex precision: must catch archaeology, never false-positive on protocol/crypto labels.
    assert!(matches_archaeology_pattern("// Phase 1 workaround").is_some());
    assert!(matches_archaeology_pattern("// Sprint F3 cleanup").is_some());
    assert!(matches_archaeology_pattern("// Root Cause #4").is_some());
    assert!(matches_archaeology_pattern("// v3.1.4 fix for bug").is_some());
    assert!(matches_archaeology_pattern("// P0-1 hack").is_some());
    assert!(matches_archaeology_pattern("// OpenList v3/v4 API").is_none());
    assert!(matches_archaeology_pattern("// enc:v2: AEAD envelope").is_none());
    assert!(matches_archaeology_pattern("// HTTP/1.1 keep-alive").is_none());

    let mut violations = Vec::new();
    for (rel, path) in src_files() {
        if rel == "frb_generated.rs" {
            continue;
        }
        let content = std::fs::read_to_string(&path).unwrap();
        for (idx, line) in content.lines().enumerate() {
            if let Some(comment_pos) = line.find("//") {
                let comment = &line[comment_pos..];
                if let Some(kind) = matches_archaeology_pattern(comment) {
                    violations.push(format!(
                        "{rel}:{}: archaeology comment ({kind}): {}",
                        idx + 1,
                        comment.trim()
                    ));
                }
            }
        }
    }
    assert!(
        violations.is_empty(),
        "Archaeology comments found in rust/src/:\n{}",
        violations.join("\n")
    );
}
