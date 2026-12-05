//! Experimental pure-Rust SMB 2.x / 3.1.1 storage driver backed by `smb` (`smb-rs`).
//!
//! Zero C dependencies (`libsmb2` / `libsmbclient` not required), supports async
//! `tokio` I/O, SMB 3.1.1 encryption/signing/LZ4 compression, multi-credit block
//! reads, and integrates directly into Orbis's `LocalProxyServer` sliding-window
//! `BlockCache` so players (`libmpv` / `Media3`) stream LAN shares over HTTP Range.

use std::sync::Arc;

use async_trait::async_trait;
use bytes::Bytes;
use futures_util::StreamExt;
use smb::resource::{Directory, File, FileCreateArgs, GetLen, Resource};
use smb::{
    Client, ClientConfig, CreateOptions, DirAccessMask, FileAccessMask, FileAttributes,
    FileDirectoryInformation, FileDispositionInformation, FileRenameInformation, UncPath,
};
use tokio::sync::Mutex as AsyncMutex;

use crate::error::{CoreError, CoreResult};
use crate::models::{
    file_name_of, infer_file_type, join_virtual_path, normalize_virtual_path, Capabilities,
    DirPage, FileEntry, ResolvedStream, ServerConfig,
};
use crate::storage::provider::StorageProvider;

/// Seconds between Windows FILETIME epoch (1601-01-01) and Unix epoch (1970-01-01).
const FILETIME_UNIX_DIFF_SECS: i64 = 11_644_473_600;

/// Parsed SMB server target (`smb://host/share/optional_subpath` or `\\host\share`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SmbTarget {
    pub host: String,
    pub share: String,
    pub base_subpath: String,
}

/// Parses an SMB URL (`smb://host/share/sub`, `\\host\share\sub`, or `host/share`)
/// into a normalized [`SmbTarget`].
pub fn parse_smb_target(raw: &str) -> CoreResult<SmbTarget> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err(CoreError::InvalidArgument(
            "SMB address is empty".to_string(),
        ));
    }

    let stripped = trimmed
        .strip_prefix("smb://")
        .or_else(|| trimmed.strip_prefix("SMB://"))
        .or_else(|| trimmed.strip_prefix(r"\\"))
        .or_else(|| trimmed.strip_prefix("//"))
        .unwrap_or(trimmed);

    let normalized = stripped.replace('\\', "/");
    let mut parts = normalized.split('/').filter(|s| !s.is_empty());

    let host_raw = parts
        .next()
        .ok_or_else(|| CoreError::InvalidArgument("SMB host is missing".to_string()))?;
    // Strip optional :port suffix (smb-rs uses standard port 445 or config).
    let host = host_raw.split(':').next().unwrap_or(host_raw).to_string();
    let share = parts
        .next()
        .ok_or_else(|| {
            CoreError::InvalidArgument(
                "SMB share name is required (e.g. smb://192.168.1.10/Movies)".to_string(),
            )
        })?
        .to_string();

    let rest: Vec<&str> = parts.collect();
    let base_subpath = if rest.is_empty() {
        String::new()
    } else {
        rest.join(r"\")
    };

    Ok(SmbTarget {
        host,
        share,
        base_subpath,
    })
}

/// Converts a Windows FILETIME (100-nanosecond intervals since 1601-01-01) to Unix seconds.
pub fn filetime_to_unix_secs(ticks: u64) -> i64 {
    let secs = (ticks / 10_000_000) as i64;
    (secs - FILETIME_UNIX_DIFF_SECS).max(0)
}

/// Experimental pure-Rust SMB 2.x / 3.1.1 [`StorageProvider`].
pub struct SmbProvider {
    config: ServerConfig,
    target: SmbTarget,
    client: Arc<Client>,
    connected: AsyncMutex<bool>,
}

