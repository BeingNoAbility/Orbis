//! OpenList authentication, singleflight 401 refresh, TOTP 2FA, and `/api/me` caching.

use super::client::{decode_api_response, map_code, ApiResp, LoginData, MeData};
use super::OpenListProvider;
use crate::error::{CoreError, CoreResult};
use crate::models::{normalize_virtual_path, AccountPermissions};

#[derive(Debug, Default)]
pub(super) struct TokenState {
    pub(super) token: Option<String>,
    pub(super) epoch: u64,
    /// Short-circuits background requests after OpenList returns `code: 402` so
    /// concurrent probes never exhaust OpenList's IP brute-force `LoginCache`.
    pub(super) needs_2fa: bool,
    /// Set once `/api/me` reports `otp: true` or a 2FA challenge/login occurred.
    pub(super) account_has_2fa: bool,
    /// Set when an automatic TOTP login attempt was rejected with 2FA failure.
    pub(super) auto_totp_failed: bool,
}

impl OpenListProvider {
    /// Returns the cached token and its epoch, performing a singleflight login if empty.
    pub(super) async fn ensure_token(&self) -> CoreResult<(Option<String>, u64)> {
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
    /// executes at a time.
    pub(super) async fn refresh_token_singleflight(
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
    pub(super) async fn login(&self) -> CoreResult<String> {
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
    pub(super) async fn with_auth_retry<T, F, Fut>(&self, mut op: F) -> CoreResult<T>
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

    /// Fetches and caches `/api/me` account permissions + server-side `base_path`.
    pub(super) async fn fetch_and_cache_me(&self) -> CoreResult<(AccountPermissions, String)> {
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

    pub(super) async fn user_base_path(&self) -> String {
        if let Some(cached) = self.cached_base_path.read().await.clone() {
            return cached;
        }
        match self.fetch_and_cache_me().await {
            Ok((_, base_path)) => base_path,
            Err(_) => String::new(),
        }
    }
}
