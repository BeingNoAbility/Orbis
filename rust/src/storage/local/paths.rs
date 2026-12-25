//! Layer-2 canonical local-path normalization and OS path conversion.
//!
//! Builds on Layer-1 virtual path semantics (`models::paths`) and adds host
//! filesystem rules:
//! - Windows UNC (`\\server\share\...`, `\\?\UNC\...`, `/__unc__/server/share/...`)
//!   with `..` clamped at the share root (`/__unc__/server/share`)
//! - Windows drive paths (`C:\...`, `\\?\C:\...`, `/C:/...`) with drive-letter
//!   case preserved and `..` clamped at the drive root (`/[A-Za-z]:`)
//! - Android alias canonicalization (`/sdcard`, `/storage/self/primary` ->
//!   `/storage/emulated/0`) on segment boundaries after `..` collapse

use std::path::{Path, PathBuf};

use crate::error::{CoreError, CoreResult};
use crate::models::{normalize_virtual_path, validate_virtual_path};

/// Virtual prefix representing Windows UNC network shares (`\\server\share\...`).
const UNC_VIRTUAL_PREFIX: &str = "/__unc__/";

/// Strips a Windows extended UNC prefix (`\\?\UNC\` / `\\?\unc\`) case-insensitively.
fn strip_unc_device_prefix(raw: &str) -> Option<&str> {
    let prefix = r"\\?\UNC\";
    if raw.len() >= prefix.len() && raw.is_char_boundary(prefix.len()) {
        let (head, tail) = raw.split_at(prefix.len());
        if head.eq_ignore_ascii_case(prefix) {
            return Some(tail);
        }
    }
    None
}

/// Returns `true` when `segment` is an ASCII Windows drive root (`C:`, `d:`).
fn is_windows_drive_segment(segment: &str) -> bool {
    let bytes = segment.as_bytes();
    bytes.len() == 2
        && bytes.first().is_some_and(u8::is_ascii_alphabetic)
        && bytes.get(1) == Some(&b':')
}

/// Normalizes a UNC tail (`server/share/...`) while clamping `..` traversal
/// strictly at the share root (`/__unc__/server/share`).
fn normalize_unc_tail(tail: &str) -> String {
    let unified = tail.replace('\\', "/");
    let mut iter = unified.split('/').filter(|s| !s.is_empty());
    let Some(host) = iter.next() else {
        return "/".to_string();
    };
    if host == "." || host == ".." {
        return "/".to_string();
    }
    let Some(share) = iter.next() else {
        return format!("{UNC_VIRTUAL_PREFIX}{host}");
    };
    if share == "." || share == ".." {
        return format!("{UNC_VIRTUAL_PREFIX}{host}");
    }
    let mut rel: Vec<&str> = Vec::new();
    for seg in iter {
        match seg {
            "" | "." => {}
            ".." => {
                rel.pop();
            }
            other => rel.push(other),
        }
    }
    if rel.is_empty() {
        format!("{UNC_VIRTUAL_PREFIX}{host}/{share}")
    } else {
        format!("{UNC_VIRTUAL_PREFIX}{host}/{share}/{}", rel.join("/"))
    }
}

/// Strips outer whitespace that sits strictly outside slash/backslash boundaries
/// while preserving intentional leading/trailing spaces inside filenames.
fn trim_outer_around_separators(raw: &str) -> &str {
    let leading_trimmed = raw.trim_start();
    let after_lead = if leading_trimmed.starts_with(['/', '\\']) {
        leading_trimmed
    } else {
        raw
    };
    let trailing_trimmed = after_lead.trim_end();
    if trailing_trimmed.ends_with(['/', '\\']) {
        trailing_trimmed
    } else {
        after_lead
    }
}

