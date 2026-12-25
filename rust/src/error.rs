use serde::{Deserialize, Serialize};
use thiserror::Error;

/// Typed error code exposed across the FFI boundary (pure Dart enum, zero `freezed` required).
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum CoreErrorCode {
    Network,
    Auth,
    TwoFactorRequired,
    PermissionDenied,
    Conflict,
    PasswordRequired,
    NotFound,
    RateLimited,
    Upstream,
    Unsupported,
    Database,
    Io,
    InvalidArgument,
    Cancelled,
}

impl CoreErrorCode {
    /// Stable lowercase database representation for persisted transfer error codes.
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Network => "network",
            Self::Auth => "auth",
            Self::TwoFactorRequired => "two_factor_required",
            Self::PermissionDenied => "permission_denied",
            Self::Conflict => "conflict",
            Self::PasswordRequired => "password_required",
            Self::NotFound => "not_found",
            Self::RateLimited => "rate_limited",
            Self::Upstream => "upstream",
            Self::Unsupported => "unsupported",
            Self::Database => "database",
            Self::Io => "io",
            Self::InvalidArgument => "invalid_argument",
            Self::Cancelled => "cancelled",
        }
    }

    /// Parses a persisted database error code string.
    pub fn from_db(value: &str) -> Option<Self> {
        match value.trim().to_ascii_lowercase().as_str() {
            "network" => Some(Self::Network),
            "auth" => Some(Self::Auth),
            "two_factor_required" => Some(Self::TwoFactorRequired),
            "permission_denied" => Some(Self::PermissionDenied),
            "conflict" => Some(Self::Conflict),
            "password_required" => Some(Self::PasswordRequired),
            "not_found" => Some(Self::NotFound),
            "rate_limited" => Some(Self::RateLimited),
            "upstream" => Some(Self::Upstream),
            "unsupported" => Some(Self::Unsupported),
            "database" => Some(Self::Database),
            "io" => Some(Self::Io),
            "invalid_argument" => Some(Self::InvalidArgument),
            "cancelled" => Some(Self::Cancelled),
            _ => None,
        }
    }
}

/// Typed structured error crossing the FRB FFI boundary (`implements FrbException` in Dart).
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq, Error)]
#[error("{message}")]
pub struct CoreFfiError {
    pub code: CoreErrorCode,
    pub message: String,
    pub status: Option<u16>,
    pub retry_after_secs: Option<i64>,
}

/// Unified internal error type for the Orbis Rust core.
#[derive(Debug, Error)]
pub enum CoreError {
    #[error("network error: {0}")]
    Network(String),
    #[error("authentication failed: {0}")]
    Auth(String),
    #[error("two-factor authentication required: {0}")]
    TwoFactorRequired(String),
    #[error("permission denied: {0}")]
    PermissionDenied(String),
    #[error("resource conflict: {0}")]
    Conflict(String),
    #[error("password required for path: {0}")]
    PasswordRequired(String),
    #[error("not found: {0}")]
    NotFound(String),
    #[error("rate limited (HTTP 429): retry after {retry_after_secs:?}s")]
    RateLimited { retry_after_secs: Option<i64> },
    #[error("upstream server error ({status}): {message}")]
    Upstream { status: u16, message: String },
    #[error("unsupported capability: {0}")]
    Unsupported(String),
    #[error("database error: {0}")]
    Database(String),
    #[error("io error: {0}")]
    Io(String),
    #[error("invalid argument: {0}")]
    InvalidArgument(String),
    #[error("cancelled")]
    Cancelled,
}

impl CoreError {
    /// Returns the typed [`CoreErrorCode`] corresponding to this error variant.
    pub fn code(&self) -> CoreErrorCode {
        match self {
            Self::Network(_) => CoreErrorCode::Network,
            Self::Auth(_) => CoreErrorCode::Auth,
            Self::TwoFactorRequired(_) => CoreErrorCode::TwoFactorRequired,
            Self::PermissionDenied(_) => CoreErrorCode::PermissionDenied,
            Self::Conflict(_) => CoreErrorCode::Conflict,
            Self::PasswordRequired(_) => CoreErrorCode::PasswordRequired,
            Self::NotFound(_) => CoreErrorCode::NotFound,
            Self::RateLimited { .. } => CoreErrorCode::RateLimited,
            Self::Upstream { .. } => CoreErrorCode::Upstream,
            Self::Unsupported(_) => CoreErrorCode::Unsupported,
            Self::Database(_) => CoreErrorCode::Database,
            Self::Io(_) => CoreErrorCode::Io,
            Self::InvalidArgument(_) => CoreErrorCode::InvalidArgument,
            Self::Cancelled => CoreErrorCode::Cancelled,
        }
    }

