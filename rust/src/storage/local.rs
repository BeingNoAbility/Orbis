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
    ShareLinkInfo,
};

/// Maximum entries scanned during a local recursive search to stay responsive.
const MAX_LOCAL_SEARCH_SCANNED: usize = 3_000;

/// Converts an Orbis virtual path (e.g. `/home/user/a.mkv` or `/C:/Users/a.mkv`)
/// into a native OS [`PathBuf`].
pub fn local_virtual_to_fs_path(virtual_path: &str) -> PathBuf {
    let norm = normalize_virtual_path(virtual_path);
    #[cfg(windows)]
    {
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
    let raw = path.to_string_lossy().replace('\\', "/");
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

/// Recursively copies a file or directory tree from `src` to `dst`, guarding
/// against self-nesting (`dst` inside `src`) and symlink cycles.
fn copy_recursive_blocking(src: &Path, dst: &Path) -> CoreResult<()> {
    let mut visited = std::collections::HashSet::new();
    let src_canon = std::fs::canonicalize(src)
        .map_err(|e| CoreError::Io(format!("stat {}: {e}", src.display())))?;
    // Resolve destination's nearest existing ancestor to detect self-nesting copy.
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
    if ancestor.exists() {
        if let Ok(mut dst_resolved) = std::fs::canonicalize(ancestor) {
            for part in suffix_parts.into_iter().rev() {
                dst_resolved.push(part);
            }
            if dst_resolved == src_canon || dst_resolved.starts_with(&src_canon) {
                return Err(CoreError::InvalidArgument(format!(
                    "cannot copy directory '{}' into itself or its descendant '{}'",
                    src.display(),
                    dst.display()
                )));
            }
        }
    }
    copy_recursive_inner(src, dst, &mut visited)
}

fn copy_recursive_inner(
    src: &Path,
    dst: &Path,
    visited_dirs: &mut std::collections::HashSet<std::path::PathBuf>,
) -> CoreResult<()> {
    let link_meta = std::fs::symlink_metadata(src)
        .map_err(|e| CoreError::Io(format!("stat {}: {e}", src.display())))?;
    if link_meta.file_type().is_symlink() {
        // Guard against symlink cycles while still copying safe symlinked files.
        let Ok(target_canon) = std::fs::canonicalize(src) else {
            return Ok(());
        };
        if target_canon.is_dir() && !visited_dirs.insert(target_canon) {
            return Ok(());
        }
    }
    let meta = std::fs::metadata(src)
        .map_err(|e| CoreError::Io(format!("stat {}: {e}", src.display())))?;
    if meta.is_dir() {
        if let Ok(canon) = std::fs::canonicalize(src) {
            if !visited_dirs.insert(canon) {
                return Ok(());
            }
        }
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

/// Checks whether the current process can create, modify, or delete entries
/// inside `path` (falling back to the nearest existing ancestor directory).
pub(crate) fn is_local_dir_writable(path: &Path) -> bool {
    let mut candidate = path;
    while !candidate.exists() {
        match candidate.parent() {
            Some(parent) => candidate = parent,
            None => return false,
        }
    }
    let dir = if candidate.is_file() {
        candidate.parent().unwrap_or(candidate)
    } else {
        candidate
    };
    let meta = match std::fs::metadata(dir) {
        Ok(m) => m,
        Err(_) => return false,
    };
    if meta.permissions().readonly() {
        return false;
    }
    #[cfg(unix)]
    {
        use std::ffi::{c_char, c_int, CString};
        use std::os::unix::ffi::OsStrExt;

        extern "C" {
            fn access(path: *const c_char, amode: c_int) -> c_int;
        }
        const W_OK: c_int = 2;
        match CString::new(dir.as_os_str().as_bytes()) {
            Ok(c_path) => unsafe { access(c_path.as_ptr(), W_OK) == 0 },
            Err(_) => false,
        }
    }
    #[cfg(not(unix))]
    {
        true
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
                let Ok(meta) = item.metadata() else {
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
        let normalized = normalize_virtual_path(path);
        let src = local_virtual_to_fs_path(&normalized);
        let parent = parent_virtual_path(&normalized);
        let dst = local_virtual_to_fs_path(&join_virtual_path(&parent, new_name));
        if tokio::fs::try_exists(&dst).await.unwrap_or(false) {
            return Err(CoreError::Conflict(format!("file [{new_name}] exists")));
        }
        tokio::fs::rename(&src, &dst)
            .await
            .map_err(|e| match e.kind() {
                std::io::ErrorKind::PermissionDenied => {
                    CoreError::PermissionDenied(format!("rename {}: {e}", src.display()))
                }
                _ => CoreError::Io(format!(
                    "rename {} -> {}: {e}",
                    src.display(),
                    dst.display()
                )),
            })
    }

    async fn delete(&self, dir_path: &str, names: &[String]) -> CoreResult<()> {
        let dir_norm = normalize_virtual_path(dir_path);
        let targets: Vec<PathBuf> = names
            .iter()
            .map(|n| local_virtual_to_fs_path(&join_virtual_path(&dir_norm, n)))
            .collect();
        tokio::task::spawn_blocking(move || -> CoreResult<()> {
            for target in targets {
                let meta = match std::fs::symlink_metadata(&target) {
                    Ok(m) => m,
                    Err(e) if e.kind() == std::io::ErrorKind::NotFound => continue,
                    Err(e) => return Err(CoreError::Io(e.to_string())),
                };
                if meta.is_dir() {
                    std::fs::remove_dir_all(&target).map_err(|e| {
                        if e.kind() == std::io::ErrorKind::PermissionDenied {
                            CoreError::PermissionDenied(format!("delete {}: {e}", target.display()))
                        } else {
                            CoreError::Io(format!("delete {}: {e}", target.display()))
                        }
                    })?;
                } else {
                    std::fs::remove_file(&target).map_err(|e| {
                        if e.kind() == std::io::ErrorKind::PermissionDenied {
                            CoreError::PermissionDenied(format!("delete {}: {e}", target.display()))
                        } else {
                            CoreError::Io(format!("delete {}: {e}", target.display()))
                        }
                    })?;
                }
            }
            Ok(())
        })
        .await
        .map_err(|e| CoreError::Io(format!("local delete task failed: {e}")))?
    }

    async fn copy_items(&self, src_dir: &str, dst_dir: &str, names: &[String]) -> CoreResult<()> {
        let src_norm = normalize_virtual_path(src_dir);
        let dst_norm = normalize_virtual_path(dst_dir);
        let pairs: Vec<(PathBuf, PathBuf)> = names
            .iter()
            .map(|n| {
                (
                    local_virtual_to_fs_path(&join_virtual_path(&src_norm, n)),
                    local_virtual_to_fs_path(&join_virtual_path(&dst_norm, n)),
                )
            })
            .collect();
        tokio::task::spawn_blocking(move || -> CoreResult<()> {
            for (src, dst) in pairs {
                if src == dst {
                    continue;
                }
                if dst.exists() {
                    return Err(CoreError::Conflict(format!(
                        "file [{}] exists",
                        dst.file_name()
                            .map(|s| s.to_string_lossy().to_string())
                            .unwrap_or_default()
                    )));
                }
                copy_recursive_blocking(&src, &dst)?;
            }
            Ok(())
        })
        .await
        .map_err(|e| CoreError::Io(format!("local copy task failed: {e}")))?
    }

    async fn move_items(&self, src_dir: &str, dst_dir: &str, names: &[String]) -> CoreResult<()> {
        let src_norm = normalize_virtual_path(src_dir);
        let dst_norm = normalize_virtual_path(dst_dir);
        let pairs: Vec<(PathBuf, PathBuf)> = names
            .iter()
            .map(|n| {
                (
                    local_virtual_to_fs_path(&join_virtual_path(&src_norm, n)),
                    local_virtual_to_fs_path(&join_virtual_path(&dst_norm, n)),
                )
            })
            .collect();
        tokio::task::spawn_blocking(move || -> CoreResult<()> {
            for (src, dst) in pairs {
                if src == dst {
                    continue;
                }
                if dst.exists() {
                    return Err(CoreError::Conflict(format!(
                        "file [{}] exists",
                        dst.file_name()
                            .map(|s| s.to_string_lossy().to_string())
                            .unwrap_or_default()
                    )));
                }
                if let Some(parent) = dst.parent() {
                    if !parent.as_os_str().is_empty() {
                        std::fs::create_dir_all(parent)?;
                    }
                }
                // Try O(1) atomic rename first; fall back to copy + delete on cross-device moves (EXDEV).
                if std::fs::rename(&src, &dst).is_err() {
                    copy_recursive_blocking(&src, &dst)?;
                    if src.is_dir() {
                        std::fs::remove_dir_all(&src)?;
                    } else {
                        std::fs::remove_file(&src)?;
                    }
                }
            }
            Ok(())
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
