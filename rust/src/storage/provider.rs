//! The protocol-agnostic storage contract.

use async_trait::async_trait;

use crate::error::{CoreError, CoreResult};
use crate::models::{Capabilities, DirPage, FileEntry, ResolvedStream};

/// Everything Orbis can do against a remote site.
///
/// Stage 1 ships two implementations (OpenList native REST + WebDAV); Stage 2
/// adds SMB/SFTP/S3 behind the very same trait.
#[async_trait]
pub trait StorageProvider: Send + Sync {
    /// Feature matrix of the underlying protocol.
    fn capabilities(&self) -> Capabilities;

    /// Verifies that credentials and connectivity work.
    async fn test_connection(&self) -> CoreResult<()>;

    /// Lists one directory page.
    async fn list_dir(
        &self,
        path: &str,
        page: i32,
        per_page: i32,
        refresh: bool,
        password: Option<&str>,
    ) -> CoreResult<DirPage>;

    /// Returns metadata for a single path.
    async fn stat(&self, path: &str, password: Option<&str>) -> CoreResult<FileEntry>;

    /// Resolves a directly consumable URL plus the headers it needs.
    async fn resolve_stream(
        &self,
        path: &str,
        password: Option<&str>,
    ) -> CoreResult<ResolvedStream>;

    /// Creates a directory.
    async fn mkdir(&self, path: &str) -> CoreResult<()>;

    /// Renames an item inside its parent directory.
    async fn rename(&self, path: &str, new_name: &str) -> CoreResult<()>;

    /// Deletes several items inside one directory.
    async fn delete(&self, dir_path: &str, names: &[String]) -> CoreResult<()>;

    /// Copies one or more items (files or folders) from `src_dir` to `dst_dir`.
    async fn copy_items(
        &self,
        _src_dir: &str,
        _dst_dir: &str,
        _names: &[String],
    ) -> CoreResult<()> {
        Err(CoreError::Unsupported(
            "server-side copy not supported by this provider".to_string(),
        ))
    }

    /// Moves one or more items (files or folders) from `src_dir` to `dst_dir`.
    async fn move_items(
        &self,
        _src_dir: &str,
        _dst_dir: &str,
        _names: &[String],
    ) -> CoreResult<()> {
        Err(CoreError::Unsupported(
            "server-side move not supported by this provider".to_string(),
        ))
    }

    /// Server-side search; drivers without support keep this default.
    async fn search(
        &self,
        _parent: &str,
        _keyword: &str,
        _page: i32,
        _per_page: i32,
    ) -> CoreResult<DirPage> {
        Err(CoreError::Unsupported(
            "server-side search not supported".to_string(),
        ))
    }

    /// Optional direct byte-range reader for non-HTTP protocols (e.g., SMB 3.1.1).
    async fn read_range(
        &self,
        _path: &str,
        _offset: u64,
        _length: usize,
    ) -> CoreResult<bytes::Bytes> {
        Err(CoreError::Unsupported(
            "direct byte-range read not implemented for this provider".to_string(),
        ))
    }

    /// Zero-copy streaming upload to `remote_path`.
    async fn upload_stream(
        &self,
        _remote_path: &str,
        _body: reqwest::Body,
        _content_length: u64,
    ) -> CoreResult<()> {
        Err(CoreError::Unsupported(
            "streaming upload not supported by this provider".to_string(),
        ))
    }
}