    /// Converts into a typed [`CoreFfiError`] carrying code, human message, and structured metadata.
    pub fn to_ffi_error(&self) -> CoreFfiError {
        match self {
            Self::Network(m) => CoreFfiError {
                code: CoreErrorCode::Network,
                message: m.clone(),
                status: None,
                retry_after_secs: None,
            },
            Self::Auth(m) => CoreFfiError {
                code: CoreErrorCode::Auth,
                message: m.clone(),
                status: Some(401),
                retry_after_secs: None,
            },
            Self::TwoFactorRequired(m) => CoreFfiError {
                code: CoreErrorCode::TwoFactorRequired,
                message: m.clone(),
                status: Some(402),
                retry_after_secs: None,
            },
            Self::PermissionDenied(m) => CoreFfiError {
                code: CoreErrorCode::PermissionDenied,
                message: m.clone(),
                status: Some(403),
                retry_after_secs: None,
            },
            Self::Conflict(m) => CoreFfiError {
                code: CoreErrorCode::Conflict,
                message: m.clone(),
                status: Some(409),
                retry_after_secs: None,
            },
            Self::PasswordRequired(p) => CoreFfiError {
                code: CoreErrorCode::PasswordRequired,
                message: p.clone(),
                status: Some(403),
                retry_after_secs: None,
            },
            Self::NotFound(p) => CoreFfiError {
                code: CoreErrorCode::NotFound,
                message: p.clone(),
                status: Some(404),
                retry_after_secs: None,
            },
            Self::RateLimited { retry_after_secs } => CoreFfiError {
                code: CoreErrorCode::RateLimited,
                message: self.to_string(),
                status: Some(429),
                retry_after_secs: *retry_after_secs,
            },
            Self::Upstream { status, message } => CoreFfiError {
                code: CoreErrorCode::Upstream,
                message: message.clone(),
                status: Some(*status),
                retry_after_secs: None,
            },
            Self::Unsupported(m) => CoreFfiError {
                code: CoreErrorCode::Unsupported,
                message: m.clone(),
                status: None,
                retry_after_secs: None,
            },
            Self::Database(m) => CoreFfiError {
                code: CoreErrorCode::Database,
                message: m.clone(),
                status: None,
                retry_after_secs: None,
            },
            Self::Io(m) => CoreFfiError {
                code: CoreErrorCode::Io,
                message: m.clone(),
                status: None,
                retry_after_secs: None,
            },
            Self::InvalidArgument(m) => CoreFfiError {
                code: CoreErrorCode::InvalidArgument,
                message: m.clone(),
                status: None,
                retry_after_secs: None,
            },
            Self::Cancelled => CoreFfiError {
                code: CoreErrorCode::Cancelled,
                message: "operation cancelled".to_string(),
                status: None,
                retry_after_secs: None,
            },
        }
    }
}

impl From<CoreError> for CoreFfiError {
    fn from(value: CoreError) -> Self {
        value.to_ffi_error()
    }
}

impl From<rusqlite::Error> for CoreError {
    fn from(value: rusqlite::Error) -> Self {
        Self::Database(value.to_string())
    }
}

impl From<std::io::Error> for CoreError {
    fn from(value: std::io::Error) -> Self {
        Self::Io(value.to_string())
    }
}

impl From<reqwest::Error> for CoreError {
    fn from(value: reqwest::Error) -> Self {
        let is_timeout = value.is_timeout();
        let is_connect = value.is_connect();
        let sanitized = value.without_url();
        if is_timeout {
            Self::Network(format!("request timed out: {sanitized}"))
        } else if is_connect {
            Self::Network(format!("connection failed: {sanitized}"))
        } else {
            Self::Network(sanitized.to_string())
        }
    }
}

impl From<serde_json::Error> for CoreError {
    fn from(value: serde_json::Error) -> Self {
        Self::Network(format!("invalid upstream payload: {value}"))
    }
}

pub type CoreResult<T> = Result<T, CoreError>;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ffi_error_preserves_structured_codes_and_metadata() {
        let rate = CoreError::RateLimited {
            retry_after_secs: Some(7),
        }
        .to_ffi_error();
        assert_eq!(rate.code, CoreErrorCode::RateLimited);
        assert_eq!(rate.status, Some(429));
        assert_eq!(rate.retry_after_secs, Some(7));

        let cancelled = CoreError::Cancelled.to_ffi_error();
        assert_eq!(cancelled.code, CoreErrorCode::Cancelled);

        let upstream = CoreError::Upstream {
            status: 413,
            message: "payload too large".into(),
        }
        .to_ffi_error();
        assert_eq!(upstream.code, CoreErrorCode::Upstream);
        assert_eq!(upstream.status, Some(413));
        assert_eq!(upstream.message, "payload too large");

        for code in [
            CoreErrorCode::Network,
            CoreErrorCode::Auth,
            CoreErrorCode::TwoFactorRequired,
            CoreErrorCode::PermissionDenied,
            CoreErrorCode::Conflict,
            CoreErrorCode::PasswordRequired,
            CoreErrorCode::NotFound,
            CoreErrorCode::RateLimited,
            CoreErrorCode::Upstream,
            CoreErrorCode::Unsupported,
            CoreErrorCode::Database,
            CoreErrorCode::Io,
            CoreErrorCode::InvalidArgument,
            CoreErrorCode::Cancelled,
        ] {
            assert_eq!(CoreErrorCode::from_db(code.as_str()), Some(code));
        }
    }
}
