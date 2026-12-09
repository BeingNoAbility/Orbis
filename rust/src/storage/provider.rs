//! The protocol-agnostic storage contract.

use async_trait::async_trait;

use crate::error::{CoreError, CoreResult};
use crate::models::{
    AccountPermissions, Capabilities, DirPage, FileEntry, OfflineDownloadTask, ResolvedStream,
    ShareLinkInfo, StorageSpaceInfo,
};

/// Everything Orbis can do against a remote site.
///
/// Stage 1 ships two implementations (OpenList native REST + WebDAV); Stage 2
/// adds SMB/SFTP/S3 behind the very same trait.
#[async_trait]
pub trait StorageProvider: Send + Sync {
    /// Feature matrix of the underlying protocol.
    fn capabilities(&self) -> Capabilities;

    /// Effective account permissions for the authenticated principal.
    async fn permissions(&self) -> CoreResult<AccountPermissions> {
        Ok(AccountPermissions::full_no_offline())
    }

    /// Effective permissions for a specific directory path.
    ///
    /// Remote providers inherit account-level [`Self::permissions`] by default;
    /// local storage inspects host filesystem writability of `path`.
    async fn path_permissions(&self, _path: &str) -> CoreResult<AccountPermissions> {
        self.permissions().await
    }

    /// Verifies that credentials and connectivity work.
    async fn test_connection(&self) -> CoreResult<()>;

    /// Authenticates with an explicit one-time 2FA code (OpenList only) and returns
    /// the freshly issued session token for secure OS Keychain persistence.
    async fn authenticate_with_otp(&self, _otp_code: &str) -> CoreResult<String> {
        Err(CoreError::Unsupported(
            "2FA authentication not supported by this provider".to_string(),
        ))
    }

    /// Returns the provider's currently cached session token, if any (OpenList only).
    async fn current_auth_token(&self) -> Option<String> {
        None
    }

    /// Queries total/used/free storage capacity for `path`, or `Ok(None)` when
    /// unsupported by the protocol or upstream server.
    async fn storage_space(&self, _path: &str) -> CoreResult<Option<StorageSpaceInfo>> {
        Ok(None)
    }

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

    /// Copies a single item from `src_dir/src_name` to `dst_dir/dst_name` with
    /// explicit conflict-overwrite control.
    async fn copy_item_resolved(
        &self,
        src_dir: &str,
        dst_dir: &str,
        src_name: &str,
        dst_name: &str,
        overwrite: bool,
    ) -> CoreResult<()> {
        if src_name == dst_name && !overwrite {
            return self
                .copy_items(src_dir, dst_dir, &[src_name.to_string()])
                .await;
        }
        Err(CoreError::Unsupported(
            "conflict-aware copy not supported by this provider".to_string(),
        ))
    }

    /// Moves a single item from `src_dir/src_name` to `dst_dir/dst_name` with
    /// explicit conflict-overwrite control.
    async fn move_item_resolved(
        &self,
        src_dir: &str,
        dst_dir: &str,
        src_name: &str,
        dst_name: &str,
        overwrite: bool,
    ) -> CoreResult<()> {
        if src_name == dst_name && !overwrite {
            return self
                .move_items(src_dir, dst_dir, &[src_name.to_string()])
                .await;
        }
        Err(CoreError::Unsupported(
            "conflict-aware move not supported by this provider".to_string(),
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

    /// Resolves a shareable link (e.g. OpenList signed `raw_url` or WebDAV URL with auth warning).
    async fn resolve_share_link(
        &self,
        path: &str,
        password: Option<&str>,
    ) -> CoreResult<ShareLinkInfo> {
        let stream = self.resolve_stream(path, password).await?;
        let requires_auth = !stream.headers.is_empty();
        Ok(ShareLinkInfo {
            url: stream.url,
            is_direct: !requires_auth,
            requires_auth,
            provider_label: "WebDAV".to_string(),
            warning: if requires_auth {
                Some("WebDAV link requires account credentials to open.".to_string())
            } else {
                None
            },
        })
    }

    /// Lists available server-side offline download tools (OpenList only).
    async fn list_offline_download_tools(&self) -> CoreResult<Vec<String>> {
        Ok(Vec::new())
    }

    /// Submits one or more URLs to server-side offline download (OpenList only).
    async fn add_offline_download(
        &self,
        _path: &str,
        _urls: &[String],
        _tool: &str,
        _delete_policy: &str,
    ) -> CoreResult<Vec<OfflineDownloadTask>> {
        Err(CoreError::Unsupported(
            "offline download not supported by this provider".to_string(),
        ))
    }

    /// Lists both active (`undone`) and completed (`done`) server-side offline download tasks.
    async fn list_offline_tasks(&self) -> CoreResult<Vec<OfflineDownloadTask>> {
        Ok(Vec::new())
    }

    /// Cancels an active offline download task.
    async fn cancel_offline_task(&self, _tid: &str) -> CoreResult<()> {
        Err(CoreError::Unsupported(
            "offline download not supported by this provider".to_string(),
        ))
    }

    /// Deletes a completed/failed offline download task record.
    async fn delete_offline_task(&self, _tid: &str) -> CoreResult<()> {
        Err(CoreError::Unsupported(
            "offline download not supported by this provider".to_string(),
        ))
    }

    /// Retries a failed offline download task.
    async fn retry_offline_task(&self, _tid: &str) -> CoreResult<()> {
        Err(CoreError::Unsupported(
            "offline download not supported by this provider".to_string(),
        ))
    }

    /// Clears all completed offline download task records.
    async fn clear_done_offline_tasks(&self) -> CoreResult<()> {
        Err(CoreError::Unsupported(
            "offline download not supported by this provider".to_string(),
        ))
    }
}
