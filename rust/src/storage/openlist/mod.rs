//! OpenList native REST driver.
//!
//! Contract invariants:
//! * every response is wrapped in `{code, message, data}`;
//! * an empty directory returns `content: null` (not `[]`);
//! * `code` mirrors HTTP semantics even when the HTTP status is `200`.

mod auth;
mod client;
mod offline;
mod ops;

use async_trait::async_trait;
use tokio::sync::{Mutex, RwLock};

use super::build_http_client;
use super::provider::StorageProvider;
use crate::error::{CoreError, CoreResult};
use crate::models::{
    file_name_of, infer_file_type, join_virtual_path, normalize_base_url, normalize_virtual_path,
    parent_virtual_path, validate_entry_name, AccountPermissions, Capabilities, DirPage, FileEntry,
    OfflineDownloadTask, ResolvedStream, ServerConfig, ShareLinkInfo, StorageSpaceInfo,
};

use auth::TokenState;
use client::{header_pairs, parse_unix_seconds, FsGetData, FsListData, OpenListItem};

/// OpenList native driver.
pub struct OpenListProvider {
    pub(super) config: ServerConfig,
    pub(super) base_url: String,
    pub(super) root_prefix: String,
    pub(super) http: reqwest::Client,
    token: RwLock<TokenState>,
    /// Optional Base32 / `otpauth://` TOTP secret hydrated from OS Keychain only.
    pub(super) totp_secret: Option<String>,
    /// Cached `/api/me` effective account permissions.
    pub(super) cached_permissions: RwLock<Option<AccountPermissions>>,
    /// Cached `/api/me` server-side `base_path` (normalized; empty string for `/`).
    pub(super) cached_base_path: RwLock<Option<String>>,
    /// Singleflight mutex coalescing concurrent login / 401 refresh calls.
    pub(super) auth_refresh_lock: Mutex<()>,
}

impl std::fmt::Debug for OpenListProvider {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("OpenListProvider")
            .field("base_url", &self.base_url)
            .finish_non_exhaustive()
    }
}

impl OpenListProvider {
    /// Builds a driver from a stored site configuration.
    pub fn new(config: ServerConfig) -> CoreResult<Self> {
        let http = build_http_client(config.allow_insecure_tls)?;
        Self::with_client(config, http)
    }

    /// Builds a driver around an injected HTTP client (used by `AppCore` and tests).
    pub fn with_client(config: ServerConfig, http: reqwest::Client) -> CoreResult<Self> {
        Self::with_client_and_auth(config, http, None, None)
    }

