//! Storage protocol drivers.
//!
//! All drivers implement [`provider::StorageProvider`] and share the same
//! `CoreError` mapping and bounded HTTP helpers so the Flutter layer never has
//! to know which protocol is behind a site.

pub mod local;
pub mod openlist;
pub mod provider;
pub mod webdav;

use std::sync::Arc;
use std::time::Duration;

use futures_util::StreamExt;

use crate::error::{CoreError, CoreResult};
use crate::models::{ServerConfig, ServerType};

use self::openlist::OpenListProvider;
use self::provider::StorageProvider;
use self::webdav::WebDavProvider;

/// Hard memory ceiling (16 MiB) for reading upstream API/XML metadata responses.
pub(crate) const MAX_API_RESPONSE_BYTES: usize = 16 * 1024 * 1024;

/// Process-wide reusable HTTP client bundle (shared TLS root stores & keep-alive pools).
#[derive(Debug, Clone)]
pub struct HttpClients {
    pub standard: reqwest::Client,
    pub insecure: reqwest::Client,
    pub no_redirect: reqwest::Client,
    pub insecure_no_redirect: reqwest::Client,
}

impl HttpClients {
    /// Constructs the 4 process-wide HTTP clients once during bootstrap.
    pub fn new() -> CoreResult<Self> {
        Ok(Self {
            standard: build_http_client(false)?,
            insecure: build_http_client(true)?,
            no_redirect: crate::proxy::build_proxy_client(false)?,
            insecure_no_redirect: crate::proxy::build_proxy_client(true)?,
        })
    }

    /// Returns the shared standard client matching `allow_insecure_tls`.
    pub fn for_tls(&self, allow_insecure_tls: bool) -> reqwest::Client {
        if allow_insecure_tls {
            self.insecure.clone()
        } else {
            self.standard.clone()
        }
    }

    /// Returns the shared no-redirect client matching `allow_insecure_tls`.
    pub fn no_redirect_for_tls(&self, allow_insecure_tls: bool) -> reqwest::Client {
        if allow_insecure_tls {
            self.insecure_no_redirect.clone()
        } else {
            self.no_redirect.clone()
        }
    }
}

/// Builds the driver matching `config.server_type` using a shared HTTP client pool.
pub fn build_provider_with_clients(
    config: &ServerConfig,
    clients: &HttpClients,
) -> CoreResult<Arc<dyn StorageProvider>> {
    build_provider_with_clients_and_auth(config, clients, None, None)
}

/// Builds the driver matching `config.server_type` using a shared HTTP client pool,
/// optionally pre-seeding an OS-Keychain-persisted OpenList JWT and TOTP secret.
pub fn build_provider_with_clients_and_auth(
    config: &ServerConfig,
    clients: &HttpClients,
    initial_token: Option<String>,
    totp_secret: Option<String>,
) -> CoreResult<Arc<dyn StorageProvider>> {
    let client = clients.for_tls(config.allow_insecure_tls);
    match config.server_type {
        ServerType::OpenList => Ok(Arc::new(OpenListProvider::with_client_and_auth(
            config.clone(),
            client,
            initial_token,
            totp_secret,
        )?)),
        ServerType::WebDav => Ok(Arc::new(WebDavProvider::with_client(
            config.clone(),
            client,
        )?)),
    }
}

/// Builds the driver matching `config.server_type` (convenience entry point for tests).
pub fn build_provider(config: &ServerConfig) -> CoreResult<Arc<dyn StorageProvider>> {
    match config.server_type {
        ServerType::OpenList => Ok(Arc::new(OpenListProvider::new(config.clone())?)),
        ServerType::WebDav => Ok(Arc::new(WebDavProvider::new(config.clone())?)),
    }
}

/// Detects the primary outbound LAN IPv4 address without sending network traffic.
pub fn detect_lan_ip() -> String {
    if let Ok(sock) = std::net::UdpSocket::bind("0.0.0.0:0") {
        if sock.connect("8.8.8.8:80").is_ok() {
            if let Ok(addr) = sock.local_addr() {
                return addr.ip().to_string();
            }
        }
    }
    "127.0.0.1".to_string()
}

/// Shared HTTP client used by every driver and by the transfer engine.
pub fn build_http_client(allow_insecure_tls: bool) -> CoreResult<reqwest::Client> {
    reqwest::Client::builder()
        .danger_accept_invalid_certs(allow_insecure_tls)
        .connect_timeout(Duration::from_secs(15))
        .read_timeout(Duration::from_secs(30))
        .user_agent(concat!("Orbis/", env!("CARGO_PKG_VERSION")))
        .build()
        .map_err(|e| CoreError::Network(format!("failed to build http client: {e}")))
}

/// Parses an HTTP `Retry-After` header (integer seconds form) into `Option<i64>`.
pub(crate) fn parse_retry_after(resp: &reqwest::Response) -> Option<i64> {
    resp.headers()
        .get(reqwest::header::RETRY_AFTER)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.trim().parse::<i64>().ok())
}

/// Reads an HTTP response body as UTF-8 text while enforcing a strict `max_bytes`
/// memory cap so a pathological or hostile upstream cannot cause OOM.
pub(crate) async fn read_bounded_text(
    resp: reqwest::Response,
    max_bytes: usize,
) -> CoreResult<String> {
    let status = resp.status().as_u16();
    if let Some(cl) = resp.content_length() {
        let cap_u64 = u64::try_from(max_bytes).unwrap_or(u64::MAX);
        if cl > cap_u64 {
            return Err(CoreError::Upstream {
                status,
                message: format!(
                    "upstream response body ({cl} bytes) exceeds safety cap ({max_bytes} bytes)"
                ),
            });
        }
    }
    let hint = resp
        .content_length()
        .and_then(|n| usize::try_from(n).ok())
        .unwrap_or(4096)
        .min(256 * 1024);
    let mut buf = Vec::with_capacity(hint);
    let mut stream = resp.bytes_stream();
    while let Some(chunk_res) = stream.next().await {
        let chunk = chunk_res?;
        if buf.len().saturating_add(chunk.len()) > max_bytes {
            return Err(CoreError::Upstream {
                status,
                message: format!("upstream response body exceeded safety cap ({max_bytes} bytes)"),
            });
        }
        buf.extend_from_slice(&chunk);
    }
    Ok(String::from_utf8_lossy(&buf).into_owned())
}
