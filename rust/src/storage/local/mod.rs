//! First-class host OS filesystem driver (`LOCAL_SERVER_ID = "__local__"`).
//!
//! Exposes local drives, user folders, and Android `/storage/emulated/0` behind
//! the exact same [`StorageProvider`] contract as OpenList and WebDAV so browsing,
//! previews, sorting, and unified copy/move/relay work seamlessly across local
//! and remote storage.

mod ops;
pub mod paths;
mod roots;

use std::collections::VecDeque;
use std::path::PathBuf;

use async_trait::async_trait;

use super::provider::StorageProvider;
use crate::error::{CoreError, CoreResult};
use crate::models::{
    file_name_of, join_virtual_path, parent_virtual_path, validate_entry_name, AccountPermissions,
    Capabilities, DirPage, FileEntry, ResolvedStream, ShareLinkInfo, StorageSpaceInfo,
};

pub use paths::{
    fs_path_to_local_virtual, local_virtual_to_fs_path, normalize_local_virtual_path,
    validate_local_virtual_path, validate_local_virtual_path_for_platform,
};
pub use roots::list_local_roots;

use ops::{
    check_self_nesting, copy_recursive_blocking, is_cross_device_error, is_local_dir_writable,
    query_local_storage_space, remove_existing_blocking, same_directory_entry_alias,
    same_filesystem_entry, unique_sibling_path,
};
use roots::metadata_to_entry;

/// Maximum entries scanned during a local recursive search to stay responsive.
const MAX_LOCAL_SEARCH_SCANNED: usize = 3_000;

/// Semantic classification of host OS filesystem I/O failures.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LocalIoErrorKind {
    NotFound,
    PermissionDenied,
    FileLocked,
    IsDirectory,
    Io,
}

impl LocalIoErrorKind {
    /// HTTP status code matching this local I/O failure when exposed via the loopback proxy.
    pub fn http_status(self) -> u16 {
        match self {
            Self::NotFound => 404,
            Self::PermissionDenied => 403,
            Self::FileLocked => 423,
            Self::IsDirectory => 400,
            Self::Io => 500,
        }
    }

    /// Machine-readable `X-Orbis-Error-Code` value for this local I/O failure.
    pub fn error_code(self) -> &'static str {
        match self {
            Self::NotFound => "not_found",
            Self::PermissionDenied => "permission_denied",
            Self::FileLocked => "file_locked",
            Self::IsDirectory => "is_directory",
            Self::Io => "io_error",
        }
    }
}

/// Classifies a host filesystem [`std::io::Error`] into a semantic [`LocalIoErrorKind`].
pub fn classify_local_io_error(err: &std::io::Error) -> LocalIoErrorKind {
    classify_local_io_error_for_platform(err.kind(), err.raw_os_error(), cfg!(windows))
}

/// Platform-parameterized classifier so Unix test suites can deterministically
/// verify Windows Win32 error codes (`5`, `32`, `33`) alongside POSIX error kinds.
pub fn classify_local_io_error_for_platform(
    kind: std::io::ErrorKind,
    raw_os_error: Option<i32>,
    is_windows: bool,
) -> LocalIoErrorKind {
    if is_windows {
        if let Some(code) = raw_os_error {
            // Win32 ERROR_SHARING_VIOLATION (32) / ERROR_LOCK_VIOLATION (33)
            // Rust std does not map these to ErrorKind::PermissionDenied.
            if matches!(code, 32 | 33) {
                return LocalIoErrorKind::FileLocked;
            }
            // Win32 ERROR_ACCESS_DENIED (5)
            if code == 5 {
                return LocalIoErrorKind::PermissionDenied;
            }
        }
    }
    match kind {
        std::io::ErrorKind::NotFound => LocalIoErrorKind::NotFound,
        std::io::ErrorKind::PermissionDenied => LocalIoErrorKind::PermissionDenied,
        std::io::ErrorKind::IsADirectory => LocalIoErrorKind::IsDirectory,
        _ => LocalIoErrorKind::Io,
    }
}

/// Maps a host OS filesystem [`std::io::Error`] into a structured [`CoreError`].
///
/// - `NotFound` -> [`CoreError::NotFound`]
/// - `PermissionDenied` (POSIX `EACCES`/`EPERM`, Win32 `ERROR_ACCESS_DENIED=5`) ->
///   [`CoreError::PermissionDenied`]
/// - Win32 `ERROR_SHARING_VIOLATION` (32) / `ERROR_LOCK_VIOLATION` (33) ->
///   `CoreError::Upstream { status: 423, message: "file_locked".to_string() }`
/// - `IsADirectory` -> [`CoreError::InvalidArgument`]
/// - Other I/O errors -> [`CoreError::Io`]
pub fn map_local_io_error(err: &std::io::Error, context: impl Into<String>) -> CoreError {
    map_local_io_error_kind(classify_local_io_error(err), err, context)
}