impl SmbProvider {
    /// Creates a new SMB provider after validating the UNC/SMB target URL.
    pub fn new(config: ServerConfig) -> CoreResult<Self> {
        let target = parse_smb_target(&config.base_url)?;
        let client = Arc::new(Client::new(ClientConfig::default()));
        Ok(Self {
            config,
            target,
            client,
            connected: AsyncMutex::new(false),
        })
    }

    /// Builds the share root [`UncPath`] (`\\host\share`).
    fn share_unc(&self) -> CoreResult<UncPath> {
        UncPath::new(&self.target.host)
            .and_then(|u| u.with_share(&self.target.share))
            .map_err(|e| CoreError::InvalidArgument(format!("invalid SMB UNC path: {e}")))
    }

    /// Resolves a virtual path (e.g. `/Movies/demo.mkv`) into a share-relative [`UncPath`].
    fn unc_for(&self, virtual_path: &str) -> CoreResult<UncPath> {
        let root_unc = self.share_unc()?;
        let norm = normalize_virtual_path(virtual_path);
        let rel = norm.trim_start_matches('/').replace('/', r"\");

        let combined = match (self.target.base_subpath.is_empty(), rel.is_empty()) {
            (true, true) => String::new(),
            (false, true) => self.target.base_subpath.clone(),
            (true, false) => rel,
            (false, false) => format!(r"{}\{}", self.target.base_subpath, rel),
        };

        if combined.is_empty() {
            Ok(root_unc)
        } else {
            Ok(root_unc.with_path(&combined))
        }
    }

    /// Lazily connects and authenticates to the SMB share (singleflight guarded).
    async fn ensure_connected(&self) -> CoreResult<()> {
        let mut guard = self.connected.lock().await;
        if *guard {
            return Ok(());
        }
        let share_unc = self.share_unc()?;
        let username = if self.config.username.trim().is_empty() {
            "Guest"
        } else {
            self.config.username.trim()
        };
        self.client
            .share_connect(&share_unc, username, self.config.password.clone())
            .await
            .map_err(map_smb_err)?;
        *guard = true;
        Ok(())
    }
}

fn map_smb_err(err: smb::Error) -> CoreError {
    let msg = err.to_string();
    let lower = msg.to_ascii_lowercase();
    if lower.contains("logon") || lower.contains("access_denied") || lower.contains("denied") {
        CoreError::Auth(format!("SMB authentication/access error: {msg}"))
    } else if lower.contains("not_found") || lower.contains("object_name_not_found") {
        CoreError::NotFound(format!("SMB path not found: {msg}"))
    } else {
        CoreError::Network(format!("SMB error: {msg}"))
    }
}

#[async_trait]
impl StorageProvider for SmbProvider {
    fn capabilities(&self) -> Capabilities {
        Capabilities {
            supports_pagination: false,
            supports_server_search: false,
            supports_thumbnails: false,
            supports_direct_link: false,
            supports_offline_dl: false,
        }
    }

    async fn test_connection(&self) -> CoreResult<()> {
        self.ensure_connected().await?;
        let unc = self.unc_for("/")?;
        let args = FileCreateArgs::make_open_existing(
            DirAccessMask::new().with_list_directory(true).into(),
        );
        let _ = self
            .client
            .create_file(&unc, &args)
            .await
            .map_err(map_smb_err)?;
        Ok(())
    }

