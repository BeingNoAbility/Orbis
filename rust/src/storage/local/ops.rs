//! Blocking filesystem primitives for local copy/move/delete, symlink-safe
//! self-nesting detection, inode alias detection, and OS writability/space checks.

use std::path::{Path, PathBuf};

use crate::error::{CoreError, CoreResult};
use crate::models::StorageSpaceInfo;

/// Returns `true` when an OS rename failure specifically indicates a cross-device
/// move (`EXDEV` on Unix / `ERROR_NOT_SAME_DEVICE` on Windows).
pub(super) fn is_cross_device_error(err: &std::io::Error) -> bool {
    if err.kind() == std::io::ErrorKind::CrossesDevices {
        return true;
    }
    #[cfg(unix)]
    {
        err.raw_os_error() == Some(libc::EXDEV)
    }
    #[cfg(windows)]
    {
        err.raw_os_error() == Some(17)
    }
    #[cfg(not(any(unix, windows)))]
    {
        let _ = err;
        false
    }
}

/// Returns `true` when `src` and `dst` resolve to the exact same underlying
/// filesystem entry without following symlinks on Unix.
pub(super) fn same_filesystem_entry(src: &Path, dst: &Path) -> bool {
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        match (
            std::fs::symlink_metadata(src),
            std::fs::symlink_metadata(dst),
        ) {
            (Ok(a), Ok(b)) => a.dev() == b.dev() && a.ino() == b.ino(),
            _ => false,
        }
    }
    #[cfg(not(unix))]
    {
        match (std::fs::canonicalize(src), std::fs::canonicalize(dst)) {
            (Ok(a), Ok(b)) => a == b,
            _ => false,
        }
    }
}

/// Returns `true` when `a` and `b` resolve to the same directory (following
/// directory symlinks such as Android `/sdcard` -> `/storage/emulated/0`).
fn same_directory_path(a: &Path, b: &Path) -> bool {
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        match (std::fs::metadata(a), std::fs::metadata(b)) {
            (Ok(ma), Ok(mb)) => ma.dev() == mb.dev() && ma.ino() == mb.ino(),
            _ => false,
        }
    }
    #[cfg(not(unix))]
    {
        match (std::fs::canonicalize(a), std::fs::canonicalize(b)) {
            (Ok(ca), Ok(cb)) => ca == cb,
            _ => false,
        }
    }
}

/// Returns `true` when `src` and `dst` refer to the exact same directory entry
/// (identical path or case-only alias inside the same parent directory), while
/// returning `false` for distinct-name hard links sharing an inode.
pub(super) fn same_directory_entry_alias(src: &Path, dst: &Path) -> bool {
    if !same_filesystem_entry(src, dst) {
        return false;
    }
    if src == dst {
        return true;
    }
    let (Some(src_parent), Some(dst_parent), Some(src_name), Some(dst_name)) =
        (src.parent(), dst.parent(), src.file_name(), dst.file_name())
    else {
        return false;
    };
    same_directory_path(src_parent, dst_parent)
        && src_name.to_string_lossy().to_lowercase() == dst_name.to_string_lossy().to_lowercase()
}

/// Resolves `src`'s canonical path even if `src` is a dangling symlink (by
/// canonicalizing its parent directory + leaf name instead of failing with NotFound).
fn canonicalize_src_allowing_dangling_symlink(src: &Path) -> CoreResult<PathBuf> {
    match std::fs::canonicalize(src) {
        Ok(canon) => Ok(canon),
        Err(orig_err) => {
            let link_meta = std::fs::symlink_metadata(src)
                .map_err(|e| CoreError::Io(format!("stat {}: {e}", src.display())))?;
            if link_meta.file_type().is_symlink() {
                if let (Some(parent), Some(name)) = (src.parent(), src.file_name()) {
                    let parent_dir = if parent.as_os_str().is_empty() {
                        Path::new(".")
                    } else {
                        parent
                    };
                    if let Ok(mut canon_parent) = std::fs::canonicalize(parent_dir) {
                        canon_parent.push(name);
                        return Ok(canon_parent);
                    }
                }
                return Ok(src.to_path_buf());
            }
            Err(CoreError::Io(format!("stat {}: {orig_err}", src.display())))
        }
    }
}

/// Resolves `dst`'s effective canonical path (even if `dst` does not yet exist)
/// and returns `(src_canon, dst_resolved)` while rejecting self-nesting
/// (`dst` strictly inside `src`).
pub(super) fn check_self_nesting(src: &Path, dst: &Path) -> CoreResult<(PathBuf, Option<PathBuf>)> {
    let src_canon = canonicalize_src_allowing_dangling_symlink(src)?;
    let mut ancestor = dst;
    let mut suffix_parts = Vec::new();
    while !ancestor.exists() {
        if let Some(name) = ancestor.file_name() {
            suffix_parts.push(name.to_os_string());
        }
        match ancestor.parent() {
            Some(parent) if !parent.as_os_str().is_empty() => ancestor = parent,
            _ => break,
        }
    }
    let mut resolved = None;
    if ancestor.exists() {
        if let Ok(mut dst_resolved) = std::fs::canonicalize(ancestor) {
            for part in suffix_parts.into_iter().rev() {
                dst_resolved.push(part);
            }
            if dst_resolved.starts_with(&src_canon) && dst_resolved != src_canon {
                return Err(CoreError::InvalidArgument(format!(
                    "cannot copy or move directory '{}' into its descendant '{}'",
                    src.display(),
                    dst.display()
                )));
            }
            resolved = Some(dst_resolved);
        }
    }
    Ok((src_canon, resolved))
}

