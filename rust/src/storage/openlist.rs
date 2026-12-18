//! OpenList native REST driver.
//!
//! Contract notes that must not be "guessed":
//! * every response is wrapped in `{code, message, data}`;
//! * an empty directory returns `content: null` (not `[]`);
//! * `code` mirrors HTTP semantics even when the HTTP status is `200`.

use async_trait::async_trait;
use serde::Deserialize;
use tokio::sync::{Mutex, RwLock};

use super::build_http_client;
use super::provider::StorageProvider;
use crate::error::{CoreError, CoreResult};
use crate::models::{
    file_name_of, infer_file_type, join_virtual_path, normalize_base_url, normalize_virtual_path,
    parent_virtual_path, AccountPermissions, Capabilities, DirPage, FileEntry, HeaderPair,
    OfflineDownloadTask, ResolvedStream, ServerConfig, ShareLinkInfo, StorageSpaceInfo,
};

/// OpenList wraps every payload in this envelope.
#[derive(Debug, Deserialize)]
struct ApiResp<T> {
    code: i32,
    #[serde(default)]
    message: String,
    data: Option<T>,
}

#[derive(Debug, Deserialize)]
struct LoginData {
    #[serde(default)]
    token: String,
}

/// Listing payload. `content` is `Option` because OpenList returns JSON `null`
/// for empty directories instead of `[]`.
#[derive(Debug, Deserialize)]
struct FsListData {
    #[serde(default)]
    content: Option<Vec<OpenListItem>>,
    #[serde(default)]
    total: i64,
}

#[derive(Debug, Clone, Deserialize)]
struct MountDetails {
    #[serde(default)]
    total_space: i64,
    #[serde(default)]
    used_space: i64,
    #[serde(default)]
    free_space: i64,
}

#[derive(Debug, Deserialize)]
struct OpenListItem {
    #[serde(default)]
    name: String,
    #[serde(default)]
    size: i64,
    #[serde(default)]
    is_dir: bool,
    #[serde(default)]
    modified: String,
    #[serde(default)]
    sign: Option<String>,
    #[serde(default)]
    thumb: Option<String>,
    #[serde(default)]
    mount_details: Option<MountDetails>,
}

/// `/api/fs/get` payload.
#[derive(Debug, Deserialize)]
struct FsGetData {
    #[serde(default)]
    name: String,
    #[serde(default)]
    size: i64,
    #[serde(default)]
    is_dir: bool,
    #[serde(default)]
    modified: String,
    #[serde(default)]
    raw_url: Option<String>,
    #[serde(default)]
    sign: Option<String>,
    #[serde(default)]
    thumb: Option<String>,
    /// Some OpenList builds emit an object, others a JSON-encoded string.
    #[serde(default)]
    header: Option<serde_json::Value>,
    #[serde(default)]
    mount_details: Option<MountDetails>,
}

#[derive(Debug, Deserialize)]
struct FsSearchData {
    #[serde(default)]
    content: Option<Vec<SearchItem>>,
    #[serde(default)]
    total: i64,
}

#[derive(Debug, Deserialize)]
struct SearchItem {
    #[serde(default)]
    parent: String,
    #[serde(default)]
    name: String,
    #[serde(default)]
    is_dir: bool,
    #[serde(default)]
    size: i64,
}

#[derive(Debug, Deserialize)]
struct MeData {
    #[serde(default)]
    role: i32,
    #[serde(default)]
    permission: i64,
    /// Server-side account mount scope (e.g. `/分享`); `/api/fs/search` returns
    /// global `parent` paths prefixed with this scope even though `/api/fs/get`
    /// and `/api/fs/list` expect paths relative to it.
    #[serde(default)]
    base_path: String,
    /// True when the OpenList user account has TOTP 2FA enabled.
    #[serde(default)]
    otp: bool,
}

#[derive(Debug, Deserialize)]
struct AddOfflineData {
    #[serde(default)]
    tasks: Vec<OpenListOfflineTask>,
}

#[derive(Debug, Deserialize)]
struct OpenListOfflineTask {
    #[serde(default)]
    id: String,
    #[serde(default)]
    name: String,
    #[serde(default)]
    state: i32,
    #[serde(default)]
    status: String,
    #[serde(default)]
    progress: f64,
    #[serde(default)]
    error: String,
    #[serde(default)]
    total_bytes: i64,
    #[serde(default)]
    creator: String,
}

impl From<OpenListOfflineTask> for OfflineDownloadTask {
    fn from(t: OpenListOfflineTask) -> Self {
        Self {
            id: t.id,
            name: t.name,
            state: t.state,
            status: t.status,
            progress: t.progress,
            error: t.error,
            total_bytes: t.total_bytes,
            creator: t.creator,
        }
    }
}

