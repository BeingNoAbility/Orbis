//! First-class host OS filesystem driver (`LOCAL_SERVER_ID = "__local__"`).
//!
//! Exposes local drives, user folders, and Android `/storage/emulated/0` behind
//! the exact same [`StorageProvider`] contract as OpenList and WebDAV so browsing,
//! previews, sorting, and unified copy/move/relay work seamlessly across local
//! and remote storage.

use std::collections::VecDeque;
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

use async_trait::async_trait;

use super::provider::StorageProvider;
use crate::error::{CoreError, CoreResult};
use crate::models::{
    file_name_of, infer_file_type, join_virtual_path, normalize_virtual_path, parent_virtual_path,
    AccountPermissions, Capabilities, DirPage, FileEntry, LocalRootEntry, ResolvedStream,
    ShareLinkInfo, StorageSpaceInfo,
};

/// Maximum entries scanned during a local recursive search to stay responsive.
const MAX_LOCAL_SEARCH_SCANNED: usize = 3_000;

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

/// Normalizes a local path into Orbis's canonical virtual path space while
/// preserving raw Windows UNC (`\\server\share\...`, `\\?\UNC\...`) via
/// `/__unc__/` and stripping extended-length `\\?\` drive prefixes.
pub(crate) fn normalize_local_virtual_path(raw: &str) -> String {
    let trimmed = raw.trim();
    if let Some(rest) = strip_unc_device_prefix(trimmed) {
        let cleaned = rest.trim_start_matches(['\\', '/']);
        if cleaned.is_empty() {
            return "/".to_string();
        }
        return normalize_virtual_path(&format!(
            "{UNC_VIRTUAL_PREFIX}{}",
            cleaned.replace('\\', "/")
        ));
    }
    if let Some(rest) = trimmed.strip_prefix(r"\\?\") {
        return normalize_virtual_path(&rest.replace('\\', "/"));
    }
    if let Some(rest) = trimmed.strip_prefix(r"\\") {
        let cleaned = rest.trim_start_matches(['\\', '/']);
        if cleaned.is_empty() {
            return "/".to_string();
        }
        return normalize_virtual_path(&format!(
            "{UNC_VIRTUAL_PREFIX}{}",
            cleaned.replace('\\', "/")
        ));
    }
    normalize_virtual_path(raw)
}

/// Rejects invalid single-segment entry basenames (`""`, `"."`, `".."`, path separators, NUL).
pub(crate) fn validate_entry_name(name: &str) -> CoreResult<()> {
    if name.is_empty()
        || name == "."
        || name == ".."
        || name.contains('/')
        || name.contains('\\')
        || name.contains('\0')
    {
        return Err(CoreError::InvalidArgument(format!(
            "invalid file or folder name: '{name}'"
        )));
    }
    Ok(())
}

