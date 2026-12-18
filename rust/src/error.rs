use thiserror::Error;

/// Unified error type for the Orbis Rust core.
///
/// Every variant is mapped to a stable `[PREFIX]` string at the FFI boundary
/// (see [`CoreError::to_ffi_string`]) so the Flutter layer can branch on error
/// classes without parsing free-form messages.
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
    /// Emits a structured prefix at the FFI boundary so Flutter can precisely
    /// identify the error class.
    pub fn to_ffi_string(&self) -> String {
        match self {
            CoreError::Auth(m) => format!("[AUTH] {m}"),
            CoreError::TwoFactorRequired(m) => format!("[TWO_FACTOR_REQUIRED] {m}"),
            CoreError::PermissionDenied(m) => format!("[PERMISSION_DENIED] {m}"),
            CoreError::Conflict(m) => format!("[CONFLICT] {m}"),
            CoreError::PasswordRequired(p) => format!("[PASSWORD_REQUIRED] {p}"),
            CoreError::NotFound(p) => format!("[NOT_FOUND] {p}"),
            CoreError::RateLimited { retry_after_secs } => {
                format!("[RATE_LIMITED] retry_after={retry_after_secs:?}")
            }
            CoreError::Unsupported(m) => format!("[UNSUPPORTED] {m}"),
            CoreError::Cancelled => "[CANCELLED] operation cancelled".to_string(),
            other => format!("[ERROR] {other}"),
        }
    }
}

impl From<rusqlite::Error> for CoreError {
    fn from(value: rusqlite::Error) -> Self {
        CoreError::Database(value.to_string())
    }
}

impl From<std::io::Error> for CoreError {
    fn from(value: std::io::Error) -> Self {
        CoreError::Io(value.to_string())
    }
}

impl From<reqwest::Error> for CoreError {
    fn from(value: reqwest::Error) -> Self {
        let is_timeout = value.is_timeout();
        let is_connect = value.is_connect();
        let sanitized = value.without_url();
        if is_timeout {
            CoreError::Network(format!("request timed out: {sanitized}"))
        } else if is_connect {
            CoreError::Network(format!("connection failed: {sanitized}"))
        } else {
            CoreError::Network(sanitized.to_string())
        }
    }
}

impl From<serde_json::Error> for CoreError {
    fn from(value: serde_json::Error) -> Self {
        CoreError::Network(format!("invalid upstream payload: {value}"))
    }
}

pub type CoreResult<T> = Result<T, CoreError>;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ffi_string_carries_structured_prefixes() {
        assert_eq!(CoreError::Auth("bad".into()).to_ffi_string(), "[AUTH] bad");
        assert_eq!(
            CoreError::TwoFactorRequired("otp required".into()).to_ffi_string(),
            "[TWO_FACTOR_REQUIRED] otp required"
        );
        assert_eq!(
            CoreError::PermissionDenied("read-only".into()).to_ffi_string(),
            "[PERMISSION_DENIED] read-only"
        );
        assert_eq!(
            CoreError::Conflict("file exists".into()).to_ffi_string(),
            "[CONFLICT] file exists"
        );
        assert_eq!(
            CoreError::PasswordRequired("/a".into()).to_ffi_string(),
            "[PASSWORD_REQUIRED] /a"
        );
        assert_eq!(
            CoreError::NotFound("/missing".into()).to_ffi_string(),
            "[NOT_FOUND] /missing"
        );
        assert_eq!(
            CoreError::RateLimited {
                retry_after_secs: Some(5)
            }
            .to_ffi_string(),
            "[RATE_LIMITED] retry_after=Some(5)"
        );
        assert_eq!(
            CoreError::Unsupported("nope".into()).to_ffi_string(),
            "[UNSUPPORTED] nope"
        );
        assert_eq!(
            CoreError::Cancelled.to_ffi_string(),
            "[CANCELLED] operation cancelled"
        );
        assert!(CoreError::Io("disk".into())
            .to_ffi_string()
            .starts_with("[ERROR] io error: disk"));
    }
}