    /// Builds a driver with optional OS-Keychain-hydrated JWT session token and
    /// optional RFC 6238 TOTP secret for automatic 2FA renewal.
    pub fn with_client_and_auth(
        config: ServerConfig,
        http: reqwest::Client,
        initial_token: Option<String>,
        totp_secret: Option<String>,
    ) -> CoreResult<Self> {
        let config = config.normalized();
        let base_url = normalize_base_url(&config.base_url);
        if base_url.is_empty() {
            return Err(CoreError::InvalidArgument(
                "OpenList base_url must not be empty".to_string(),
            ));
        }
        let norm_root = normalize_virtual_path(&config.root_path);
        let root_prefix = if norm_root == "/" {
            String::new()
        } else {
            norm_root
        };
        let clean_token = initial_token
            .map(|t| t.trim().to_string())
            .filter(|t| !t.is_empty());
        let clean_totp = totp_secret
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty());
        let initial_state = TokenState {
            token: clean_token,
            epoch: 0,
            needs_2fa: false,
            account_has_2fa: clean_totp.is_some(),
            auto_totp_failed: false,
        };
        Ok(Self {
            config,
            base_url,
            root_prefix,
            http,
            token: RwLock::new(initial_state),
            totp_secret: clean_totp,
            cached_permissions: RwLock::new(None),
            cached_base_path: RwLock::new(None),
            auth_refresh_lock: Mutex::new(()),
        })
    }

    pub(super) fn anonymous(&self) -> bool {
        self.config.username.trim().is_empty()
    }

    pub(super) fn endpoint(&self, path: &str) -> String {
        format!("{}{}", self.base_url, path)
    }

    /// Full URL for a possibly-relative `raw_url` returned by `/api/fs/get`.
    pub(super) fn absolute_url(&self, raw: &str) -> String {
        if raw.starts_with("http://") || raw.starts_with("https://") {
            raw.to_string()
        } else if raw.starts_with('/') {
            format!("{}{}", self.base_url, raw)
        } else {
            format!("{}/{}", self.base_url, raw)
        }
    }

    pub(super) fn remote_path(&self, path: &str) -> String {
        let normalized = normalize_virtual_path(path);
        if self.root_prefix.is_empty() {
            normalized
        } else if normalized == "/" {
            self.root_prefix.clone()
        } else {
            format!("{}{normalized}", self.root_prefix)
        }
    }

    pub(super) fn virtual_path(&self, remote: &str) -> String {
        let remote = normalize_virtual_path(remote);
        if self.root_prefix.is_empty() {
            return remote;
        }
        if remote == self.root_prefix {
            return "/".to_string();
        }
        match remote.strip_prefix(&self.root_prefix) {
            Some(rest) if rest.starts_with('/') => rest.to_string(),
            _ => remote,
        }
    }

    fn to_entry(&self, item: &OpenListItem, parent: &str) -> FileEntry {
        let path = join_virtual_path(parent, &item.name);
        let modified_at = parse_unix_seconds(&item.modified);
        let thumb_url = item
            .thumb
            .as_ref()
            .filter(|t| !t.is_empty())
            .map(|t| self.absolute_url(t));
        FileEntry {
            name: item.name.clone(),
            path,
            is_dir: item.is_dir,
            size: item.size,
            modified_at,
            file_type: infer_file_type(&item.name, item.is_dir),
            thumb_url,
            etag: None,
            sign: item.sign.clone(),
        }
    }
}

#[async_trait]
impl StorageProvider for OpenListProvider {
    fn capabilities(&self) -> Capabilities {
        Capabilities {
            supports_pagination: true,
            supports_server_search: true,
            supports_thumbnails: true,
            supports_direct_link: true,
            supports_offline_dl: true,
        }
    }

    async fn permissions(&self) -> CoreResult<AccountPermissions> {
        if let Some(cached) = self.cached_permissions.read().await.clone() {
            return Ok(cached);
        }
        // Fail-closed: never grant write/delete UI permissions when `/api/me` fails,
        // and do not cache transient errors so subsequent retries probe cleanly.
        match self.fetch_and_cache_me().await {
            Ok((resolved, _)) => Ok(resolved),
            Err(_) => Ok(AccountPermissions::read_only()),
        }
    }

    async fn test_connection(&self) -> CoreResult<()> {
        if self.anonymous() {
            self.list_dir("/", 1, 1, true, None).await.map(|_| ())
        } else {
            self.login().await.map(|_| ())
        }
    }

    async fn authenticate_with_otp(&self, otp_code: &str) -> CoreResult<String> {
        self.login_with_otp(otp_code).await
    }

    async fn current_auth_token(&self) -> Option<String> {
        self.token.read().await.token.clone()
    }

    async fn storage_space(&self, path: &str) -> CoreResult<Option<StorageSpaceInfo>> {
        self.query_storage_space(path).await
    }