#[derive(Debug, Default)]
struct TokenState {
    token: Option<String>,
    epoch: u64,
    /// Short-circuits background requests after OpenList returns `code: 402` so
    /// concurrent probes never exhaust OpenList's IP brute-force `LoginCache`.
    needs_2fa: bool,
    /// Set once `/api/me` reports `otp: true` or a 2FA challenge/login occurred.
    account_has_2fa: bool,
    /// Set when an automatic TOTP login attempt was rejected with 2FA failure
    /// (e.g., mistyped secret or severe clock skew) so background probes stop
    /// hammering `/api/auth/login` and triggering IP lockouts.
    auto_totp_failed: bool,
}

/// OpenList native driver.
pub struct OpenListProvider {
    config: ServerConfig,
    base_url: String,
    root_prefix: String,
    http: reqwest::Client,
    token: RwLock<TokenState>,
    /// Optional Base32 / `otpauth://` TOTP secret hydrated from OS Keychain only.
    totp_secret: Option<String>,
    /// Cached `/api/me` effective account permissions.
    cached_permissions: RwLock<Option<AccountPermissions>>,
    /// Cached `/api/me` server-side `base_path` (normalized; empty string for `/`).
    cached_base_path: RwLock<Option<String>>,
    /// Singleflight mutex coalescing concurrent login / 401 refresh calls.
    auth_refresh_lock: Mutex<()>,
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

    fn anonymous(&self) -> bool {
        self.config.username.trim().is_empty()
    }

    fn endpoint(&self, path: &str) -> String {
        format!("{}{}", self.base_url, path)
    }

    /// Full URL for a possibly-relative `raw_url` returned by `/api/fs/get`.
    fn absolute_url(&self, raw: &str) -> String {
        if raw.starts_with("http://") || raw.starts_with("https://") {
            raw.to_string()
        } else if raw.starts_with('/') {
            format!("{}{}", self.base_url, raw)
        } else {
            format!("{}/{}", self.base_url, raw)
        }
    }

    /// Returns the cached token and its epoch, performing a singleflight login if empty.
    async fn ensure_token(&self) -> CoreResult<(Option<String>, u64)> {
        if self.anonymous() {
            return Ok((None, 0));
        }
        {
            let guard = self.token.read().await;
            if let Some(token) = guard.token.clone() {
                return Ok((Some(token), guard.epoch));
            }
            if guard.needs_2fa && (self.totp_secret.is_none() || guard.auto_totp_failed) {
                return Err(CoreError::TwoFactorRequired(
                    "2FA verification code required".to_string(),
                ));
            }
        }
        self.refresh_token_singleflight(None).await
    }

    /// Coalesces concurrent login / 401 refresh requests so at most one `/api/auth/login`
    /// executes at a time. Callers that observed an expired `failed_epoch` will reuse the
    /// fresh token immediately if another task already advanced the epoch while they waited.
    async fn refresh_token_singleflight(
        &self,
        failed_epoch: Option<u64>,
    ) -> CoreResult<(Option<String>, u64)> {
        if self.anonymous() {
            return Ok((None, 0));
        }
        let _refresh_guard = self.auth_refresh_lock.lock().await;
        {
            let mut guard = self.token.write().await;
            if let Some(token) = guard.token.clone() {
                let already_refreshed = match failed_epoch {
                    Some(bad) => guard.epoch != bad,
                    None => true,
                };
                if already_refreshed {
                    return Ok((Some(token), guard.epoch));
                }
            }
            if guard.needs_2fa && (self.totp_secret.is_none() || guard.auto_totp_failed) {
                return Err(CoreError::TwoFactorRequired(
                    "2FA verification code required".to_string(),
                ));
            }
            // If we already know this account uses 2FA (from `/api/me` or a prior
            // 2FA login) and no working automatic TOTP secret is configured, do not burn an
            // unauthenticated login attempt against OpenList's IP lockout counter.
            if failed_epoch.is_some()
                && guard.account_has_2fa
                && (self.totp_secret.is_none() || guard.auto_totp_failed)
            {
                guard.token = None;
                guard.needs_2fa = true;
                return Err(CoreError::TwoFactorRequired(
                    "session expired; 2FA verification code required".to_string(),
                ));
            }
        }
        let (token, epoch) = self.login_locked(None).await?;
        Ok((Some(token), epoch))
    }