/// Converts an already-classified [`LocalIoErrorKind`] and underlying error into [`CoreError`].
pub fn map_local_io_error_kind(
    kind: LocalIoErrorKind,
    err: &std::io::Error,
    context: impl Into<String>,
) -> CoreError {
    let ctx = context.into();
    match kind {
        LocalIoErrorKind::NotFound => CoreError::NotFound(ctx),
        LocalIoErrorKind::PermissionDenied => CoreError::PermissionDenied(format!("{ctx}: {err}")),
        LocalIoErrorKind::FileLocked => CoreError::Upstream {
            status: 423,
            message: "file_locked".to_string(),
        },
        LocalIoErrorKind::IsDirectory => {
            CoreError::InvalidArgument(format!("{ctx}: path is a directory"))
        }
        LocalIoErrorKind::Io => CoreError::Io(format!("{ctx}: {err}")),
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
        let normalized = validate_local_virtual_path(path)?;
        #[cfg(windows)]
        if normalized == "/" {
            return Ok(AccountPermissions::read_only());
        }
        let fs_path = local_virtual_to_fs_path(&normalized);
        let writable = tokio::task::spawn_blocking(move || is_local_dir_writable(&fs_path))
            .await
            .unwrap_or(false);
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
        let normalized = validate_local_virtual_path(path)?;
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
        let normalized = validate_local_virtual_path(path)?;

        #[cfg(windows)]
        if normalized == "/" {
            let entries = tokio::task::spawn_blocking(|| {
                let mut out = Vec::new();
                for letter in b'A'..=b'Z' {
                    let ch = char::from(letter);
                    let drive = format!("{ch}:\\");
                    if std::path::Path::new(&drive).exists() {
                        let name = format!("{ch}:");
                        out.push(FileEntry {
                            path: format!("/{name}"),
                            name,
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
                out
            })
            .await
            .map_err(|e| CoreError::Io(format!("windows drive probe failed: {e}")))?;
            let total = i64::try_from(entries.len()).unwrap_or(i64::MAX);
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
            let rd =
                std::fs::read_dir(&dir_clone).map_err(|e| map_local_io_error(&e, &norm_clone))?;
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

        let total = i64::try_from(entries.len()).unwrap_or(i64::MAX);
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
        let normalized = validate_local_virtual_path(path)?;
        let fs_path = local_virtual_to_fs_path(&normalized);
        let meta = tokio::fs::metadata(&fs_path)
            .await
            .map_err(|e| map_local_io_error(&e, &normalized))?;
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
        let normalized = validate_local_virtual_path(path)?;
        let fs_path = local_virtual_to_fs_path(&normalized);
        let file = match tokio::fs::File::open(&fs_path).await {
            Ok(f) => f,
            Err(e) => {
                let kind = classify_local_io_error(&e);
                if kind == LocalIoErrorKind::PermissionDenied
                    && tokio::fs::metadata(&fs_path)
                        .await
                        .is_ok_and(|m| m.is_dir())
                {
                    return Err(CoreError::InvalidArgument(format!(
                        "{normalized}: path is a directory"
                    )));
                }
                return Err(map_local_io_error_kind(kind, &e, normalized));
            }
        };
        let meta = file
            .metadata()
            .await
            .map_err(|e| map_local_io_error(&e, &normalized))?;
        drop(file);
        if meta.is_dir() {
            return Err(CoreError::InvalidArgument(format!(
                "{normalized}: path is a directory"
            )));
        }
        Ok(ResolvedStream {
            url: format!("local://{}", fs_path.to_string_lossy()),
            headers: Vec::new(),
            content_length: Some(i64::try_from(meta.len()).unwrap_or(i64::MAX)),
            accept_ranges: true,
            expires_at: None,
        })
    }

    async fn resolve_share_link(
        &self,
        path: &str,
        _password: Option<&str>,
    ) -> CoreResult<ShareLinkInfo> {
        let normalized = validate_local_virtual_path(path)?;
        let fs_path = local_virtual_to_fs_path(&normalized);
        Ok(ShareLinkInfo {
            url: fs_path.to_string_lossy().to_string(),
            is_direct: false,
            requires_auth: false,
            provider_label: "Local".to_string(),
            warning: Some("Local file path on this device.".to_string()),
        })
    }

    async fn mkdir(&self, path: &str) -> CoreResult<()> {
        let normalized = validate_local_virtual_path(path)?;
        let fs_path = local_virtual_to_fs_path(&normalized);
        tokio::fs::create_dir_all(&fs_path)
            .await
            .map_err(|e| map_local_io_error(&e, format!("mkdir {}", fs_path.display())))
    }

    async fn rename(&self, path: &str, new_name: &str) -> CoreResult<()> {
        validate_entry_name(new_name)?;
        let normalized = validate_local_virtual_path(path)?;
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
            let map_rename_err = |e: std::io::Error| {
                map_local_io_error(&e, format!("rename {} -> {}", src.display(), dst.display()))
            };
            if std::fs::symlink_metadata(&dst).is_ok() {
                let same_file = is_case_only_candidate && same_filesystem_entry(&src, &dst);
                if !same_file {
                    return Err(CoreError::Conflict(format!(
                        "file [{new_name_owned}] exists"
                    )));
                }
                let tmp = unique_sibling_path(&dst, "case");
                std::fs::rename(&src, &tmp).map_err(map_rename_err)?;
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
        let dir_norm = validate_local_virtual_path(dir_path)?;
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
        let src_norm = validate_local_virtual_path(src_dir)?;
        let dst_norm = validate_local_virtual_path(dst_dir)?;
        let src = local_virtual_to_fs_path(&join_virtual_path(&src_norm, src_name));
        let dst = local_virtual_to_fs_path(&join_virtual_path(&dst_norm, dst_name));
        let dst_label = dst_name.to_string();
        tokio::task::spawn_blocking(move || -> CoreResult<()> {
            let (src_canon, dst_resolved) = check_self_nesting(&src, &dst)?;
            if dst_resolved.as_ref() == Some(&src_canon) || same_directory_entry_alias(&src, &dst) {
                return Ok(());
            }
            let dst_exists = std::fs::symlink_metadata(&dst).is_ok();
            if dst_exists {
                if !overwrite {
                    return Err(CoreError::Conflict(format!("file [{dst_label}] exists")));
                }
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
        let src_norm = validate_local_virtual_path(src_dir)?;
        let dst_norm = validate_local_virtual_path(dst_dir)?;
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
                    let map_rename_err = |e: std::io::Error| {
                        map_local_io_error(
                            &e,
                            format!("rename {} -> {}", src.display(), dst.display()),
                        )
                    };
                    let tmp = unique_sibling_path(&dst, "case");
                    std::fs::rename(&src, &tmp).map_err(map_rename_err)?;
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
                std::fs::rename(&dst, &bak)
                    .map_err(|e| map_local_io_error(&e, format!("replace {}", dst.display())))?;
                backup = Some(bak);
            }

            let restore_backup = |bak: &Option<PathBuf>| {
                if let Some(b) = bak {
                    let _ = std::fs::rename(b, &dst);
                }
            };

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
                    Err(map_local_io_error(
                        &rename_err,
                        format!("move {} -> {}", src.display(), dst.display()),
                    ))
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
        let parent_norm = validate_local_virtual_path(parent)?;
        let start_dir = local_virtual_to_fs_path(&parent_norm);
        let needle = keyword.trim().to_ascii_lowercase();
        let limit = usize::try_from(per_page.max(1)).unwrap_or(50);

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
                    let is_dir = item.file_type().is_ok_and(|ft| ft.is_dir());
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

        let total = i64::try_from(entries.len()).unwrap_or(i64::MAX);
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
    use super::ops::{same_directory_entry_alias, same_filesystem_entry};
    use super::{fs_path_to_local_virtual, normalize_local_virtual_path, LocalStorageProvider};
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
        use crate::sys::classify_win32_dir_access_error;
        assert_eq!(classify_win32_dir_access_error(5), Some(false));
        assert_eq!(classify_win32_dir_access_error(19), Some(false));
        assert_eq!(classify_win32_dir_access_error(1314), Some(false));
        assert_eq!(classify_win32_dir_access_error(1920), Some(false));
        assert_eq!(classify_win32_dir_access_error(1), None);
        assert_eq!(classify_win32_dir_access_error(50), None);
        assert_eq!(classify_win32_dir_access_error(87), None);
    }

    #[test]
    fn same_filesystem_entry_distinguishes_same_inode_from_distinct_files() {
        let dir = tempfile::tempdir().expect("create temp test dir");
        let file_a = dir.path().join("photo.jpg");
        let file_b = dir.path().join("other.jpg");
        let missing = dir.path().join("missing.jpg");
        std::fs::write(&file_a, b"alpha").expect("write file_a");
        std::fs::write(&file_b, b"beta").expect("write file_b");

        assert!(same_filesystem_entry(&file_a, &file_a));
        assert!(!same_filesystem_entry(&file_a, &file_b));
        assert!(!same_filesystem_entry(&file_a, &missing));

        #[cfg(unix)]
        {
            let hard_alias = dir.path().join("Photo.jpg");
            std::fs::hard_link(&file_a, &hard_alias).expect("create hard link");
            assert!(same_filesystem_entry(&file_a, &hard_alias));

            let sym = dir.path().join("link.jpg");
            std::os::unix::fs::symlink(&file_a, &sym).expect("create symlink");
            assert!(!same_filesystem_entry(&file_a, &sym));
        }
    }

    #[tokio::test]
    async fn local_rename_preserves_distinct_case_siblings_and_supports_same_inode_case_hop() {
        let dir = tempfile::tempdir().expect("create temp test dir");
        let provider = LocalStorageProvider::new();

        let lower = dir.path().join("alpha.txt");
        let upper = dir.path().join("Alpha.txt");
        std::fs::write(&lower, b"lower-data").expect("write alpha.txt");

        let fs_is_case_insensitive = std::fs::symlink_metadata(&upper).is_ok();
        if fs_is_case_insensitive {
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
            std::fs::write(&upper, b"upper-data").expect("write Alpha.txt");
            let lower_vpath = fs_path_to_local_virtual(&lower);
            let err = provider
                .rename(&lower_vpath, "Alpha.txt")
                .await
                .expect_err("distinct case-only sibling must return Conflict");
            assert!(matches!(err, CoreError::Conflict(_)));
            assert_eq!(std::fs::read(&lower).expect("lower intact"), b"lower-data");
            assert_eq!(std::fs::read(&upper).expect("upper intact"), b"upper-data");

            let same_lower = dir.path().join("beta.txt");
            let same_upper = dir.path().join("Beta.txt");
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
    }

    #[tokio::test]
    async fn move_and_copy_resolved_reject_distinct_hard_links_and_hop_symlinked_case_alias() {
        let dir = tempfile::tempdir().expect("create temp test dir");
        let provider = LocalStorageProvider::new();

        #[cfg(unix)]
        {
            let dir_vpath = fs_path_to_local_virtual(dir.path());
            let a = dir.path().join("orig.txt");
            let b = dir.path().join("other.txt");
            std::fs::write(&a, b"shared-inode").expect("write orig.txt");
            std::fs::hard_link(&a, &b).expect("create distinct-name hard link");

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

            let link_parent = tempfile::tempdir().expect("create symlink parent");
            let dir_link = link_parent.path().join("dir_link");
            std::os::unix::fs::symlink(dir.path(), &dir_link).expect("create dir symlink");
            let link_vpath = fs_path_to_local_virtual(&dir_link);

            let lower = dir.path().join("gamma.txt");
            let upper = dir.path().join("Gamma.txt");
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
        }
    }

    #[test]
    fn classify_and_map_local_io_errors_cover_posix_and_windows_lock_codes() {
        use super::{
            classify_local_io_error_for_platform, map_local_io_error_kind, LocalIoErrorKind,
        };
        use crate::error::CoreErrorCode;
        use std::io::{Error, ErrorKind};

        // 1. NotFound -> 404 / not_found / CoreError::NotFound
        let nf_kind = classify_local_io_error_for_platform(ErrorKind::NotFound, None, false);
        assert_eq!(nf_kind, LocalIoErrorKind::NotFound);
        assert_eq!(nf_kind.http_status(), 404);
        assert_eq!(nf_kind.error_code(), "not_found");
        let nf_err = map_local_io_error_kind(nf_kind, &Error::from(ErrorKind::NotFound), "/a");
        assert!(matches!(nf_err, CoreError::NotFound(ref p) if p == "/a"));

        // 2. POSIX PermissionDenied & Win32 ERROR_ACCESS_DENIED (5) -> 403 / permission_denied
        for kind in [
            classify_local_io_error_for_platform(ErrorKind::PermissionDenied, Some(13), false),
            classify_local_io_error_for_platform(ErrorKind::Other, Some(5), true),
        ] {
            assert_eq!(kind, LocalIoErrorKind::PermissionDenied);
            assert_eq!(kind.http_status(), 403);
            assert_eq!(kind.error_code(), "permission_denied");
            let mapped =
                map_local_io_error_kind(kind, &Error::from(ErrorKind::PermissionDenied), "/b");
            assert!(matches!(mapped, CoreError::PermissionDenied(_)));
            assert_eq!(mapped.to_ffi_error().status, Some(403));
        }

        // 3. Win32 ERROR_SHARING_VIOLATION (32) & ERROR_LOCK_VIOLATION (33) -> 423 / file_locked
        for raw_code in [32, 33] {
            let kind = classify_local_io_error_for_platform(ErrorKind::Other, Some(raw_code), true);
            assert_eq!(kind, LocalIoErrorKind::FileLocked);
            assert_eq!(kind.http_status(), 423);
            assert_eq!(kind.error_code(), "file_locked");
            let mapped = map_local_io_error_kind(
                kind,
                &Error::other("sharing violation"),
                "C:\\DumpStack.log",
            );
            assert!(matches!(
                mapped,
                CoreError::Upstream {
                    status: 423,
                    ref message
                } if message == "file_locked"
            ));
            let ffi = mapped.to_ffi_error();
            assert_eq!(ffi.code, CoreErrorCode::Upstream);
            assert_eq!(ffi.status, Some(423));
            assert_eq!(ffi.message, "file_locked");
        }

        // 4. POSIX raw errno 32 (EPIPE), 33 (EDOM), 5 (EIO) must NOT be misclassified as Windows codes.
        for posix_code in [5, 32, 33] {
            let kind =
                classify_local_io_error_for_platform(ErrorKind::Other, Some(posix_code), false);
            assert_eq!(kind, LocalIoErrorKind::Io);
            assert_eq!(kind.http_status(), 500);
            assert_eq!(kind.error_code(), "io_error");
        }

        // 5. IsADirectory -> 400 / is_directory / CoreError::InvalidArgument
        let dir_kind = classify_local_io_error_for_platform(ErrorKind::IsADirectory, None, false);
        assert_eq!(dir_kind, LocalIoErrorKind::IsDirectory);
        assert_eq!(dir_kind.http_status(), 400);
        assert_eq!(dir_kind.error_code(), "is_directory");
        let dir_err =
            map_local_io_error_kind(dir_kind, &Error::from(ErrorKind::IsADirectory), "/d");
        assert!(matches!(dir_err, CoreError::InvalidArgument(_)));
    }

    #[tokio::test]
    async fn resolve_stream_preflight_rejects_missing_directory_and_unreadable_file() {
        let dir = tempfile::tempdir().expect("tempdir");
        let provider = LocalStorageProvider::new();

        // Regular readable file succeeds and returns accurate content_length.
        let ok_file = dir.path().join("sample.txt");
        std::fs::write(&ok_file, b"orbis-ok").expect("write ok_file");
        let ok_res = provider
            .resolve_stream(&fs_path_to_local_virtual(&ok_file), None)
            .await
            .expect("readable file resolves");
        assert!(ok_res.url.starts_with("local://"));
        assert_eq!(ok_res.content_length, Some(8));

        // Missing file fails with CoreError::NotFound.
        let missing = dir.path().join("missing.txt");
        let missing_err = provider
            .resolve_stream(&fs_path_to_local_virtual(&missing), None)
            .await
            .expect_err("missing file must fail");
        assert!(matches!(missing_err, CoreError::NotFound(_)));

        // Directory fails with CoreError::InvalidArgument.
        let folder = dir.path().join("sub_folder");
        std::fs::create_dir(&folder).expect("mkdir");
        let dir_err = provider
            .resolve_stream(&fs_path_to_local_virtual(&folder), None)
            .await
            .expect_err("directory must fail resolve_stream");
        assert!(matches!(dir_err, CoreError::InvalidArgument(_)));

        // Unreadable file (`chmod 000` on Unix) fails at FFI preflight with PermissionDenied.
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let blocked = dir.path().join("unreadable.log");
            std::fs::write(&blocked, b"secret").expect("write blocked");
            std::fs::set_permissions(&blocked, std::fs::Permissions::from_mode(0o000))
                .expect("chmod 000");

            let res = provider
                .resolve_stream(&fs_path_to_local_virtual(&blocked), None)
                .await;

            // Always restore permissions before asserting so tempdir cleanup succeeds.
            let _ = std::fs::set_permissions(&blocked, std::fs::Permissions::from_mode(0o644));

            let err = res.expect_err("chmod 000 file must fail resolve_stream preflight");
            assert!(
                matches!(err, CoreError::PermissionDenied(_)),
                "expected CoreError::PermissionDenied, got {err:?}"
            );
        }
    }
}