/// Recursively copies a file or directory tree from `src` to `dst`, guarding
/// against self-nesting (`dst` inside `src`) and symlink cycles.
pub(super) fn copy_recursive_blocking(src: &Path, dst: &Path) -> CoreResult<()> {
    let mut visited = std::collections::HashSet::new();
    let (src_canon, dst_resolved) = check_self_nesting(src, dst)?;
    if let Some(ref resolved) = dst_resolved {
        if resolved == &src_canon {
            return Err(CoreError::InvalidArgument(format!(
                "cannot copy directory '{}' onto itself '{}'",
                src.display(),
                dst.display()
            )));
        }
    }
    copy_recursive_inner(src, dst, &mut visited)
}

/// Removes an existing file, symlink, junction, or directory tree at `target`.
pub(super) fn remove_existing_blocking(target: &Path) -> CoreResult<()> {
    let meta = match std::fs::symlink_metadata(target) {
        Ok(m) => m,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(()),
        Err(e) => return Err(CoreError::Io(format!("stat {}: {e}", target.display()))),
    };
    let map_err = |e: std::io::Error| {
        if e.kind() == std::io::ErrorKind::PermissionDenied {
            CoreError::PermissionDenied(format!("remove {}: {e}", target.display()))
        } else {
            CoreError::Io(format!("remove {}: {e}", target.display()))
        }
    };
    if meta.file_type().is_symlink() {
        #[cfg(windows)]
        {
            let is_dir_link = meta.is_dir()
                || std::fs::metadata(target)
                    .map(|m| m.is_dir())
                    .unwrap_or(false);
            if is_dir_link {
                return std::fs::remove_dir(target).map_err(map_err);
            }
        }
        std::fs::remove_file(target).map_err(map_err)
    } else if meta.is_dir() {
        std::fs::remove_dir_all(target).map_err(map_err)
    } else {
        std::fs::remove_file(target).map_err(map_err)
    }
}

/// Generates a unique temporary sibling path next to `dst` for atomic staging/backup.
pub(super) fn unique_sibling_path(dst: &Path, tag: &str) -> PathBuf {
    let parent = dst.parent().unwrap_or_else(|| Path::new("."));
    let base = dst
        .file_name()
        .map_or_else(|| "item".to_string(), |n| n.to_string_lossy().into_owned());
    let full_uuid = uuid::Uuid::new_v4().simple().to_string();
    let nonce = full_uuid.get(..10).unwrap_or(&full_uuid);
    parent.join(format!(".orbis_{tag}_{nonce}_{base}"))
}

fn copy_recursive_inner(
    src: &Path,
    dst: &Path,
    visited_dirs: &mut std::collections::HashSet<PathBuf>,
) -> CoreResult<()> {
    let link_meta = std::fs::symlink_metadata(src)
        .map_err(|e| CoreError::Io(format!("stat {}: {e}", src.display())))?;
    if link_meta.file_type().is_symlink() && std::fs::canonicalize(src).is_err() {
        return Ok(());
    }
    let meta = std::fs::metadata(src)
        .map_err(|e| CoreError::Io(format!("stat {}: {e}", src.display())))?;
    if meta.is_dir() {
        let canon = std::fs::canonicalize(src).ok();
        if let Some(ref c) = canon {
            if !visited_dirs.insert(c.clone()) {
                return Ok(());
            }
        }
        let res = (|| -> CoreResult<()> {
            std::fs::create_dir_all(dst)
                .map_err(|e| CoreError::Io(format!("mkdir {}: {e}", dst.display())))?;
            let entries = std::fs::read_dir(src)
                .map_err(|e| CoreError::Io(format!("read_dir {}: {e}", src.display())))?;
            for entry in entries {
                let entry = entry.map_err(|e| CoreError::Io(e.to_string()))?;
                let child_src = entry.path();
                let child_dst = dst.join(entry.file_name());
                copy_recursive_inner(&child_src, &child_dst, visited_dirs)?;
            }
            Ok(())
        })();
        if let Some(c) = canon {
            visited_dirs.remove(&c);
        }
        return res;
    }
    if let Some(parent) = dst.parent() {
        if !parent.as_os_str().is_empty() {
            std::fs::create_dir_all(parent)?;
        }
    }
    std::fs::copy(src, dst)
        .map_err(|e| CoreError::Io(format!("copy {} -> {}: {e}", src.display(), dst.display())))?;
    Ok(())
}

/// Checks whether the current process can create, modify, or delete entries inside `path`.
pub(super) fn is_local_dir_writable(path: &Path) -> bool {
    let mut candidate = path;
    let dir = loop {
        match std::fs::metadata(candidate) {
            Ok(meta) => {
                break if meta.is_file() {
                    candidate.parent().unwrap_or(candidate)
                } else {
                    candidate
                };
            }
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => match candidate.parent() {
                Some(parent) => candidate = parent,
                None => return false,
            },
            Err(_) => return false,
        }
    };
    crate::sys::is_dir_writable(dir)
}

/// Queries real host filesystem capacity (total / used / available bytes) for `path`.
pub(super) fn query_local_storage_space(path: &Path) -> Option<StorageSpaceInfo> {
    let mut candidate = path;
    let dir = loop {
        match std::fs::metadata(candidate) {
            Ok(meta) => {
                break if meta.is_file() {
                    candidate.parent().unwrap_or(candidate)
                } else {
                    candidate
                };
            }
            Err(_) => match candidate.parent() {
                Some(parent) if !parent.as_os_str().is_empty() => candidate = parent,
                _ => return None,
            },
        }
    };
    crate::sys::query_storage_space(dir)
}