/// Validates and normalizes a local filesystem path into Orbis's Layer-2 canonical
/// virtual path space for the specified platform flag (`is_android`).
pub fn validate_local_virtual_path_for_platform(raw: &str, is_android: bool) -> CoreResult<String> {
    if raw.contains('\0') {
        return Err(CoreError::InvalidArgument(
            "local path must not contain NUL bytes".to_string(),
        ));
    }
    if raw.trim().is_empty() {
        return Ok("/".to_string());
    }

    let cleaned = trim_outer_around_separators(raw);

    // 1. Windows UNC forms (`\\?\UNC\...`, `\\server\share\...`, `/__unc__/server/share/...`).
    if let Some(rest) = strip_unc_device_prefix(cleaned) {
        let tail = rest.trim_start_matches(['\\', '/']);
        return Ok(normalize_unc_tail(tail));
    }
    if let Some(rest) = cleaned.strip_prefix(r"\\?\") {
        return normalize_non_unc_local(rest, is_android);
    }
    if let Some(rest) = cleaned.strip_prefix(r"\\") {
        let tail = rest.trim_start_matches(['\\', '/']);
        return Ok(normalize_unc_tail(tail));
    }
    let unified = cleaned.replace('\\', "/");
    if let Some(rest) = unified.strip_prefix(UNC_VIRTUAL_PREFIX) {
        return Ok(normalize_unc_tail(rest));
    }
    if unified == "/__unc__" {
        return Ok("/".to_string());
    }

    normalize_non_unc_local(cleaned, is_android)
}

fn normalize_non_unc_local(candidate: &str, is_android: bool) -> CoreResult<String> {
    if candidate.trim().is_empty() {
        return Ok("/".to_string());
    }
    let unified = trim_outer_around_separators(candidate).replace('\\', "/");
    let mut parts = unified.split('/').filter(|s| !s.is_empty());
    if let Some(first) = parts.next() {
        if is_windows_drive_segment(first) {
            let mut rel: Vec<&str> = Vec::new();
            for seg in parts {
                match seg {
                    "" | "." => {}
                    ".." => {
                        rel.pop();
                    }
                    other => rel.push(other),
                }
            }
            return if rel.is_empty() {
                Ok(format!("/{first}"))
            } else {
                Ok(format!("/{first}/{}", rel.join("/")))
            };
        }
    }

    let norm = validate_virtual_path(&unified)?;
    if is_android {
        if norm == "/sdcard" {
            return Ok("/storage/emulated/0".to_string());
        }
        if let Some(rest) = norm.strip_prefix("/sdcard/") {
            return Ok(format!("/storage/emulated/0/{rest}"));
        }
        if norm == "/storage/self/primary" {
            return Ok("/storage/emulated/0".to_string());
        }
        if let Some(rest) = norm.strip_prefix("/storage/self/primary/") {
            return Ok(format!("/storage/emulated/0/{rest}"));
        }
    }
    Ok(norm)
}

/// Validates and normalizes a local path for the current host OS.
pub fn validate_local_virtual_path(raw: &str) -> CoreResult<String> {
    validate_local_virtual_path_for_platform(raw, cfg!(target_os = "android"))
}

/// Lossless canonicalizer for already-trusted local paths (falls back to Layer-1 on NUL).
pub fn normalize_local_virtual_path(raw: &str) -> String {
    validate_local_virtual_path(raw).unwrap_or_else(|_| normalize_virtual_path(raw))
}

/// Converts an Orbis virtual path (e.g. `/home/user/a.mkv`, `/C:/Users/a.mkv`,
/// or Windows UNC `/__unc__/server/share/a.mkv`) into a native OS [`PathBuf`].
///
/// Always routes through [`normalize_local_virtual_path`] first so raw UNC
/// traversal (`\\server\share\..\..\escape`) is clamped at the share root.
pub fn local_virtual_to_fs_path(virtual_path: &str) -> PathBuf {
    let norm = normalize_local_virtual_path(virtual_path);
    #[cfg(windows)]
    {
        if let Some(rest) = norm.strip_prefix(UNC_VIRTUAL_PREFIX) {
            if !rest.is_empty() {
                return PathBuf::from(format!("\\\\{}", rest.replace('/', "\\")));
            }
        }
        if norm == "/" {
            return PathBuf::from("\\");
        }
        let stripped = norm.trim_start_matches('/');
        if stripped.len() >= 2
            && stripped
                .as_bytes()
                .first()
                .is_some_and(u8::is_ascii_alphabetic)
            && stripped.as_bytes().get(1) == Some(&b':')
        {
            let mut os = stripped.replace('/', "\\");
            if os.len() == 2 {
                os.push('\\');
            }
            return PathBuf::from(os);
        }
        PathBuf::from(stripped.replace('/', "\\"))
    }
    #[cfg(not(windows))]
    {
        PathBuf::from(norm)
    }
}

/// Converts a native OS [`Path`] back into an Orbis normalized Layer-2 virtual path.
pub fn fs_path_to_local_virtual(path: &Path) -> String {
    let raw_cow = path.to_string_lossy();
    normalize_local_virtual_path(&raw_cow)
}
