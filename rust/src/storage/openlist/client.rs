//! OpenList wire envelopes, bounded JSON decoding, header sanitization, and HTTP helpers.

use serde::Deserialize;

use super::OpenListProvider;
use crate::error::{CoreError, CoreResult};
use crate::models::{HeaderPair, StorageSpaceInfo};
use crate::storage::{parse_retry_after, read_bounded_text, MAX_API_RESPONSE_BYTES};

/// OpenList wraps every payload in this envelope.
#[derive(Debug, Deserialize)]
pub(super) struct ApiResp<T> {
    pub(super) code: i32,
    #[serde(default)]
    pub(super) message: String,
    pub(super) data: Option<T>,
}

#[derive(Debug, Deserialize)]
pub(super) struct LoginData {
    #[serde(default)]
    pub(super) token: String,
}

#[derive(Debug, Deserialize)]
pub(super) struct FsListData {
    #[serde(default)]
    pub(super) content: Option<Vec<OpenListItem>>,
    #[serde(default)]
    pub(super) total: i64,
}

#[derive(Debug, Clone, Deserialize)]
pub(super) struct MountDetails {
    #[serde(default)]
    pub(super) total_space: i64,
    #[serde(default)]
    pub(super) used_space: i64,
    #[serde(default)]
    pub(super) free_space: i64,
}

#[derive(Debug, Deserialize)]
pub(super) struct OpenListItem {
    #[serde(default)]
    pub(super) name: String,
    #[serde(default)]
    pub(super) size: i64,
    #[serde(default)]
    pub(super) is_dir: bool,
    #[serde(default)]
    pub(super) modified: String,
    #[serde(default)]
    pub(super) sign: Option<String>,
    #[serde(default)]
    pub(super) thumb: Option<String>,
    #[serde(default)]
    pub(super) mount_details: Option<MountDetails>,
}

#[derive(Debug, Deserialize)]
pub(super) struct FsGetData {
    #[serde(default)]
    pub(super) name: String,
    #[serde(default)]
    pub(super) size: i64,
    #[serde(default)]
    pub(super) is_dir: bool,
    #[serde(default)]
    pub(super) modified: String,
    #[serde(default)]
    pub(super) raw_url: Option<String>,
    #[serde(default)]
    pub(super) sign: Option<String>,
    #[serde(default)]
    pub(super) thumb: Option<String>,
    #[serde(default)]
    pub(super) header: Option<serde_json::Value>,
    #[serde(default)]
    pub(super) mount_details: Option<MountDetails>,
}

#[derive(Debug, Deserialize)]
pub(super) struct FsSearchData {
    #[serde(default)]
    pub(super) content: Option<Vec<SearchItem>>,
    #[serde(default)]
    pub(super) total: i64,
}

#[derive(Debug, Deserialize)]
pub(super) struct SearchItem {
    #[serde(default)]
    pub(super) parent: String,
    #[serde(default)]
    pub(super) name: String,
    #[serde(default)]
    pub(super) is_dir: bool,
    #[serde(default)]
    pub(super) size: i64,
}

#[derive(Debug, Deserialize)]
pub(super) struct MeData {
    #[serde(default)]
    pub(super) role: i32,
    #[serde(default)]
    pub(super) permission: i64,
    #[serde(default)]
    pub(super) base_path: String,
    #[serde(default)]
    pub(super) otp: bool,
}

impl OpenListProvider {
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

    pub(super) async fn get_json_opt<T: for<'de> Deserialize<'de>>(
        &self,
        path: &str,
    ) -> CoreResult<Option<T>> {
        self.with_auth_retry(|token| async move {
            self.send_api::<T>(self.http.get(self.endpoint(path)), token, path)
                .await
        })
        .await
    }

    pub(super) async fn post_query_mutation(&self, path_and_query: &str) -> CoreResult<()> {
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

    pub(super) async fn post<T: for<'de> Deserialize<'de>>(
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

    pub(super) async fn post_mutation(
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
}

/// Decodes an OpenList JSON envelope safely with a 16 MiB body cap.
pub(super) async fn decode_api_response<T: for<'de> Deserialize<'de>>(
    resp: reqwest::Response,
    path: &str,
) -> CoreResult<ApiResp<T>> {
    let status = resp.status().as_u16();
    if status == 429 {
        return Err(CoreError::RateLimited {
            retry_after_secs: parse_retry_after(&resp),
        });
    }
    let body = read_bounded_text(resp, MAX_API_RESPONSE_BYTES).await?;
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

/// Maps an OpenList business `code` into a [`CoreError`].
pub(super) fn map_code(code: i32, message: &str, path: &str) -> CoreError {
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
pub(super) fn parse_unix_seconds(raw: &str) -> i64 {
    let raw = raw.trim();
    if raw.is_empty() {
        return 0;
    }
    if let Ok(ts) = raw.parse::<jiff::Timestamp>() {
        return ts.as_second();
    }
    if let Ok(dt) = jiff::civil::DateTime::strptime("%Y-%m-%d %H:%M:%S", raw) {
        return jiff::tz::Offset::UTC
            .to_timestamp(dt)
            .map_or(0, jiff::Timestamp::as_second);
    }
    if let Ok(dt) = jiff::civil::DateTime::strptime("%Y-%m-%dT%H:%M:%S", raw) {
        return jiff::tz::Offset::UTC
            .to_timestamp(dt)
            .map_or(0, jiff::Timestamp::as_second);
    }
    0
}

/// Normalizes OpenList `mount_details` into [`StorageSpaceInfo`].
pub(super) fn mount_details_to_space(d: MountDetails) -> Option<StorageSpaceInfo> {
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

/// Normalizes the `header` field of `/api/fs/get` into `Vec<HeaderPair>`,
/// stripping unsafe hop-by-hop and request-smuggling headers.
pub(super) fn header_pairs(value: Option<serde_json::Value>) -> Vec<HeaderPair> {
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
            let trimmed = name.trim();
            if trimmed.is_empty()
                || crate::proxy::http_client::is_forbidden_upstream_header(trimmed)
            {
                return None;
            }
            let value = match value {
                serde_json::Value::String(s) => s,
                other => other.to_string(),
            };
            Some(HeaderPair { name, value })
        })
        .collect()
}