    async fn list_dir(
        &self,
        path: &str,
        page: i32,
        per_page: i32,
        refresh: bool,
        password: Option<&str>,
    ) -> CoreResult<DirPage> {
        let remote = self.remote_path(path);
        let body = serde_json::json!({
            "path": remote,
            "password": password.unwrap_or(""),
            "page": page.max(1),
            "per_page": per_page.max(0),
            "refresh": refresh,
        });
        let data: FsListData = match self.post("/api/fs/list", body, path).await {
            Ok(data) => data,
            Err(CoreError::PermissionDenied(ref msg) | CoreError::Auth(ref msg))
                if refresh
                    && (msg.to_ascii_lowercase().contains("refresh")
                        || msg.to_ascii_lowercase().contains("permission")) =>
            {
                let fallback_body = serde_json::json!({
                    "path": remote,
                    "password": password.unwrap_or(""),
                    "page": page.max(1),
                    "per_page": per_page.max(0),
                    "refresh": false,
                });
                self.post("/api/fs/list", fallback_body, path).await?
            }
            Err(err) => return Err(err),
        };
        let items = data.content.unwrap_or_default();
        let entries: Vec<FileEntry> = items.iter().map(|item| self.to_entry(item, path)).collect();
        let total = if data.total > 0 {
            data.total
        } else {
            i64::try_from(entries.len()).unwrap_or(i64::MAX)
        };
        let has_more = per_page > 0 && i64::from(page.max(1)) * i64::from(per_page) < total;
        Ok(DirPage {
            path: normalize_virtual_path(path),
            entries,
            total,
            page: page.max(1),
            per_page,
            has_more,
            from_cache: false,
        })
    }

    async fn stat(&self, path: &str, password: Option<&str>) -> CoreResult<FileEntry> {
        let remote = self.remote_path(path);
        let body = serde_json::json!({
            "path": remote,
            "password": password.unwrap_or(""),
        });
        let data: FsGetData = self.post("/api/fs/get", body, path).await?;
        let name = if data.name.is_empty() {
            file_name_of(path)
        } else {
            data.name.clone()
        };
        Ok(FileEntry {
            name: name.clone(),
            path: normalize_virtual_path(path),
            is_dir: data.is_dir,
            size: data.size,
            modified_at: parse_unix_seconds(&data.modified),
            file_type: infer_file_type(&name, data.is_dir),
            thumb_url: data
                .thumb
                .filter(|t| !t.is_empty())
                .map(|t| self.absolute_url(&t)),
            etag: None,
            sign: data.sign,
        })
    }

    async fn resolve_stream(
        &self,
        path: &str,
        password: Option<&str>,
    ) -> CoreResult<ResolvedStream> {
        let remote = self.remote_path(path);
        let body = serde_json::json!({
            "path": remote,
            "password": password.unwrap_or(""),
        });
        let data: FsGetData = self.post("/api/fs/get", body, path).await?;
        let raw_url = data.raw_url.filter(|u| !u.is_empty()).ok_or_else(|| {
            CoreError::Unsupported(format!("OpenList returned no raw_url for {path}"))
        })?;
        let headers = header_pairs(data.header);
        Ok(ResolvedStream {
            url: self.absolute_url(&raw_url),
            headers,
            content_length: if data.size > 0 { Some(data.size) } else { None },
            accept_ranges: true,
            expires_at: None,
        })
    }

    async fn mkdir(&self, path: &str) -> CoreResult<()> {
        let remote = self.remote_path(path);
        let body = serde_json::json!({ "path": remote });
        self.post_mutation("/api/fs/mkdir", body, path).await
    }

    async fn rename(&self, path: &str, new_name: &str) -> CoreResult<()> {
        validate_entry_name(new_name)?;
        let parent = parent_virtual_path(path);
        let remote_parent = self.remote_path(&parent);
        let remote = if remote_parent == "/" {
            format!("/{}", file_name_of(path))
        } else {
            format!("{}/{}", remote_parent, file_name_of(path))
        };
        let body = serde_json::json!({ "path": remote, "name": new_name });
        self.post_mutation("/api/fs/rename", body, path).await
    }

    async fn delete(&self, dir_path: &str, names: &[String]) -> CoreResult<()> {
        if names.is_empty() {
            return Ok(());
        }
        for name in names {
            validate_entry_name(name)?;
        }
        let remote = self.remote_path(dir_path);
        let body = serde_json::json!({ "dir": remote, "names": names });
        self.post_mutation("/api/fs/remove", body, dir_path).await
    }