/// Returns `true` when an OS rename failure specifically indicates a cross-device
/// move (`EXDEV` on Unix / `ERROR_NOT_SAME_DEVICE` on Windows).
fn is_cross_device_error(err: &std::io::Error) -> bool {
    if err.kind() == std::io::ErrorKind::CrossesDevices {
        return true;
    }
    #[cfg(unix)]
    {
        err.raw_os_error() == Some(libc::EXDEV)
    }
    #[cfg(windows)]
    {
        // ERROR_NOT_SAME_DEVICE (17)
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
///
/// On Unix (including Android `/storage/emulated/0` FUSE/sdcardfs/casefold and
/// macOS/iOS APFS), `std::fs::canonicalize` (`realpath`) does NOT normalize
/// case on Linux/Android, whereas comparing kernel `(dev, ino)` via
/// `symlink_metadata` accurately distinguishes a case-only alias of the same
/// file (`true`) from two independent files differing only in case on a
/// case-sensitive filesystem (`false`).
///
/// On Windows, `canonicalize` (`GetFinalPathNameByHandleW`) normalizes the
/// canonical on-disk casing for NTFS/exFAT/FAT32.
fn same_filesystem_entry(src: &Path, dst: &Path) -> bool {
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
fn same_directory_entry_alias(src: &Path, dst: &Path) -> bool {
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

/// Converts an Orbis virtual path (e.g. `/home/user/a.mkv`, `/C:/Users/a.mkv`,
/// or Windows UNC `/__unc__/server/share/a.mkv`) into a native OS [`PathBuf`].
pub fn local_virtual_to_fs_path(virtual_path: &str) -> PathBuf {
    #[cfg(windows)]
    {
        if let Some(rest) = strip_unc_device_prefix(virtual_path) {
            let trimmed = rest.trim_start_matches(['\\', '/']);
            if !trimmed.is_empty() {
                return PathBuf::from(format!("\\\\{}", trimmed.replace('/', "\\")));
            }
        } else if let Some(rest) = virtual_path.strip_prefix(r"\\?\") {
            let norm = normalize_virtual_path(rest);
            let stripped = norm.trim_start_matches('/');
            if stripped.len() >= 2 && stripped.as_bytes()[1] == b':' {
                let mut os = stripped.replace('/', "\\");
                if os.len() == 2 {
                    os.push('\\');
                }
                return PathBuf::from(os);
            }
        } else if let Some(rest) = virtual_path.strip_prefix(r"\\") {
            let trimmed = rest.trim_start_matches(['\\', '/']);
            if !trimmed.is_empty() {
                return PathBuf::from(format!("\\\\{}", trimmed.replace('/', "\\")));
            }
        }
    }
    let norm = normalize_virtual_path(virtual_path);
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
        if stripped.len() >= 2 && stripped.as_bytes()[1] == b':' {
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

/// Converts a native OS [`Path`] back into an Orbis normalized virtual path.
pub fn fs_path_to_local_virtual(path: &Path) -> String {
    let raw_cow = path.to_string_lossy();
    #[cfg(windows)]
    {
        if let Some(rest) = strip_unc_device_prefix(&raw_cow) {
            return normalize_virtual_path(&format!(
                "{UNC_VIRTUAL_PREFIX}{}",
                rest.replace('\\', "/")
            ));
        }
        if let Some(rest) = raw_cow.strip_prefix(r"\\?\") {
            return normalize_virtual_path(&rest.replace('\\', "/"));
        }
        if let Some(rest) = raw_cow.strip_prefix(r"\\") {
            return normalize_virtual_path(&format!(
                "{UNC_VIRTUAL_PREFIX}{}",
                rest.replace('\\', "/")
            ));
        }
    }
    let raw = raw_cow.replace('\\', "/");
    normalize_virtual_path(&raw)
}

/// Discovers quick-access local directories and mounted disks/volumes on the host OS.
pub fn list_local_roots() -> Vec<LocalRootEntry> {
    let mut roots = Vec::<LocalRootEntry>::new();
    let mut seen = std::collections::HashSet::<String>::new();

    let mut push = |name: String, path: PathBuf, kind: &str| {
        if !path.exists() {
            return;
        }
        let vpath = fs_path_to_local_virtual(&path);
        if seen.insert(vpath.clone()) {
            roots.push(LocalRootEntry {
                name,
                path: vpath,
                kind: kind.to_string(),
            });
        }
    };

    #[cfg(target_os = "android")]
    {
        let internal = PathBuf::from("/storage/emulated/0");
        if internal.exists() {
            push("Internal Storage".to_string(), internal.clone(), "drive");
            push(
                "Download".to_string(),
                internal.join("Download"),
                "downloads",
            );
            push("DCIM".to_string(), internal.join("DCIM"), "dcim");
            push(
                "Documents".to_string(),
                internal.join("Documents"),
                "documents",
            );
            push("Movies".to_string(), internal.join("Movies"), "folder");
        }
        if let Ok(rd) = std::fs::read_dir("/storage") {
            for entry in rd.flatten() {
                let name = entry.file_name().to_string_lossy().to_string();
                if name == "emulated" || name == "self" {
                    continue;
                }
                let p = entry.path();
                if p.is_dir() {
                    push(name, p, "volume");
                }
            }
        }
        roots
    }

    #[cfg(windows)]
    {
        if let Ok(profile) = std::env::var("USERPROFILE") {
            let home = PathBuf::from(profile);
            push("Desktop".to_string(), home.join("Desktop"), "desktop");
            push("Downloads".to_string(), home.join("Downloads"), "downloads");
            push("Documents".to_string(), home.join("Documents"), "documents");
            push("Home".to_string(), home, "home");
        }
        for letter in b'A'..=b'Z' {
            let drive = format!("{}:\\", letter as char);
            let p = PathBuf::from(&drive);
            if p.exists() {
                push(format!("{}:", letter as char), p, "drive");
            }
        }
        roots
    }

    #[cfg(target_os = "macos")]
    {
        if let Ok(home_str) = std::env::var("HOME") {
            let home = PathBuf::from(home_str);
            push("Home".to_string(), home.clone(), "home");
            push("Desktop".to_string(), home.join("Desktop"), "desktop");
            push("Downloads".to_string(), home.join("Downloads"), "downloads");
            push("Documents".to_string(), home.join("Documents"), "documents");
        }
        push("/".to_string(), PathBuf::from("/"), "root");
        if let Ok(rd) = std::fs::read_dir("/Volumes") {
            for entry in rd.flatten() {
                let name = entry.file_name().to_string_lossy().to_string();
                let p = entry.path();
                if p.is_dir() {
                    push(name, p, "volume");
                }
            }
        }
        roots
    }

    #[cfg(all(unix, not(target_os = "android"), not(target_os = "macos")))]
    {
        if let Ok(home_str) = std::env::var("HOME") {
            let home = PathBuf::from(&home_str);
            push("Home".to_string(), home.clone(), "home");
            for (label, candidates, kind) in [
                ("Desktop", &["Desktop", "桌面"][..], "desktop"),
                ("Downloads", &["Downloads", "下载"][..], "downloads"),
                ("Documents", &["Documents", "文档"][..], "documents"),
            ] {
                for cand in candidates {
                    let p = home.join(cand);
                    if p.is_dir() {
                        push(label.to_string(), p, kind);
                        break;
                    }
                }
            }
        }
        push("/".to_string(), PathBuf::from("/"), "root");
        let user = std::env::var("USER").unwrap_or_default();
        let mount_bases = [
            if !user.is_empty() {
                Some(PathBuf::from(format!("/media/{user}")))
            } else {
                None
            },
            if !user.is_empty() {
                Some(PathBuf::from(format!("/run/media/{user}")))
            } else {
                None
            },
            Some(PathBuf::from("/mnt")),
        ];
        for base in mount_bases.into_iter().flatten() {
            if let Ok(rd) = std::fs::read_dir(&base) {
                for entry in rd.flatten() {
                    let p = entry.path();
                    if p.is_dir() {
                        let name = entry.file_name().to_string_lossy().to_string();
                        push(name, p, "volume");
                    }
                }
            }
        }
        roots
    }
}

fn metadata_to_entry(name: String, vpath: String, meta: &std::fs::Metadata) -> FileEntry {
    let is_dir = meta.is_dir();
    let size = if is_dir { 0 } else { meta.len() as i64 };
    let modified_at = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0);
    FileEntry {
        file_type: infer_file_type(&name, is_dir),
        name,
        path: vpath,
        is_dir,
        size,
        modified_at,
        thumb_url: None,
        etag: None,
        sign: None,
    }
}

/// Resolves `dst`'s effective canonical path (even if `dst` does not yet exist)
/// and returns `(src_canon, dst_resolved)` while rejecting self-nesting
/// (`dst` strictly inside `src`).
fn check_self_nesting(src: &Path, dst: &Path) -> CoreResult<(PathBuf, Option<PathBuf>)> {
    let src_canon = std::fs::canonicalize(src)
        .map_err(|e| CoreError::Io(format!("stat {}: {e}", src.display())))?;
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
fn copy_recursive_blocking(src: &Path, dst: &Path) -> CoreResult<()> {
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
fn remove_existing_blocking(target: &Path) -> CoreResult<()> {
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
            // On Windows, directory symlinks and NTFS junctions require `remove_dir`
            // (which unlinks the reparse point without deleting its target contents).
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
fn unique_sibling_path(dst: &Path, tag: &str) -> PathBuf {
    let parent = dst.parent().unwrap_or_else(|| Path::new("."));
    let base = dst
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| "item".to_string());
    let nonce = &uuid::Uuid::new_v4().simple().to_string()[..10];
    parent.join(format!(".orbis_{tag}_{nonce}_{base}"))
}

fn copy_recursive_inner(
    src: &Path,
    dst: &Path,
    visited_dirs: &mut std::collections::HashSet<std::path::PathBuf>,
) -> CoreResult<()> {
    let link_meta = std::fs::symlink_metadata(src)
        .map_err(|e| CoreError::Io(format!("stat {}: {e}", src.display())))?;
    if link_meta.file_type().is_symlink() && std::fs::canonicalize(src).is_err() {
        // Skip dangling symlinks instead of aborting the whole copy.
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
        // Backtrack ancestor guard so non-cyclic sibling symlinks pointing at the
        // same shared directory are still copied faithfully.
        if let Some(c) = canon {
            visited_dirs.remove(&c);
        }
        return res;
    } else {
        if let Some(parent) = dst.parent() {
            if !parent.as_os_str().is_empty() {
                std::fs::create_dir_all(parent)?;
            }
        }
        std::fs::copy(src, dst).map_err(|e| {
            CoreError::Io(format!("copy {} -> {}: {e}", src.display(), dst.display()))
        })?;
    }
    Ok(())
}

/// Pure classifier for Win32 `GetLastError()` codes returned when opening an
/// existing directory with `FILE_ADD_FILE | FILE_ADD_SUBDIRECTORY`.
///
/// - `Some(false)`: definitive permission denial or write-protected volume.
/// - `None`: unsupported virtual/FUSE filesystem error code that should fall back
///   to checking the volume's `FILE_READ_ONLY_VOLUME` flag.
#[cfg_attr(not(windows), allow(dead_code))]
pub(crate) fn classify_win32_dir_access_error(code: u32) -> Option<bool> {
    const WIN32_ERROR_INVALID_FUNCTION: u32 = 1;
    const WIN32_ERROR_ACCESS_DENIED: u32 = 5;
    const WIN32_ERROR_WRITE_PROTECT: u32 = 19;
    const WIN32_ERROR_NOT_SUPPORTED: u32 = 50;
    const WIN32_ERROR_INVALID_PARAMETER: u32 = 87;
    const WIN32_ERROR_PRIVILEGE_NOT_HELD: u32 = 1314;
    const WIN32_ERROR_CANT_ACCESS_FILE: u32 = 1920;

    match code {
        WIN32_ERROR_ACCESS_DENIED
        | WIN32_ERROR_WRITE_PROTECT
        | WIN32_ERROR_PRIVILEGE_NOT_HELD
        | WIN32_ERROR_CANT_ACCESS_FILE => Some(false),
        WIN32_ERROR_INVALID_FUNCTION
        | WIN32_ERROR_NOT_SUPPORTED
        | WIN32_ERROR_INVALID_PARAMETER => None,
        _ => Some(false),
    }
}

#[cfg(windows)]
fn is_windows_volume_read_only(wide_dir: &[u16]) -> Option<bool> {
    use windows_sys::Win32::Storage::FileSystem::{GetVolumeInformationW, GetVolumePathNameW};
    const FILE_READ_ONLY_VOLUME: u32 = 0x0008_0000;

    let mut vol_root = vec![0u16; wide_dir.len().max(260) + 16];
    let ok_root = unsafe {
        GetVolumePathNameW(
            wide_dir.as_ptr(),
            vol_root.as_mut_ptr(),
            vol_root.len() as u32,
        )
    };
    if ok_root == 0 {
        return None;
    }
    let mut fs_flags: u32 = 0;
    let ok_info = unsafe {
        GetVolumeInformationW(
            vol_root.as_ptr(),
            std::ptr::null_mut(),
            0,
            std::ptr::null_mut(),
            std::ptr::null_mut(),
            &mut fs_flags,
            std::ptr::null_mut(),
            0,
        )
    };
    if ok_info == 0 {
        return None;
    }
    Some((fs_flags & FILE_READ_ONLY_VOLUME) != 0)
}

#[cfg(windows)]
fn is_windows_dir_writable(dir: &Path) -> bool {
    use std::iter::once;
    use std::os::windows::ffi::OsStrExt;
    use windows_sys::Win32::Foundation::{CloseHandle, GetLastError, INVALID_HANDLE_VALUE};
    use windows_sys::Win32::Storage::FileSystem::{
        CreateFileW, FILE_ADD_FILE, FILE_ADD_SUBDIRECTORY, FILE_FLAG_BACKUP_SEMANTICS,
        FILE_SHARE_DELETE, FILE_SHARE_READ, FILE_SHARE_WRITE, OPEN_EXISTING,
    };

    let wide: Vec<u16> = dir.as_os_str().encode_wide().chain(once(0)).collect();
    if is_windows_volume_read_only(&wide) == Some(true) {
        return false;
    }
    // Ask the NT kernel (`SeAccessCheck`) directly whether the current process
    // token holds `FILE_ADD_FILE | FILE_ADD_SUBDIRECTORY` on `dir`.
    // - Zero disk writes / zero `mtime` mutation / zero AV or OneDrive noise.
    // - Completely ignores Windows Explorer's `FILE_ATTRIBUTE_READONLY` (`desktop.ini`)
    //   flag on Desktop / Documents / Downloads / Pictures / Music / Videos.
    // - Enforces real NTFS DACLs & Deny ACEs on `System Volume Information`,
    //   `C:\Program Files`, `C:\Windows\System32`, etc.
    let handle = unsafe {
        CreateFileW(
            wide.as_ptr(),
            FILE_ADD_FILE | FILE_ADD_SUBDIRECTORY,
            FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
            std::ptr::null(),
            OPEN_EXISTING,
            FILE_FLAG_BACKUP_SEMANTICS,
            std::ptr::null_mut(),
        )
    };
    if handle != INVALID_HANDLE_VALUE {
        unsafe {
            CloseHandle(handle);
        }
        return true;
    }
    let err = unsafe { GetLastError() };
    match classify_win32_dir_access_error(err) {
        Some(result) => result,
        None => is_windows_volume_read_only(&wide)
            .map(|ro| !ro)
            .unwrap_or(true),
    }
}

/// Checks whether the current process can create, modify, or delete entries
/// inside `path` (falling back to the nearest existing ancestor directory ONLY
/// when `path` genuinely does not exist yet — never on `PermissionDenied`).
pub(crate) fn is_local_dir_writable(path: &Path) -> bool {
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
            // PermissionDenied (e.g. `C:\System Volume Information` or Unix `0000` dir)
            // must immediately return false instead of walking up to a writable parent.
            Err(_) => return false,
        }
    };

    #[cfg(unix)]
    {
        use std::ffi::{c_char, c_int, CString};
        use std::os::unix::ffi::OsStrExt;

        extern "C" {
            fn access(path: *const c_char, amode: c_int) -> c_int;
        }
        const X_OK: c_int = 1;
        const W_OK: c_int = 2;
        match CString::new(dir.as_os_str().as_bytes()) {
            Ok(c_path) => unsafe { access(c_path.as_ptr(), W_OK | X_OK) == 0 },
            Err(_) => false,
        }
    }
    #[cfg(windows)]
    {
        is_windows_dir_writable(dir)
    }
    #[cfg(not(any(unix, windows)))]
    {
        let _ = dir;
        true
    }
}

/// Queries real host filesystem capacity (total / used / available bytes) for `path`.
pub(crate) fn query_local_storage_space(path: &Path) -> Option<StorageSpaceInfo> {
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

    #[cfg(unix)]
    {
        use std::ffi::CString;
        use std::os::unix::ffi::OsStrExt;

        let c_path = CString::new(dir.as_os_str().as_bytes()).ok()?;
        let mut stat: libc::statvfs = unsafe { std::mem::zeroed() };
        let rc = unsafe { libc::statvfs(c_path.as_ptr(), &mut stat) };
        if rc != 0 {
            return None;
        }
        let block_size = if stat.f_frsize > 0 {
            stat.f_frsize as u128
        } else {
            stat.f_bsize as u128
        };
        if block_size == 0 {
            return None;
        }
        let total = (stat.f_blocks as u128).saturating_mul(block_size);
        let free = (stat.f_bavail as u128).saturating_mul(block_size);
        let used = total.saturating_sub(free);
        let total_i64 = i64::try_from(total).unwrap_or(i64::MAX);
        if total_i64 <= 0 {
            return None;
        }
        let free_i64 = i64::try_from(free).unwrap_or(i64::MAX).min(total_i64);
        let used_i64 = i64::try_from(used).unwrap_or(i64::MAX).min(total_i64);
        Some(StorageSpaceInfo {
            total_bytes: total_i64,
            used_bytes: used_i64,
            free_bytes: free_i64,
            is_aggregated: false,
            mount_count: 1,
        })
    }

    #[cfg(windows)]
    {
        use std::iter::once;
        use std::os::windows::ffi::OsStrExt;
        use windows_sys::Win32::Storage::FileSystem::GetDiskFreeSpaceExW;

        let wide: Vec<u16> = dir.as_os_str().encode_wide().chain(once(0)).collect();
        let mut free_avail: u64 = 0;
        let mut total_bytes: u64 = 0;
        let mut total_free: u64 = 0;
        let ok = unsafe {
            GetDiskFreeSpaceExW(
                wide.as_ptr(),
                &mut free_avail,
                &mut total_bytes,
                &mut total_free,
            )
        };
        if ok == 0 || total_bytes == 0 {
            return None;
        }
        let total_i64 = i64::try_from(total_bytes).unwrap_or(i64::MAX);
        let free_i64 = i64::try_from(free_avail).unwrap_or(i64::MAX).min(total_i64);
        let used_i64 = total_i64.saturating_sub(free_i64);
        Some(StorageSpaceInfo {
            total_bytes: total_i64,
            used_bytes: used_i64,
            free_bytes: free_i64,
            is_aggregated: false,
            mount_count: 1,
        })
    }

    #[cfg(not(any(unix, windows)))]
    {
        let _ = dir;
        None
    }
}

/// Host OS local storage driver.
#[derive(Debug, Default)]
pub struct LocalStorageProvider {}

impl LocalStorageProvider {
    /// Creates the singleton local storage driver.
    pub fn new() -> Self {
        Self {}
    }
}

#[async_trait]
impl StorageProvider for LocalStorageProvider {
    fn capabilities(&self) -> Capabilities {
        Capabilities {
            supports_pagination: false,
            supports_server_search: true,
            supports_thumbnails: false,
            supports_direct_link: false,
            supports_offline_dl: false,
        }
    }

    async fn permissions(&self) -> CoreResult<AccountPermissions> {
        Ok(AccountPermissions::full_no_offline())
    }

    async fn path_permissions(&self, path: &str) -> CoreResult<AccountPermissions> {
        let normalized = normalize_virtual_path(path);
        #[cfg(windows)]
        if normalized == "/" {
            return Ok(AccountPermissions::read_only());
        }
        let fs_path = local_virtual_to_fs_path(&normalized);
        let writable = tokio::task::spawn_blocking(move || is_local_dir_writable(&fs_path))
            .await
            .unwrap_or(true);
        if writable {
            Ok(AccountPermissions::full_no_offline())
        } else {
            Ok(AccountPermissions::read_only())
        }
    }

    async fn test_connection(&self) -> CoreResult<()> {
        Ok(())
    }

    async fn storage_space(&self, path: &str) -> CoreResult<Option<StorageSpaceInfo>> {
        let normalized = normalize_virtual_path(path);
        #[cfg(windows)]
        if normalized == "/" {
            return Ok(None);
        }
        let fs_path = local_virtual_to_fs_path(&normalized);
        let space = tokio::task::spawn_blocking(move || query_local_storage_space(&fs_path))
            .await
            .unwrap_or(None);
        Ok(space)
    }

    async fn list_dir(
        &self,
        path: &str,
        page: i32,
        per_page: i32,
        _refresh: bool,
        _password: Option<&str>,
    ) -> CoreResult<DirPage> {
        let normalized = normalize_virtual_path(path);

        #[cfg(windows)]
        if normalized == "/" {
            let mut entries = Vec::new();
            for letter in b'A'..=b'Z' {
                let drive = format!("{}:\\", letter as char);
                if Path::new(&drive).exists() {
                    let name = format!("{}:", letter as char);
                    entries.push(FileEntry {
                        name: name.clone(),
                        path: format!("/{name}"),
                        is_dir: true,
                        size: 0,
                        modified_at: 0,
                        file_type: crate::models::FileType::Directory,
                        thumb_url: None,
                        etag: None,
                        sign: None,
                    });
                }
            }
            let total = entries.len() as i64;
            return Ok(DirPage {
                path: normalized,
                entries,
                total,
                page: page.max(1),
                per_page,
                has_more: false,
                from_cache: false,
            });
        }

        let fs_dir = local_virtual_to_fs_path(&normalized);
        let dir_clone = fs_dir.clone();
        let norm_clone = normalized.clone();

        let entries = tokio::task::spawn_blocking(move || -> CoreResult<Vec<FileEntry>> {
            let rd = std::fs::read_dir(&dir_clone).map_err(|e| match e.kind() {
                std::io::ErrorKind::NotFound => CoreError::NotFound(norm_clone.clone()),
                std::io::ErrorKind::PermissionDenied => {
                    CoreError::PermissionDenied(format!("{}: {e}", dir_clone.display()))
                }
                _ => CoreError::Io(format!("read_dir {}: {e}", dir_clone.display())),
            })?;
            let mut out = Vec::new();
            for item in rd.flatten() {
                let name = item.file_name().to_string_lossy().to_string();
                let Ok(meta) = std::fs::metadata(item.path()).or_else(|_| item.metadata()) else {
                    continue;
                };
                let vpath = join_virtual_path(&norm_clone, &name);
                out.push(metadata_to_entry(name, vpath, &meta));
            }
            Ok(out)
        })
        .await
        .map_err(|e| CoreError::Io(format!("local list_dir task failed: {e}")))??;

        let total = entries.len() as i64;
        Ok(DirPage {
            path: normalized,
            entries,
            total,
            page: page.max(1),
            per_page,
            has_more: false,
            from_cache: false,
        })
    }

    async fn stat(&self, path: &str, _password: Option<&str>) -> CoreResult<FileEntry> {
        let normalized = normalize_virtual_path(path);
        let fs_path = local_virtual_to_fs_path(&normalized);
        let meta = tokio::fs::metadata(&fs_path)
            .await
            .map_err(|e| match e.kind() {
                std::io::ErrorKind::NotFound => CoreError::NotFound(normalized.clone()),
                std::io::ErrorKind::PermissionDenied => {
                    CoreError::PermissionDenied(format!("{}: {e}", fs_path.display()))
                }
                _ => CoreError::Io(format!("stat {}: {e}", fs_path.display())),
            })?;
        Ok(metadata_to_entry(
            file_name_of(&normalized),
            normalized,
            &meta,
        ))
    }

    async fn resolve_stream(
        &self,
        path: &str,
        _password: Option<&str>,
    ) -> CoreResult<ResolvedStream> {
        let normalized = normalize_virtual_path(path);
        let fs_path = local_virtual_to_fs_path(&normalized);
        let meta = tokio::fs::metadata(&fs_path)
            .await
            .map_err(|e| match e.kind() {
                std::io::ErrorKind::NotFound => CoreError::NotFound(normalized.clone()),
                _ => CoreError::Io(format!("stat {}: {e}", fs_path.display())),
            })?;
        Ok(ResolvedStream {
            url: format!("local://{}", fs_path.to_string_lossy()),
            headers: Vec::new(),
            content_length: Some(meta.len() as i64),
            accept_ranges: true,
            expires_at: None,
        })
    }

    async fn resolve_share_link(
        &self,
        path: &str,
        _password: Option<&str>,
    ) -> CoreResult<ShareLinkInfo> {
        let fs_path = local_virtual_to_fs_path(path);
        Ok(ShareLinkInfo {
            url: fs_path.to_string_lossy().to_string(),
            is_direct: false,
            requires_auth: false,
            provider_label: "Local".to_string(),
            warning: Some("Local file path on this device.".to_string()),
        })
    }

    async fn mkdir(&self, path: &str) -> CoreResult<()> {
        let fs_path = local_virtual_to_fs_path(path);
        tokio::fs::create_dir_all(&fs_path)
            .await
            .map_err(|e| match e.kind() {
                std::io::ErrorKind::PermissionDenied => {
                    CoreError::PermissionDenied(format!("mkdir {}: {e}", fs_path.display()))
                }
                _ => CoreError::Io(format!("mkdir {}: {e}", fs_path.display())),
            })
    }

    async fn rename(&self, path: &str, new_name: &str) -> CoreResult<()> {
        validate_entry_name(new_name)?;
        let normalized = normalize_virtual_path(path);
        let old_name = file_name_of(&normalized);
        if old_name == new_name {
            return Ok(());
        }
        let src = local_virtual_to_fs_path(&normalized);
        let parent = parent_virtual_path(&normalized);
        let dst = local_virtual_to_fs_path(&join_virtual_path(&parent, new_name));
        let new_name_owned = new_name.to_string();
        let is_case_only_candidate = old_name.to_lowercase() == new_name.to_lowercase();
        tokio::task::spawn_blocking(move || -> CoreResult<()> {
            let map_rename_err = |e: std::io::Error| match e.kind() {
                std::io::ErrorKind::PermissionDenied => {
                    CoreError::PermissionDenied(format!("rename {}: {e}", src.display()))
                }
                _ => CoreError::Io(format!(
                    "rename {} -> {}: {e}",
                    src.display(),
                    dst.display()
                )),
            };
            if std::fs::symlink_metadata(&dst).is_ok() {
                let same_file = is_case_only_candidate && same_filesystem_entry(&src, &dst);
                if !same_file {
                    return Err(CoreError::Conflict(format!(
                        "file [{new_name_owned}] exists"
                    )));
                }
                // Case-only rename on a case-insensitive filesystem (NTFS/APFS/exFAT/Android FUSE):
                // hop through a unique sibling temp name so the new casing sticks.
                let tmp = unique_sibling_path(&dst, "case");
                std::fs::rename(&src, &tmp).map_err(&map_rename_err)?;
                if let Err(e) = std::fs::rename(&tmp, &dst) {
                    let _ = std::fs::rename(&tmp, &src);
                    return Err(map_rename_err(e));
                }
                return Ok(());
            }
            std::fs::rename(&src, &dst).map_err(map_rename_err)
        })
        .await
        .map_err(|e| CoreError::Io(format!("local rename task failed: {e}")))?
    }

    async fn delete(&self, dir_path: &str, names: &[String]) -> CoreResult<()> {
        let dir_norm = normalize_virtual_path(dir_path);
        for name in names {
            validate_entry_name(name)?;
        }
        let targets: Vec<PathBuf> = names
            .iter()
            .map(|n| local_virtual_to_fs_path(&join_virtual_path(&dir_norm, n)))
            .collect();
        tokio::task::spawn_blocking(move || -> CoreResult<()> {
            for target in targets {
                remove_existing_blocking(&target)?;
            }
            Ok(())
        })
        .await
        .map_err(|e| CoreError::Io(format!("local delete task failed: {e}")))?
    }

    async fn copy_items(&self, src_dir: &str, dst_dir: &str, names: &[String]) -> CoreResult<()> {
        for name in names {
            self.copy_item_resolved(src_dir, dst_dir, name, name, false)
                .await?;
        }
        Ok(())
    }

    async fn move_items(&self, src_dir: &str, dst_dir: &str, names: &[String]) -> CoreResult<()> {
        for name in names {
            self.move_item_resolved(src_dir, dst_dir, name, name, false)
                .await?;
        }
        Ok(())
    }

    async fn copy_item_resolved(
        &self,
        src_dir: &str,
        dst_dir: &str,
        src_name: &str,
        dst_name: &str,
        overwrite: bool,
    ) -> CoreResult<()> {
        validate_entry_name(src_name)?;
        validate_entry_name(dst_name)?;
        let src_norm = normalize_local_virtual_path(src_dir);
        let dst_norm = normalize_local_virtual_path(dst_dir);
        let src = local_virtual_to_fs_path(&join_virtual_path(&src_norm, src_name));
        let dst = local_virtual_to_fs_path(&join_virtual_path(&dst_norm, dst_name));
        let dst_label = dst_name.to_string();
        tokio::task::spawn_blocking(move || -> CoreResult<()> {
            let (src_canon, dst_resolved) = check_self_nesting(&src, &dst)?;
            if dst_resolved.as_ref() == Some(&src_canon) || same_directory_entry_alias(&src, &dst) {
                // Never overwrite/copy onto the exact same path or case-only alias.
                return Ok(());
            }
            let dst_exists = std::fs::symlink_metadata(&dst).is_ok();
            if dst_exists {
                if !overwrite {
                    return Err(CoreError::Conflict(format!("file [{dst_label}] exists")));
                }
                // Copy into a sibling staging path first so a copy failure never
                // destroys the pre-existing destination.
                let staging = unique_sibling_path(&dst, "copy");
                if let Err(err) = copy_recursive_blocking(&src, &staging) {
                    let _ = remove_existing_blocking(&staging);
                    return Err(err);
                }
                let backup = unique_sibling_path(&dst, "bak");
                if let Err(err) = std::fs::rename(&dst, &backup) {
                    let _ = remove_existing_blocking(&staging);
                    return Err(CoreError::Io(format!("replace {}: {err}", dst.display())));
                }
                if let Err(err) = std::fs::rename(&staging, &dst) {
                    let _ = std::fs::rename(&backup, &dst);
                    let _ = remove_existing_blocking(&staging);
                    return Err(CoreError::Io(format!("commit {}: {err}", dst.display())));
                }
                let _ = remove_existing_blocking(&backup);
                return Ok(());
            }
            copy_recursive_blocking(&src, &dst)?;
            Ok(())
        })
        .await
        .map_err(|e| CoreError::Io(format!("local copy task failed: {e}")))?
    }

    async fn move_item_resolved(
        &self,
        src_dir: &str,
        dst_dir: &str,
        src_name: &str,
        dst_name: &str,
        overwrite: bool,
    ) -> CoreResult<()> {
        validate_entry_name(src_name)?;
        validate_entry_name(dst_name)?;
        let src_norm = normalize_local_virtual_path(src_dir);
        let dst_norm = normalize_local_virtual_path(dst_dir);
        if src_norm == dst_norm
            && src_name != dst_name
            && src_name.to_lowercase() == dst_name.to_lowercase()
        {
            return self
                .rename(&join_virtual_path(&src_norm, src_name), dst_name)
                .await;
        }
        let src = local_virtual_to_fs_path(&join_virtual_path(&src_norm, src_name));
        let dst = local_virtual_to_fs_path(&join_virtual_path(&dst_norm, dst_name));
        let src_label = src_name.to_string();
        let dst_label = dst_name.to_string();
        tokio::task::spawn_blocking(move || -> CoreResult<()> {
            let (src_canon, dst_resolved) = check_self_nesting(&src, &dst)?;
            if same_directory_entry_alias(&src, &dst) {
                if src_label != dst_label {
                    let map_rename_err = |e: std::io::Error| match e.kind() {
                        std::io::ErrorKind::PermissionDenied => {
                            CoreError::PermissionDenied(format!("rename {}: {e}", src.display()))
                        }
                        _ => CoreError::Io(format!(
                            "rename {} -> {}: {e}",
                            src.display(),
                            dst.display()
                        )),
                    };
                    let tmp = unique_sibling_path(&dst, "case");
                    std::fs::rename(&src, &tmp).map_err(&map_rename_err)?;
                    if let Err(e) = std::fs::rename(&tmp, &dst) {
                        let _ = std::fs::rename(&tmp, &src);
                        return Err(map_rename_err(e));
                    }
                }
                return Ok(());
            }
            if dst_resolved.as_ref() == Some(&src_canon) {
                return Ok(());
            }
            if let Some(parent) = dst.parent() {
                if !parent.as_os_str().is_empty() {
                    std::fs::create_dir_all(parent)?;
                }
            }
            let dst_exists = std::fs::symlink_metadata(&dst).is_ok();
            let mut backup: Option<PathBuf> = None;
            if dst_exists {
                if !overwrite {
                    return Err(CoreError::Conflict(format!("file [{dst_label}] exists")));
                }
                let bak = unique_sibling_path(&dst, "bak");
                std::fs::rename(&dst, &bak).map_err(|e| {
                    if e.kind() == std::io::ErrorKind::PermissionDenied {
                        CoreError::PermissionDenied(format!("replace {}: {e}", dst.display()))
                    } else {
                        CoreError::Io(format!("replace {}: {e}", dst.display()))
                    }
                })?;
                backup = Some(bak);
            }

            let restore_backup = |bak: &Option<PathBuf>| {
                if let Some(b) = bak {
                    let _ = std::fs::rename(b, &dst);
                }
            };

            // Try O(1) atomic rename first; ONLY fall back to copy + delete on
            // genuine cross-device errors (EXDEV / ERROR_NOT_SAME_DEVICE).
            match std::fs::rename(&src, &dst) {
                Ok(()) => {
                    if let Some(b) = backup {
                        let _ = remove_existing_blocking(&b);
                    }
                    Ok(())
                }
                Err(rename_err) if is_cross_device_error(&rename_err) => {
                    let staging = unique_sibling_path(&dst, "move");
                    if let Err(copy_err) = copy_recursive_blocking(&src, &staging) {
                        let _ = remove_existing_blocking(&staging);
                        restore_backup(&backup);
                        return Err(copy_err);
                    }
                    if let Err(commit_err) = std::fs::rename(&staging, &dst) {
                        let _ = remove_existing_blocking(&staging);
                        restore_backup(&backup);
                        return Err(CoreError::Io(format!(
                            "commit moved {}: {commit_err}",
                            dst.display()
                        )));
                    }
                    if let Err(rm_err) = remove_existing_blocking(&src) {
                        // Destination already has the full copy; keep it and surface the cleanup error.
                        if let Some(b) = backup {
                            let _ = remove_existing_blocking(&b);
                        }
                        return Err(rm_err);
                    }
                    if let Some(b) = backup {
                        let _ = remove_existing_blocking(&b);
                    }
                    Ok(())
                }
                Err(rename_err) => {
                    restore_backup(&backup);
                    if rename_err.kind() == std::io::ErrorKind::PermissionDenied {
                        Err(CoreError::PermissionDenied(format!(
                            "move {} -> {}: {rename_err}",
                            src.display(),
                            dst.display()
                        )))
                    } else {
                        Err(CoreError::Io(format!(
                            "move {} -> {}: {rename_err}",
                            src.display(),
                            dst.display()
                        )))
                    }
                }
            }
        })
        .await
        .map_err(|e| CoreError::Io(format!("local move task failed: {e}")))?
    }

    async fn search(
        &self,
        parent: &str,
        keyword: &str,
        page: i32,
        per_page: i32,
    ) -> CoreResult<DirPage> {
        let parent_norm = normalize_virtual_path(parent);
        let start_dir = local_virtual_to_fs_path(&parent_norm);
        let needle = keyword.trim().to_ascii_lowercase();
        let limit = per_page.max(1) as usize;

        let entries = tokio::task::spawn_blocking(move || -> CoreResult<Vec<FileEntry>> {
            let mut results = Vec::new();
            let mut queue = VecDeque::new();
            queue.push_back((start_dir, 0usize));
            let mut scanned = 0usize;
            while let Some((dir, depth)) = queue.pop_front() {
                if scanned >= MAX_LOCAL_SEARCH_SCANNED || results.len() >= limit {
                    break;
                }
                let Ok(rd) = std::fs::read_dir(&dir) else {
                    continue;
                };
                for item in rd.flatten() {
                    scanned += 1;
                    if scanned >= MAX_LOCAL_SEARCH_SCANNED {
                        break;
                    }
                    let name = item.file_name().to_string_lossy().to_string();
                    let matches_name = name.to_ascii_lowercase().contains(&needle);
                    let is_dir = item.file_type().map(|ft| ft.is_dir()).unwrap_or(false);
                    if !matches_name && !(is_dir && depth < 5) {
                        continue;
                    }
                    let p = item.path();
                    if matches_name {
                        if let Ok(meta) = item.metadata() {
                            results.push(metadata_to_entry(
                                name,
                                fs_path_to_local_virtual(&p),
                                &meta,
                            ));
                            if results.len() >= limit {
                                break;
                            }
                        }
                    }
                    if is_dir && depth < 5 {
                        queue.push_back((p, depth + 1));
                    }
                }
            }
            Ok(results)
        })
        .await
        .map_err(|e| CoreError::Io(format!("local search task failed: {e}")))??;

        let total = entries.len() as i64;
        Ok(DirPage {
            path: parent_norm,
            entries,
            total,
            page: page.max(1),
            per_page,
            has_more: false,
            from_cache: false,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::{
        classify_win32_dir_access_error, fs_path_to_local_virtual, normalize_local_virtual_path,
        same_directory_entry_alias, same_filesystem_entry, LocalStorageProvider,
    };
    use crate::error::CoreError;
    use crate::storage::provider::StorageProvider;

    #[test]
    fn normalize_local_virtual_path_preserves_windows_unc_and_extended_paths() {
        assert_eq!(
            normalize_local_virtual_path(r"\\fileserver\media\Downloads"),
            "/__unc__/fileserver/media/Downloads"
        );
        assert_eq!(
            normalize_local_virtual_path(r"\\?\UNC\fileserver\media\Downloads"),
            "/__unc__/fileserver/media/Downloads"
        );
        assert_eq!(
            normalize_local_virtual_path(r"\\?\unc\fileserver\media\Downloads"),
            "/__unc__/fileserver/media/Downloads"
        );
        assert_eq!(
            normalize_local_virtual_path(r"\\?\C:\Users\alice\Downloads"),
            "/C:/Users/alice/Downloads"
        );
        assert_eq!(
            normalize_local_virtual_path("/__unc__/fileserver/media/Downloads"),
            "/__unc__/fileserver/media/Downloads"
        );
        assert_eq!(
            normalize_local_virtual_path("/home/alice/Downloads"),
            "/home/alice/Downloads"
        );
        assert_eq!(normalize_local_virtual_path(r"\\"), "/");
    }

    #[test]
    fn classify_win32_dir_access_error_maps_denials_vs_unsupported_fs() {
        // Definitive denials / write-protected volume
        assert_eq!(classify_win32_dir_access_error(5), Some(false)); // ERROR_ACCESS_DENIED
        assert_eq!(classify_win32_dir_access_error(19), Some(false)); // ERROR_WRITE_PROTECT
        assert_eq!(classify_win32_dir_access_error(1314), Some(false)); // ERROR_PRIVILEGE_NOT_HELD
        assert_eq!(classify_win32_dir_access_error(1920), Some(false)); // ERROR_CANT_ACCESS_FILE
                                                                        // Virtual / FUSE filesystems returning unsupported -> delegate to volume check
        assert_eq!(classify_win32_dir_access_error(1), None); // ERROR_INVALID_FUNCTION
        assert_eq!(classify_win32_dir_access_error(50), None); // ERROR_NOT_SUPPORTED
        assert_eq!(classify_win32_dir_access_error(87), None); // ERROR_INVALID_PARAMETER
    }

    #[test]
    fn same_filesystem_entry_distinguishes_same_inode_from_distinct_files() {
        let dir = std::env::temp_dir().join(format!(
            "orbis_same_entry_test_{}",
            uuid::Uuid::new_v4().simple()
        ));
        std::fs::create_dir_all(&dir).expect("create temp test dir");

        let file_a = dir.join("photo.jpg");
        let file_b = dir.join("other.jpg");
        let missing = dir.join("missing.jpg");
        std::fs::write(&file_a, b"alpha").expect("write file_a");
        std::fs::write(&file_b, b"beta").expect("write file_b");

        assert!(same_filesystem_entry(&file_a, &file_a));
        assert!(!same_filesystem_entry(&file_a, &file_b));
        assert!(!same_filesystem_entry(&file_a, &missing));

        #[cfg(unix)]
        {
            // Hard link shares the same (dev, ino), simulating how a case-insensitive
            // Unix/Android FUSE filesystem resolves `Photo.jpg` and `photo.jpg` to one inode.
            let hard_alias = dir.join("Photo.jpg");
            std::fs::hard_link(&file_a, &hard_alias).expect("create hard link");
            assert!(same_filesystem_entry(&file_a, &hard_alias));

            // Symlink has its own inode (symlink_metadata does not follow it).
            let sym = dir.join("link.jpg");
            std::os::unix::fs::symlink(&file_a, &sym).expect("create symlink");
            assert!(!same_filesystem_entry(&file_a, &sym));
        }

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn local_rename_preserves_distinct_case_siblings_and_supports_same_inode_case_hop() {
        let dir = std::env::temp_dir().join(format!(
            "orbis_case_rename_test_{}",
            uuid::Uuid::new_v4().simple()
        ));
        std::fs::create_dir_all(&dir).expect("create temp test dir");
        let provider = LocalStorageProvider::new();

        let lower = dir.join("alpha.txt");
        let upper = dir.join("Alpha.txt");
        std::fs::write(&lower, b"lower-data").expect("write alpha.txt");

        // Probe whether host temp FS is case-sensitive by checking if Alpha.txt already resolves.
        let fs_is_case_insensitive = std::fs::symlink_metadata(&upper).is_ok();
        if fs_is_case_insensitive {
            // Case-insensitive host FS: case-only rename must succeed via temp-hop.
            let lower_vpath = fs_path_to_local_virtual(&lower);
            provider
                .rename(&lower_vpath, "Alpha.txt")
                .await
                .expect("case-only rename should succeed on case-insensitive FS");
            assert_eq!(
                std::fs::read(&upper).expect("read Alpha.txt"),
                b"lower-data"
            );
        } else {
            // Case-sensitive host FS (e.g. Linux ext4):
            // 1) Two distinct files differing only in case MUST return Conflict without overwriting.
            std::fs::write(&upper, b"upper-data").expect("write Alpha.txt");
            let lower_vpath = fs_path_to_local_virtual(&lower);
            let err = provider
                .rename(&lower_vpath, "Alpha.txt")
                .await
                .expect_err("distinct case-only sibling must return Conflict");
            assert!(matches!(err, CoreError::Conflict(_)));
            assert_eq!(std::fs::read(&lower).expect("lower intact"), b"lower-data");
            assert_eq!(std::fs::read(&upper).expect("upper intact"), b"upper-data");

            // 2) Same-inode case-only alias (hard link modeling Android FUSE / casefold)
            //    MUST succeed via temp-hop and preserve file contents.
            let same_lower = dir.join("beta.txt");
            let same_upper = dir.join("Beta.txt");
            std::fs::write(&same_lower, b"beta-data").expect("write beta.txt");
            #[cfg(unix)]
            {
                std::fs::hard_link(&same_lower, &same_upper).expect("hard link case alias");
                let same_lower_vpath = fs_path_to_local_virtual(&same_lower);
                provider
                    .rename(&same_lower_vpath, "Beta.txt")
                    .await
                    .expect("same-inode case-only rename should succeed");
                assert!(same_upper.exists());
                assert_eq!(
                    std::fs::read(&same_upper).expect("beta intact"),
                    b"beta-data"
                );
            }
        }

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn move_and_copy_resolved_reject_distinct_hard_links_and_hop_symlinked_case_alias() {
        let dir = std::env::temp_dir().join(format!(
            "orbis_hardlink_move_test_{}",
            uuid::Uuid::new_v4().simple()
        ));
        std::fs::create_dir_all(&dir).expect("create temp test dir");
        let provider = LocalStorageProvider::new();

        #[cfg(unix)]
        {
            let dir_vpath = fs_path_to_local_virtual(&dir);
            let a = dir.join("orig.txt");
            let b = dir.join("other.txt");
            std::fs::write(&a, b"shared-inode").expect("write orig.txt");
            std::fs::hard_link(&a, &b).expect("create distinct-name hard link");

            // Distinct-name hard link is NOT the same directory entry alias;
            // overwrite=false MUST return Conflict instead of silently succeeding.
            assert!(!same_directory_entry_alias(&a, &b));
            let move_err = provider
                .move_item_resolved(&dir_vpath, &dir_vpath, "orig.txt", "other.txt", false)
                .await
                .expect_err("distinct-name hard link move with overwrite=false must Conflict");
            assert!(matches!(move_err, CoreError::Conflict(_)));

            let copy_err = provider
                .copy_item_resolved(&dir_vpath, &dir_vpath, "orig.txt", "other.txt", false)
                .await
                .expect_err("distinct-name hard link copy with overwrite=false must Conflict");
            assert!(matches!(copy_err, CoreError::Conflict(_)));

            // Case-only move across symlinked parent directory alias (modeling
            // `/sdcard` vs `/storage/emulated/0` or case-different parent spelling)
            // MUST still perform the case temp-hop instead of returning a silent no-op.
            let dir_link = std::env::temp_dir().join(format!(
                "orbis_hardlink_move_link_{}",
                uuid::Uuid::new_v4().simple()
            ));
            std::os::unix::fs::symlink(&dir, &dir_link).expect("create dir symlink");
            let link_vpath = fs_path_to_local_virtual(&dir_link);

            let lower = dir.join("gamma.txt");
            let upper = dir.join("Gamma.txt");
            std::fs::write(&lower, b"gamma-data").expect("write gamma.txt");
            if std::fs::symlink_metadata(&upper).is_err() {
                std::fs::hard_link(&lower, &upper).expect("hard link case alias");
            }
            assert!(same_directory_entry_alias(
                &lower,
                &dir_link.join("Gamma.txt")
            ));
            provider
                .move_item_resolved(&dir_vpath, &link_vpath, "gamma.txt", "Gamma.txt", false)
                .await
                .expect("case-only move via symlinked parent alias should temp-hop");
            assert!(upper.exists());
            assert_eq!(
                std::fs::read(&upper).expect("read Gamma.txt"),
                b"gamma-data"
            );

            let _ = std::fs::remove_file(&dir_link);
        }

        let _ = std::fs::remove_dir_all(&dir);
    }
}