    async fn list_dir(
        &self,
        path: &str,
        _page: i32,
        _per_page: i32,
        _refresh: bool,
        _password: Option<&str>,
    ) -> CoreResult<DirPage> {
        self.ensure_connected().await?;
        let norm_path = normalize_virtual_path(path);
        let unc = self.unc_for(&norm_path)?;
        let args = FileCreateArgs::make_open_existing(
            DirAccessMask::new().with_list_directory(true).into(),
        );
        let resource = self
            .client
            .create_file(&unc, &args)
            .await
            .map_err(map_smb_err)?;

        let dir: Arc<Directory> = match resource {
            Resource::Directory(d) => Arc::new(d),
            _ => {
                return Err(CoreError::InvalidArgument(format!(
                    "{norm_path} is not a directory"
                )));
            }
        };

        let mut stream = Directory::query::<FileDirectoryInformation>(&dir, "*")
            .await
            .map_err(map_smb_err)?;

        let mut entries = Vec::new();
        while let Some(item_res) = stream.next().await {
            let info = item_res.map_err(map_smb_err)?;
            let name = info.file_name.to_string();
            if name == "." || name == ".." || name.is_empty() {
                continue;
            }
            let is_dir = info.file_attributes.directory();
            let size = if is_dir { 0 } else { info.end_of_file as i64 };
            let modified_at = filetime_to_unix_secs(*info.last_write_time);
            let entry_path = join_virtual_path(&norm_path, &name);
            let file_type = infer_file_type(&name, is_dir);
            entries.push(FileEntry {
                name,
                path: entry_path,
                is_dir,
                size,
                modified_at,
                file_type,
                thumb_url: None,
                etag: None,
                sign: None,
            });
        }

        let total = entries.len() as i64;
        Ok(DirPage {
            path: norm_path,
            entries,
            total,
            page: 1,
            per_page: total.max(1) as i32,
            has_more: false,
            from_cache: false,
        })
    }

    async fn stat(&self, path: &str, _password: Option<&str>) -> CoreResult<FileEntry> {
        self.ensure_connected().await?;
        let norm_path = normalize_virtual_path(path);
        let unc = self.unc_for(&norm_path)?;
        let args = FileCreateArgs::make_open_existing(
            FileAccessMask::new().with_file_read_attributes(true),
        );
        let resource = self
            .client
            .create_file(&unc, &args)
            .await
            .map_err(map_smb_err)?;

        let name = file_name_of(&norm_path);
        match resource {
            Resource::Directory(_) => Ok(FileEntry {
                name,
                path: norm_path,
                is_dir: true,
                size: 0,
                modified_at: 0,
                file_type: crate::models::FileType::Directory,
                thumb_url: None,
                etag: None,
                sign: None,
            }),
            Resource::File(file) => {
                let len = file.get_len().await.map_err(map_smb_err)? as i64;
                let file_type = infer_file_type(&name, false);
                Ok(FileEntry {
                    name,
                    path: norm_path,
                    is_dir: false,
                    size: len,
                    modified_at: 0,
                    file_type,
                    thumb_url: None,
                    etag: None,
                    sign: None,
                })
            }
            _ => Err(CoreError::Unsupported(
                "unsupported SMB resource".to_string(),
            )),
        }
    }

    async fn resolve_stream(
        &self,
        path: &str,
        password: Option<&str>,
    ) -> CoreResult<ResolvedStream> {
        let meta = self.stat(path, password).await?;
        let norm = normalize_virtual_path(path);
        Ok(ResolvedStream {
            url: format!("smb://{}/{}{}", self.target.host, self.target.share, norm),
            headers: Vec::new(),
            content_length: Some(meta.size),
            accept_ranges: true,
            expires_at: None,
        })
    }

    async fn read_range(&self, path: &str, offset: u64, length: usize) -> CoreResult<Bytes> {
        if length == 0 {
            return Ok(Bytes::new());
        }
        self.ensure_connected().await?;
        let unc = self.unc_for(path)?;
        let args = FileCreateArgs::make_open_existing(
            FileAccessMask::new()
                .with_file_read_data(true)
                .with_file_read_attributes(true),
        );
        let resource = match self.client.create_file(&unc, &args).await {
            Ok(res) => res,
            Err(err) => {
                *self.connected.lock().await = false;
                return Err(map_smb_err(err));
            }
        };
        let file: File = match resource {
            Resource::File(f) => f,
            _ => {
                return Err(CoreError::InvalidArgument(format!(
                    "{path} is not a readable SMB file"
                )));
            }
        };

        let mut out = vec![0u8; length];
        let mut filled = 0usize;
        while filled < length {
            let n = match file
                .read_block(&mut out[filled..], offset + filled as u64, None, false)
                .await
            {
                Ok(n) => n,
                Err(e) => {
                    *self.connected.lock().await = false;
                    return Err(CoreError::Network(format!("SMB read failed: {e}")));
                }
            };
            if n == 0 {
                break;
            }
            filled += n;
        }
        out.truncate(filled);
        Ok(Bytes::from(out))
    }