    async fn copy_items(&self, src_dir: &str, dst_dir: &str, names: &[String]) -> CoreResult<()> {
        if names.is_empty() {
            return Ok(());
        }
        for name in names {
            validate_entry_name(name)?;
        }
        let remote_src = self.remote_path(src_dir);
        let remote_dst = self.remote_path(dst_dir);
        let body = serde_json::json!({
            "src_dir": remote_src,
            "dst_dir": remote_dst,
            "names": names,
        });
        self.post_mutation("/api/fs/copy", body, dst_dir).await
    }

    async fn move_items(&self, src_dir: &str, dst_dir: &str, names: &[String]) -> CoreResult<()> {
        if names.is_empty() {
            return Ok(());
        }
        for name in names {
            validate_entry_name(name)?;
        }
        let remote_src = self.remote_path(src_dir);
        let remote_dst = self.remote_path(dst_dir);
        let body = serde_json::json!({
            "src_dir": remote_src,
            "dst_dir": remote_dst,
            "names": names,
        });
        self.post_mutation("/api/fs/move", body, dst_dir).await
    }

    async fn copy_item_resolved(
        &self,
        src_dir: &str,
        dst_dir: &str,
        src_name: &str,
        dst_name: &str,
        overwrite: bool,
    ) -> CoreResult<()> {
        self.copy_item_atomic(src_dir, dst_dir, src_name, dst_name, overwrite)
            .await
    }

    async fn move_item_resolved(
        &self,
        src_dir: &str,
        dst_dir: &str,
        src_name: &str,
        dst_name: &str,
        overwrite: bool,
    ) -> CoreResult<()> {
        self.move_item_atomic(src_dir, dst_dir, src_name, dst_name, overwrite)
            .await
    }

    async fn search(
        &self,
        parent: &str,
        keyword: &str,
        page: i32,
        per_page: i32,
    ) -> CoreResult<DirPage> {
        self.search_files(parent, keyword, page, per_page).await
    }

    async fn upload_stream(
        &self,
        remote_path: &str,
        body: reqwest::Body,
        content_length: u64,
    ) -> CoreResult<()> {
        self.upload_stream_impl(remote_path, body, content_length)
            .await
    }

    async fn resolve_share_link(
        &self,
        path: &str,
        password: Option<&str>,
    ) -> CoreResult<ShareLinkInfo> {
        let stream = self.resolve_stream(path, password).await?;
        let needs_custom_headers = !stream.headers.is_empty();
        let requires_auth = stream.headers.iter().any(|h| {
            h.name.eq_ignore_ascii_case("authorization") || h.name.eq_ignore_ascii_case("cookie")
        });
        let warning = if needs_custom_headers {
            let names: Vec<&str> = stream.headers.iter().map(|h| h.name.as_str()).collect();
            Some(format!(
                "Upstream requires custom HTTP headers ({}); opening this link directly without those headers may fail with 403.",
                names.join(", ")
            ))
        } else {
            None
        };
        Ok(ShareLinkInfo {
            url: stream.url,
            is_direct: !needs_custom_headers,
            requires_auth,
            provider_label: "OpenList".to_string(),
            warning,
        })
    }

    async fn list_offline_download_tools(&self) -> CoreResult<Vec<String>> {
        self.list_offline_tools_impl().await
    }

    async fn add_offline_download(
        &self,
        path: &str,
        urls: &[String],
        tool: &str,
        delete_policy: &str,
    ) -> CoreResult<Vec<OfflineDownloadTask>> {
        self.add_offline_download_impl(path, urls, tool, delete_policy)
            .await
    }

    async fn list_offline_tasks(&self) -> CoreResult<Vec<OfflineDownloadTask>> {
        self.list_offline_tasks_impl().await
    }

    async fn cancel_offline_task(&self, tid: &str) -> CoreResult<()> {
        self.cancel_offline_task_impl(tid).await
    }

    async fn delete_offline_task(&self, tid: &str) -> CoreResult<()> {
        self.delete_offline_task_impl(tid).await
    }

    async fn retry_offline_task(&self, tid: &str) -> CoreResult<()> {
        self.retry_offline_task_impl(tid).await
    }

    async fn clear_done_offline_tasks(&self) -> CoreResult<()> {
        self.clear_done_offline_tasks_impl().await
    }
}