    /// Performs `POST /api/auth/login` under `auth_refresh_lock` and advances the token epoch.
    async fn login_locked(&self, explicit_otp: Option<&str>) -> CoreResult<(String, u64)> {
        let otp_code = explicit_otp
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string)
            .or_else(|| {
                self.totp_secret
                    .as_deref()
                    .and_then(crate::crypto::generate_current_totp_code)
            });
        let used_auto_totp = explicit_otp
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .is_none()
            && otp_code.is_some();
        let had_otp = otp_code.is_some();
        let body = match otp_code {
            Some(code) => serde_json::json!({
                "username": self.config.username,
                "password": self.config.password,
                "otp_code": code,
            }),
            None => serde_json::json!({
                "username": self.config.username,
                "password": self.config.password,
            }),
        };
        let resp = self
            .http
            .post(self.endpoint("/api/auth/login"))
            .json(&body)
            .send()
            .await?;
        let parsed: ApiResp<LoginData> = decode_api_response(resp, "/api/auth/login").await?;
        let token = match (parsed.code, parsed.data) {
            (200, Some(data)) if !data.token.is_empty() => data.token,
            (code, _) => {
                let err = map_code(code, &parsed.message, "/api/auth/login");
                if matches!(err, CoreError::TwoFactorRequired(_)) {
                    let mut guard = self.token.write().await;
                    guard.token = None;
                    guard.needs_2fa = true;
                    guard.account_has_2fa = true;
                    if used_auto_totp {
                        guard.auto_totp_failed = true;
                    }
                }
                return Err(err);
            }
        };
        let mut guard = self.token.write().await;
        guard.epoch = guard.epoch.wrapping_add(1);
        guard.token = Some(token.clone());
        guard.needs_2fa = false;
        guard.auto_totp_failed = false;
        if had_otp {
            guard.account_has_2fa = true;
        }
        Ok((token, guard.epoch))
    }

    /// Performs a fresh login (used by `test_connection`).
    async fn login(&self) -> CoreResult<String> {
        let _refresh_guard = self.auth_refresh_lock.lock().await;
        let (token, _) = self.login_locked(None).await?;
        Ok(token)
    }

    /// Performs a fresh login with an explicit 6-digit OTP code.
    pub async fn login_with_otp(&self, otp_code: &str) -> CoreResult<String> {
        let trimmed = otp_code.trim();
        if trimmed.is_empty() {
            return Err(CoreError::TwoFactorRequired(
                "2FA verification code must not be empty".to_string(),
            ));
        }
        let _refresh_guard = self.auth_refresh_lock.lock().await;
        let (token, _) = self.login_locked(Some(trimmed)).await?;
        Ok(token)
    }

    /// Executes one authenticated OpenList call with singleflight 401 token refresh retry.
    async fn with_auth_retry<T, F, Fut>(&self, mut op: F) -> CoreResult<T>
    where
        F: FnMut(Option<String>) -> Fut,
        Fut: std::future::Future<Output = CoreResult<T>>,
    {
        let (token, epoch) = self.ensure_token().await?;
        match op(token).await {
            Err(CoreError::Auth(_)) if !self.anonymous() => {
                let (fresh, _) = self.refresh_token_singleflight(Some(epoch)).await?;
                op(fresh).await
            }
            other => other,
        }
    }

    async fn send_api<T: for<'de> Deserialize<'de>>(
        &self,
        req: reqwest::RequestBuilder,
        token: Option<String>,
        error_path: &str,
    ) -> CoreResult<Option<T>> {
        let req = match token {
            Some(tok) => req.header(reqwest::header::AUTHORIZATION, tok),
            None => req,
        };
        let resp = req.send().await?;
        let parsed: ApiResp<T> = decode_api_response(resp, error_path).await?;
        match parsed.code {
            200 => Ok(parsed.data),
            code => Err(map_code(code, &parsed.message, error_path)),
        }
    }

    /// Sends one authenticated HTTP GET and decodes the `data` envelope.
    pub(crate) async fn get_json<T: for<'de> Deserialize<'de>>(&self, path: &str) -> CoreResult<T> {
        self.with_auth_retry(|token| async move {
            self.send_api::<T>(self.http.get(self.endpoint(path)), token, path)
                .await?
                .ok_or_else(|| CoreError::Upstream {
                    status: 200,
                    message: format!("{path}: empty data payload"),
                })
        })
        .await
    }

    /// Sends an authenticated HTTP GET whose `data` payload may legitimately be JSON `null`.
    async fn get_json_opt<T: for<'de> Deserialize<'de>>(
        &self,
        path: &str,
    ) -> CoreResult<Option<T>> {
        self.with_auth_retry(|token| async move {
            self.send_api::<T>(self.http.get(self.endpoint(path)), token, path)
                .await
        })
        .await
    }

    /// Sends an authenticated POST without body (e.g. task cancel/delete/retry with query params).
    async fn post_query_mutation(&self, path_and_query: &str) -> CoreResult<()> {
        self.with_auth_retry(|token| async move {
            let _ = self
                .send_api::<serde_json::Value>(
                    self.http.post(self.endpoint(path_and_query)),
                    token,
                    path_and_query,
                )
                .await?;
            Ok(())
        })
        .await
    }

    /// Sends one authenticated JSON POST and decodes the `data` envelope.
    async fn post<T: for<'de> Deserialize<'de>>(
        &self,
        path: &str,
        body: serde_json::Value,
        password_path: &str,
    ) -> CoreResult<T> {
        let body_ref = &body;
        self.with_auth_retry(|token| async move {
            self.send_api::<T>(
                self.http.post(self.endpoint(path)).json(body_ref),
                token,
                password_path,
            )
            .await?
            .ok_or_else(|| CoreError::Upstream {
                status: 200,
                message: format!("{path}: empty data payload"),
            })
        })
        .await
    }

    /// Sends an authenticated JSON POST whose success payload is `data: null`.
    async fn post_mutation(
        &self,
        path: &str,
        body: serde_json::Value,
        password_path: &str,
    ) -> CoreResult<()> {
        let body_ref = &body;
        self.with_auth_retry(|token| async move {
            let _ = self
                .send_api::<serde_json::Value>(
                    self.http.post(self.endpoint(path)).json(body_ref),
                    token,
                    password_path,
                )
                .await?;
            Ok(())
        })
        .await
    }

    /// Normalizes a server-side `base_path` from `/api/me` into a prefix suitable
    /// for boundary-safe stripping (`""` for root `/`, otherwise `"/scope"`).
    fn normalize_server_base_path(raw: &str) -> String {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            return String::new();
        }
        let normalized = normalize_virtual_path(trimmed);
        if normalized == "/" {
            String::new()
        } else {
            normalized
        }
    }

    /// Strips a directory prefix only on an exact path-segment boundary so
    /// `/share` never corrupts `/share2/foo`.
    fn strip_prefix_boundary(path: &str, prefix: &str) -> String {
        if prefix.is_empty() {
            return path.to_string();
        }
        if path == prefix {
            return "/".to_string();
        }
        match path.strip_prefix(prefix) {
            Some(rest) if rest.starts_with('/') => rest.to_string(),
            _ => path.to_string(),
        }
    }

    /// Fetches and caches `/api/me` account permissions + server-side `base_path`.
    async fn fetch_and_cache_me(&self) -> CoreResult<(AccountPermissions, String)> {
        let me = self.get_json::<MeData>("/api/me").await?;
        if me.otp {
            self.token.write().await.account_has_2fa = true;
        }
        let resolved = AccountPermissions::from_openlist_mask(me.role, me.permission);
        let base_path = Self::normalize_server_base_path(&me.base_path);
        *self.cached_permissions.write().await = Some(resolved.clone());
        *self.cached_base_path.write().await = Some(base_path.clone());
        Ok((resolved, base_path))
    }

    async fn user_base_path(&self) -> String {
        if let Some(cached) = self.cached_base_path.read().await.clone() {
            return cached;
        }
        match self.fetch_and_cache_me().await {
            Ok((_, base_path)) => base_path,
            Err(_) => String::new(),
        }
    }

    fn root_prefix(&self) -> &str {
        &self.root_prefix
    }

    /// Maps a virtual path into the path the server expects (root_path applied).
    fn remote_path(&self, path: &str) -> String {
        let normalized = normalize_virtual_path(path);
        let prefix = self.root_prefix();
        if prefix.is_empty() {
            normalized
        } else if normalized == "/" {
            prefix.to_string()
        } else {
            format!("{prefix}{normalized}")
        }
    }

    /// Maps a server path back into Orbis virtual space.
    fn virtual_path(&self, remote: &str) -> String {
        let remote = normalize_virtual_path(remote);
        let prefix = self.root_prefix();
        if prefix.is_empty() {
            return remote;
        }
        if remote == prefix {
            return "/".to_string();
        }
        match remote.strip_prefix(prefix) {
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

/// Decodes an OpenList JSON envelope safely, turning HTML reverse-proxy error pages
/// (Nginx 502/504, Cloudflare 520-526, wrong path 404) into clear [`CoreError::Upstream`]
/// errors instead of opaque JSON syntax failures.
async fn decode_api_response<T: for<'de> Deserialize<'de>>(
    resp: reqwest::Response,
    path: &str,
) -> CoreResult<ApiResp<T>> {
    let status = resp.status().as_u16();
    if status == 429 {
        return Err(CoreError::RateLimited {
            retry_after_secs: retry_after_secs(&resp),
        });
    }
    let body = resp
        .text()
        .await
        .map_err(|e| CoreError::Network(format!("failed reading response body for {path}: {e}")))?;
    match serde_json::from_str::<ApiResp<T>>(&body) {
        Ok(parsed) => Ok(parsed),
        Err(err) => {
            if !(200..300).contains(&status) {
                let snippet: String = body.trim().chars().take(160).collect();
                return Err(CoreError::Upstream {
                    status,
                    message: if snippet.is_empty() {
                        format!("HTTP {status} from upstream")
                    } else {
                        format!("HTTP {status}: {snippet}")
                    },
                });
            }
            Err(CoreError::Upstream {
                status,
                message: format!("invalid JSON from OpenList ({path}): {err}"),
            })
        }
    }
}

/// Parses `Retry-After` (seconds form) into `Option<i64>`.
fn retry_after_secs(resp: &reqwest::Response) -> Option<i64> {
    resp.headers()
        .get(reqwest::header::RETRY_AFTER)
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.trim().parse::<i64>().ok())
}

/// Maps an OpenList business `code` into a [`CoreError`].
fn map_code(code: i32, message: &str, path: &str) -> CoreError {
    let lower = message.to_ascii_lowercase();
    match code {
        402 => CoreError::TwoFactorRequired(message.to_string()),
        400 if path == "/api/auth/login" && (lower.contains("2fa") || lower.contains("otp")) => {
            CoreError::TwoFactorRequired(message.to_string())
        }
        401 => CoreError::Auth(message.to_string()),
        403 if lower.contains("password") => CoreError::PasswordRequired(path.to_string()),
        403 if lower.contains("exist") => CoreError::Conflict(message.to_string()),
        403 => CoreError::PermissionDenied(message.to_string()),
        404 => CoreError::NotFound(path.to_string()),
        // OpenList often returns business code 500 with "object not found" /
        // "no such file" when listing or stat-ing a missing/stale path.
        500 if lower.contains("object not found")
            || lower.contains("no such file")
            || lower.contains("not found") =>
        {
            CoreError::NotFound(path.to_string())
        }
        other => CoreError::Upstream {
            status: u16::try_from(other).unwrap_or(500),
            message: message.to_string(),
        },
    }
}

/// Parses OpenList `modified` timestamps (RFC3339 or `YYYY-MM-DD HH:MM:SS`).
fn parse_unix_seconds(raw: &str) -> i64 {
    let raw = raw.trim();
    if raw.is_empty() {
        return 0;
    }
    if let Ok(dt) = chrono::DateTime::parse_from_rfc3339(raw) {
        return dt.timestamp();
    }
    if let Ok(dt) = chrono::NaiveDateTime::parse_from_str(raw, "%Y-%m-%d %H:%M:%S") {
        return dt.and_utc().timestamp();
    }
    if let Ok(dt) = chrono::NaiveDateTime::parse_from_str(raw, "%Y-%m-%dT%H:%M:%S") {
        return dt.and_utc().timestamp();
    }
    0
}

/// Normalizes OpenList `mount_details` into [`StorageSpaceInfo`].
fn mount_details_to_space(d: MountDetails) -> Option<StorageSpaceInfo> {
    if d.total_space <= 0 {
        return None;
    }
    let free = if d.free_space > 0 {
        d.free_space.min(d.total_space)
    } else if d.used_space >= 0 {
        d.total_space.saturating_sub(d.used_space).max(0)
    } else {
        0
    };
    let used = if d.used_space > 0 {
        d.used_space.min(d.total_space)
    } else {
        d.total_space.saturating_sub(free).max(0)
    };
    Some(StorageSpaceInfo {
        total_bytes: d.total_space,
        used_bytes: used,
        free_bytes: free,
        is_aggregated: false,
        mount_count: 1,
    })
}

/// Normalizes the `header` field of `/api/fs/get` into `Vec<HeaderPair>`.
fn header_pairs(value: Option<serde_json::Value>) -> Vec<HeaderPair> {
    let Some(value) = value else {
        return Vec::new();
    };
    let object: Option<serde_json::Map<String, serde_json::Value>> = match value {
        serde_json::Value::Object(map) => Some(map),
        serde_json::Value::String(raw) => serde_json::from_str::<serde_json::Value>(&raw)
            .ok()
            .and_then(|parsed| parsed.as_object().cloned()),
        _ => None,
    };
    let Some(map) = object else {
        return Vec::new();
    };
    map.into_iter()
        .filter_map(|(name, value)| {
            let value = match value {
                serde_json::Value::String(s) => s,
                other => other.to_string(),
            };
            if name.trim().is_empty() {
                None
            } else {
                Some(HeaderPair { name, value })
            }
        })
        .collect()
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
        match self.fetch_and_cache_me().await {
            Ok((resolved, _)) => Ok(resolved),
            Err(CoreError::TwoFactorRequired(_)) => Ok(AccountPermissions::read_only()),
            // Do NOT cache transient/pre-hydration failures as full write permissions;
            // subsequent calls after secret hydration or reconnect will probe cleanly.
            Err(_) => Ok(AccountPermissions::full_no_offline()),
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
        // OpenList only attaches `mount_details` for authenticated non-guest accounts.
        if self.anonymous() {
            return Ok(None);
        }
        {
            let guard = self.token.read().await;
            if guard.needs_2fa && self.totp_secret.is_none() {
                return Ok(None);
            }
        }
        let target = normalize_virtual_path(path);
        let remote = self.remote_path(&target);

        // 1. Check whether `target` itself sits on a storage mount reporting `mount_details`.
        let get_body = serde_json::json!({
            "path": remote,
            "password": "",
        });
        if let Ok(data) = self
            .post::<FsGetData>("/api/fs/get", get_body, &target)
            .await
        {
            if let Some(space) = data.mount_details.and_then(mount_details_to_space) {
                return Ok(Some(space));
            }
        }

        // 2. Otherwise inspect immediate mounted children under `target` (the standard
        //    multi-mount OpenList root `/` layout) and aggregate distinct volumes.
        let list_body = serde_json::json!({
            "path": remote,
            "password": "",
            "page": 1,
            "per_page": 0,
            "refresh": false,
        });
        let Ok(list_data) = self
            .post::<FsListData>("/api/fs/list", list_body, &target)
            .await
        else {
            return Ok(None);
        };
        let items = list_data.content.unwrap_or_default();
        let mut seen_volumes = std::collections::HashSet::<(i64, i64)>::new();
        let mut total_bytes: i64 = 0;
        let mut used_bytes: i64 = 0;
        let mut free_bytes: i64 = 0;
        let mut mount_count: i32 = 0;
        for item in items {
            let Some(details) = item.mount_details else {
                continue;
            };
            let Some(space) = mount_details_to_space(details) else {
                continue;
            };
            // Deduplicate identical `(total_bytes, free_bytes)` pairs so multiple local
            // directories mounted from the same NAS partition are not double-counted.
            if !seen_volumes.insert((space.total_bytes, space.free_bytes)) {
                continue;
            }
            total_bytes = total_bytes.saturating_add(space.total_bytes);
            used_bytes = used_bytes.saturating_add(space.used_bytes);
            free_bytes = free_bytes.saturating_add(space.free_bytes);
            mount_count += 1;
        }
        if mount_count == 0 || total_bytes <= 0 {
            return Ok(None);
        }
        Ok(Some(StorageSpaceInfo {
            total_bytes,
            used_bytes,
            free_bytes,
            is_aggregated: mount_count > 1,
            mount_count,
        }))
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
            entries.len() as i64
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
        let remote = self.remote_path(dir_path);
        let body = serde_json::json!({ "dir": remote, "names": names });
        self.post_mutation("/api/fs/remove", body, dir_path).await
    }

    async fn copy_items(&self, src_dir: &str, dst_dir: &str, names: &[String]) -> CoreResult<()> {
        if names.is_empty() {
            return Ok(());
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
        let src_norm = normalize_virtual_path(src_dir);
        let dst_norm = normalize_virtual_path(dst_dir);
        let src_full = join_virtual_path(&src_norm, src_name);
        let dst_full = join_virtual_path(&dst_norm, dst_name);
        if src_full == dst_full {
            return Ok(());
        }
        if src_name == dst_name {
            if overwrite {
                let _ = self.delete(&dst_norm, &[dst_name.to_string()]).await;
            }
            return self
                .copy_items(&src_norm, &dst_norm, &[src_name.to_string()])
                .await;
        }
        // OpenList `/api/fs/copy` cannot rename inline: stage via an ephemeral
        // sibling folder inside `dst_dir` so the transfer stays 100% server-side.
        let staging_name = format!(
            ".orbis_tmp_{}",
            &uuid::Uuid::new_v4().simple().to_string()[..10]
        );
        let staging_dir = join_virtual_path(&dst_norm, &staging_name);
        self.mkdir(&staging_dir).await?;
        let res = async {
            self.copy_items(&src_norm, &staging_dir, &[src_name.to_string()])
                .await?;
            let staged_item = join_virtual_path(&staging_dir, src_name);
            self.rename(&staged_item, dst_name).await?;
            if overwrite {
                let _ = self.delete(&dst_norm, &[dst_name.to_string()]).await;
            }
            self.move_items(&staging_dir, &dst_norm, &[dst_name.to_string()])
                .await
        }
        .await;
        let _ = self.delete(&dst_norm, &[staging_name]).await;
        res
    }

    async fn move_item_resolved(
        &self,
        src_dir: &str,
        dst_dir: &str,
        src_name: &str,
        dst_name: &str,
        overwrite: bool,
    ) -> CoreResult<()> {
        let src_norm = normalize_virtual_path(src_dir);
        let dst_norm = normalize_virtual_path(dst_dir);
        let src_full = join_virtual_path(&src_norm, src_name);
        let dst_full = join_virtual_path(&dst_norm, dst_name);
        if src_full == dst_full {
            return Ok(());
        }
        if src_name == dst_name {
            if overwrite {
                let _ = self.delete(&dst_norm, &[dst_name.to_string()]).await;
            }
            return self
                .move_items(&src_norm, &dst_norm, &[src_name.to_string()])
                .await;
        }
        if src_norm == dst_norm {
            if overwrite {
                let _ = self.delete(&dst_norm, &[dst_name.to_string()]).await;
            }
            return self.rename(&src_full, dst_name).await;
        }
        // Prefer renaming in-place before moving when `dst_name` is unused in `src_dir`;
        // otherwise stage via an ephemeral folder inside `dst_dir`.
        if self
            .stat(&join_virtual_path(&src_norm, dst_name), None)
            .await
            .is_err()
        {
            self.rename(&src_full, dst_name).await?;
            if overwrite {
                let _ = self.delete(&dst_norm, &[dst_name.to_string()]).await;
            }
            if let Err(err) = self
                .move_items(&src_norm, &dst_norm, &[dst_name.to_string()])
                .await
            {
                let _ = self
                    .rename(&join_virtual_path(&src_norm, dst_name), src_name)
                    .await;
                return Err(err);
            }
            return Ok(());
        }
        let staging_name = format!(
            ".orbis_tmp_{}",
            &uuid::Uuid::new_v4().simple().to_string()[..10]
        );
        let staging_dir = join_virtual_path(&dst_norm, &staging_name);
        self.mkdir(&staging_dir).await?;
        let mut moved_to_staging = false;
        let mut renamed_in_staging = false;
        let res = async {
            self.move_items(&src_norm, &staging_dir, &[src_name.to_string()])
                .await?;
            moved_to_staging = true;
            let staged_item = join_virtual_path(&staging_dir, src_name);
            self.rename(&staged_item, dst_name).await?;
            renamed_in_staging = true;
            if overwrite {
                let _ = self.delete(&dst_norm, &[dst_name.to_string()]).await;
            }
            self.move_items(&staging_dir, &dst_norm, &[dst_name.to_string()])
                .await
        }
        .await;
        match res {
            Ok(()) => {
                let _ = self.delete(&dst_norm, &[staging_name]).await;
                Ok(())
            }
            Err(err) => {
                if !moved_to_staging {
                    // Guard against ambiguous network timeouts where the server
                    // actually moved the file into `staging_dir` before dropping
                    // the response: only remove `staging_name` if a fresh listing
                    // confirms it is genuinely empty.
                    let confirmed_empty = self
                        .list_dir(&staging_dir, 1, 1, true, None)
                        .await
                        .is_ok_and(|page| page.entries.is_empty());
                    if confirmed_empty {
                        let _ = self.delete(&dst_norm, &[staging_name]).await;
                        return Err(err);
                    }
                    return Err(CoreError::Io(format!(
                        "{err} (staging directory '{staging_dir}' was preserved because its state could not be confirmed empty)"
                    )));
                }
                // Roll back the staged source item before ever deleting `staging_name`.
                // Never delete a non-empty staging directory containing the user's only copy!
                let mut rollback_ok = true;
                if renamed_in_staging {
                    let staged_renamed = join_virtual_path(&staging_dir, dst_name);
                    if self.rename(&staged_renamed, src_name).await.is_err() {
                        rollback_ok = false;
                    }
                }
                if rollback_ok
                    && self
                        .move_items(&staging_dir, &src_norm, &[src_name.to_string()])
                        .await
                        .is_err()
                {
                    rollback_ok = false;
                }
                if rollback_ok {
                    let _ = self.delete(&dst_norm, &[staging_name]).await;
                    Err(err)
                } else {
                    Err(CoreError::Io(format!(
                        "{err} (source file was preserved in staging directory '{staging_dir}' to prevent data loss)"
                    )))
                }
            }
        }
    }

    async fn search(
        &self,
        parent: &str,
        keyword: &str,
        page: i32,
        per_page: i32,
    ) -> CoreResult<DirPage> {
        let remote = self.remote_path(parent);
        let body = serde_json::json!({
            "parent": remote,
            "keywords": keyword,
            "scope": 0,
            "page": page.max(1),
            "per_page": per_page.max(1),
            "password": "",
        });
        let data: FsSearchData = self.post("/api/fs/search", body, parent).await?;
        // OpenList `/api/fs/search` returns `item.parent` prefixed with the account's
        // server-side `base_path` (e.g. `/分享/电影/1917`), whereas `/api/fs/get` and
        // `/api/fs/list` expect paths relative to `base_path`. Strip `user_base_path`
        // before applying client `root_prefix` stripping so search hits never 404.
        let user_base = self.user_base_path().await;
        let items = data.content.unwrap_or_default();
        let entries: Vec<FileEntry> = items
            .iter()
            .map(|item| {
                let normalized_parent = normalize_virtual_path(&item.parent);
                let scoped_parent = Self::strip_prefix_boundary(&normalized_parent, &user_base);
                let parent_virtual = self.virtual_path(&scoped_parent);
                let path = join_virtual_path(&parent_virtual, &item.name);
                FileEntry {
                    name: item.name.clone(),
                    path,
                    is_dir: item.is_dir,
                    size: item.size,
                    modified_at: 0,
                    file_type: infer_file_type(&item.name, item.is_dir),
                    thumb_url: None,
                    etag: None,
                    sign: None,
                }
            })
            .collect();
        let total = if data.total > 0 {
            data.total
        } else {
            entries.len() as i64
        };
        let has_more = per_page > 0 && i64::from(page.max(1)) * i64::from(per_page) < total;
        Ok(DirPage {
            path: normalize_virtual_path(parent),
            entries,
            total,
            page: page.max(1),
            per_page,
            has_more,
            from_cache: false,
        })
    }

    async fn upload_stream(
        &self,
        remote_path: &str,
        body: reqwest::Body,
        content_length: u64,
    ) -> CoreResult<()> {
        let (token, token_epoch) = self.ensure_token().await?;
        let remote = self.remote_path(remote_path);
        const FILE_PATH_ENCODE_SET: &percent_encoding::AsciiSet = &percent_encoding::CONTROLS
            .add(b' ')
            .add(b'"')
            .add(b'#')
            .add(b'%')
            .add(b'<')
            .add(b'>')
            .add(b'?')
            .add(b'`')
            .add(b'{')
            .add(b'}')
            .add(b'+');
        let encoded_path =
            percent_encoding::utf8_percent_encode(&remote, FILE_PATH_ENCODE_SET).to_string();
        let mut req = self
            .http
            .put(self.endpoint("/api/fs/put"))
            .header("File-Path", encoded_path)
            .header("As-Task", "false")
            .header(reqwest::header::CONTENT_LENGTH, content_length)
            .header(reqwest::header::CONTENT_TYPE, "application/octet-stream")
            .body(body);
        if let Some(token) = token {
            req = req.header(reqwest::header::AUTHORIZATION, token);
        }
        let resp = req.send().await?;
        let status = resp.status().as_u16();
        if status == 401 {
            let mut guard = self.token.write().await;
            if guard.epoch == token_epoch {
                guard.token = None;
            }
            return Err(CoreError::Auth(
                "OpenList upload session expired (HTTP 401)".to_string(),
            ));
        }
        if status == 429 {
            return Err(CoreError::RateLimited {
                retry_after_secs: retry_after_secs(&resp),
            });
        }
        if status == 413 {
            return Err(CoreError::Upstream {
                status: 413,
                message: "upload rejected (413 Payload Too Large — check Nginx client_max_body_size or Cloudflare 100MB limit)".to_string(),
            });
        }
        if status == 524 {
            return Err(CoreError::Upstream {
                status: 524,
                message: "upload timed out at reverse proxy (524 Cloudflare proxy timeout)"
                    .to_string(),
            });
        }
        if !(200..300).contains(&status) {
            return Err(CoreError::Upstream {
                status,
                message: format!("OpenList upload failed with HTTP {status}"),
            });
        }
        let parsed: ApiResp<serde_json::Value> = decode_api_response(resp, remote_path).await?;
        if parsed.code == 200 {
            return Ok(());
        }
        if parsed.code == 401 {
            let mut guard = self.token.write().await;
            if guard.epoch == token_epoch {
                guard.token = None;
            }
        }
        Err(map_code(parsed.code, &parsed.message, remote_path))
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
        let tools = self
            .get_json_opt::<Vec<String>>("/api/public/offline_download_tools")
            .await?;
        Ok(tools.unwrap_or_default())
    }

    async fn add_offline_download(
        &self,
        path: &str,
        urls: &[String],
        tool: &str,
        delete_policy: &str,
    ) -> CoreResult<Vec<OfflineDownloadTask>> {
        if urls.is_empty() {
            return Err(CoreError::InvalidArgument(
                "at least one URL is required".to_string(),
            ));
        }
        let remote = self.remote_path(path);
        let policy = if delete_policy.trim().is_empty() {
            "delete_on_upload_succeed"
        } else {
            delete_policy.trim()
        };
        let body = serde_json::json!({
            "path": remote,
            "urls": urls,
            "tool": tool,
            "delete_policy": policy,
        });
        let data: AddOfflineData = self
            .post("/api/fs/add_offline_download", body, path)
            .await?;
        Ok(data
            .tasks
            .into_iter()
            .map(OfflineDownloadTask::from)
            .collect())
    }

    async fn list_offline_tasks(&self) -> CoreResult<Vec<OfflineDownloadTask>> {
        let (undone, done) = tokio::try_join!(
            self.get_json_opt::<Vec<OpenListOfflineTask>>("/api/task/offline_download/undone"),
            self.get_json_opt::<Vec<OpenListOfflineTask>>("/api/task/offline_download/done"),
        )?;
        let mut all: Vec<OfflineDownloadTask> = undone
            .unwrap_or_default()
            .into_iter()
            .map(OfflineDownloadTask::from)
            .collect();
        all.extend(
            done.unwrap_or_default()
                .into_iter()
                .map(OfflineDownloadTask::from),
        );
        Ok(all)
    }

    async fn cancel_offline_task(&self, tid: &str) -> CoreResult<()> {
        let encoded =
            percent_encoding::utf8_percent_encode(tid, percent_encoding::NON_ALPHANUMERIC);
        self.post_query_mutation(&format!("/api/task/offline_download/cancel?tid={encoded}"))
            .await
    }

    async fn delete_offline_task(&self, tid: &str) -> CoreResult<()> {
        let encoded =
            percent_encoding::utf8_percent_encode(tid, percent_encoding::NON_ALPHANUMERIC);
        self.post_query_mutation(&format!("/api/task/offline_download/delete?tid={encoded}"))
            .await
    }

    async fn retry_offline_task(&self, tid: &str) -> CoreResult<()> {
        let encoded =
            percent_encoding::utf8_percent_encode(tid, percent_encoding::NON_ALPHANUMERIC);
        self.post_query_mutation(&format!("/api/task/offline_download/retry?tid={encoded}"))
            .await
    }

    async fn clear_done_offline_tasks(&self) -> CoreResult<()> {
        self.post_query_mutation("/api/task/offline_download/clear_done")
            .await
    }
}