    async fn mkdir(&self, path: &str) -> CoreResult<()> {
        self.ensure_connected().await?;
        let unc = self.unc_for(path)?;
        let args = FileCreateArgs::make_create_new(
            FileAttributes::new().with_directory(true),
            CreateOptions::new().with_directory_file(true),
        );
        let _ = self
            .client
            .create_file(&unc, &args)
            .await
            .map_err(map_smb_err)?;
        Ok(())
    }

    async fn rename(&self, path: &str, new_name: &str) -> CoreResult<()> {
        self.ensure_connected().await?;
        let norm = normalize_virtual_path(path);
        let parent = crate::models::parent_virtual_path(&norm);
        let target_vpath = join_virtual_path(&parent, new_name);
        let src_unc = self.unc_for(&norm)?;
        let dst_unc = self.unc_for(&target_vpath)?;
        let dst_rel = dst_unc.path().unwrap_or(new_name);

        let args = FileCreateArgs::make_open_existing(
            FileAccessMask::new()
                .with_delete(true)
                .with_file_write_attributes(true),
        );
        let resource = self
            .client
            .create_file(&src_unc, &args)
            .await
            .map_err(map_smb_err)?;
        let handle = match &resource {
            Resource::File(f) => f.handle(),
            Resource::Directory(d) => d.handle(),
            _ => return Err(CoreError::Unsupported("cannot rename resource".to_string())),
        };
        let info = FileRenameInformation {
            replace_if_exists: false.into(),
            root_directory: 0,
            file_name: dst_rel.into(),
        };
        handle.set_info(info).await.map_err(map_smb_err)?;
        Ok(())
    }

    async fn delete(&self, dir_path: &str, names: &[String]) -> CoreResult<()> {
        self.ensure_connected().await?;
        for name in names {
            let vpath = join_virtual_path(dir_path, name);
            let unc = self.unc_for(&vpath)?;
            let args = FileCreateArgs::make_open_existing(FileAccessMask::new().with_delete(true));
            let resource = self
                .client
                .create_file(&unc, &args)
                .await
                .map_err(map_smb_err)?;
            let handle = match &resource {
                Resource::File(f) => f.handle(),
                Resource::Directory(d) => d.handle(),
                _ => continue,
            };
            handle
                .set_info(FileDispositionInformation {
                    delete_pending: true.into(),
                })
                .await
                .map_err(map_smb_err)?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_smb_url_and_unc_formats() {
        let a = parse_smb_target("smb://192.168.1.10/Movies").unwrap();
        assert_eq!(a.host, "192.168.1.10");
        assert_eq!(a.share, "Movies");
        assert_eq!(a.base_subpath, "");

        let b = parse_smb_target(r"\\192.168.1.20\Media\4K\Anime").unwrap();
        assert_eq!(b.host, "192.168.1.20");
        assert_eq!(b.share, "Media");
        assert_eq!(b.base_subpath, r"4K\Anime");

        let c = parse_smb_target("nas.local:445/Public/Docs").unwrap();
        assert_eq!(c.host, "nas.local");
        assert_eq!(c.share, "Public");
        assert_eq!(c.base_subpath, "Docs");

        assert!(parse_smb_target("smb://192.168.1.10").is_err());
        assert!(parse_smb_target("").is_err());
    }

    #[test]
    fn converts_windows_filetime_to_unix_epoch() {
        // 2024-05-01T00:00:00Z -> 1714521600 Unix secs
        let unix = 1_714_521_600u64;
        let ticks = (unix + FILETIME_UNIX_DIFF_SECS as u64) * 10_000_000;
        assert_eq!(filetime_to_unix_secs(ticks), unix as i64);
        assert_eq!(filetime_to_unix_secs(0), 0);
    }
}
