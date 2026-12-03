//! Minimal, safe local streaming proxy.
//!
//! Flutter never talks to the remote host directly: it asks the core to resolve
//! a stream, and the core hands back a `127.0.0.1:<random>` URL guarded by a
//! per-process random token. That keeps signed/direct links out of the UI layer
//! and lets the proxy forward the custom headers OpenList requires.
//!
//! **axum 0.8 syntax**: path parameters use braces (`/stream/{token}/{id}`), never
//! the old `:param` colon form.

use std::collections::HashMap;
use std::sync::Arc;

use axum::body::Body;
use axum::extract::{Path, State};
use axum::http::{HeaderMap, HeaderName, HeaderValue, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::Router;
use tokio::net::TcpListener;
use tokio::sync::RwLock;
use uuid::Uuid;

use crate::error::{CoreError, CoreResult};
use crate::models::ResolvedStream;

/// Response headers that are safe to forward to the player.
const FORWARDED_HEADERS: [&str; 5] = [
    "content-type",
    "content-length",
    "content-range",
    "accept-ranges",
    "etag",
];

#[derive(Clone)]
struct ProxyState {
    access_token: String,
    sessions: Arc<RwLock<HashMap<String, ResolvedStream>>>,
    client: reqwest::Client,
}

/// A running loopback proxy.
pub struct LocalProxyServer {
    port: u16,
    access_token: String,
    sessions: Arc<RwLock<HashMap<String, ResolvedStream>>>,
}

impl std::fmt::Debug for LocalProxyServer {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("LocalProxyServer")
            .field("port", &self.port)
            .finish_non_exhaustive()
    }
}

impl LocalProxyServer {
    /// Binds `127.0.0.1:0`, generates a random token and serves in the background.
    pub async fn start(runtime: &tokio::runtime::Handle) -> CoreResult<Self> {
        Self::start_with_client(runtime, build_proxy_client()).await
    }

    /// Same as [`Self::start`] but with an injected client (used by tests).
    pub async fn start_with_client(
        runtime: &tokio::runtime::Handle,
        client: reqwest::Client,
    ) -> CoreResult<Self> {
        let listener = TcpListener::bind("127.0.0.1:0")
            .await
            .map_err(|e| CoreError::Io(format!("failed to bind proxy listener: {e}")))?;
        let port = listener
            .local_addr()
            .map_err(|e| CoreError::Io(format!("failed to read proxy port: {e}")))?
            .port();
        let access_token = Uuid::new_v4().simple().to_string();
        let sessions: Arc<RwLock<HashMap<String, ResolvedStream>>> =
            Arc::new(RwLock::new(HashMap::new()));

        let state = ProxyState {
            access_token: access_token.clone(),
            sessions: Arc::clone(&sessions),
            client,
        };
        let app = Router::new()
            .route("/stream/{token}/{session_id}", get(handle_stream))
            .with_state(state);

        let handle = runtime.clone();
        // Fire-and-forget: the join handle is intentionally dropped so the proxy
        // lives as long as the process (or until the runtime shuts down).
        drop(handle.spawn(async move {
            let _ = axum::serve(listener, app).await;
        }));

        Ok(Self {
            port,
            access_token,
            sessions,
        })
    }

    /// The port the proxy listens on.
    pub fn port(&self) -> u16 {
        self.port
    }

    /// The random token that must appear in every proxied URL.
    pub fn access_token(&self) -> &str {
        &self.access_token
    }

    /// Registers a resolved stream and returns the loopback URL to play it.
    pub async fn register_stream(&self, resolved: ResolvedStream) -> String {
        let session_id = Uuid::new_v4().simple().to_string();
        self.sessions
            .write()
            .await
            .insert(session_id.clone(), resolved);
        format!(
            "http://127.0.0.1:{}/stream/{}/{session_id}",
            self.port, self.access_token
        )
    }

    /// Number of currently registered sessions (used by tests / diagnostics).
    pub async fn session_count(&self) -> usize {
        self.sessions.read().await.len()
    }
}

fn build_proxy_client() -> reqwest::Client {
    reqwest::Client::builder()
        .connect_timeout(std::time::Duration::from_secs(15))
        .user_agent(concat!("Orbis-Proxy/", env!("CARGO_PKG_VERSION")))
        .build()
        .unwrap_or_default()
}

/// `GET /stream/{token}/{session_id}` — streams the upstream body through.
async fn handle_stream(
    State(state): State<ProxyState>,
    Path((token, session_id)): Path<(String, String)>,
    headers: HeaderMap,
) -> Response {
    if token != state.access_token {
        return StatusCode::FORBIDDEN.into_response();
    }

    let resolved = {
        let sessions = state.sessions.read().await;
        match sessions.get(&session_id) {
            Some(resolved) => resolved.clone(),
            None => return StatusCode::NOT_FOUND.into_response(),
        }
    };

    // TODO(STAGE2-ARCHITECT): Add sliding-window multi-chunk RingBuffer read-ahead cache
    // and transparent 403/410 302 link re-resolution with seek cancellation.

    let mut request = state.client.get(&resolved.url);
    for header in &resolved.headers {
        request = request.header(header.name.as_str(), header.value.as_str());
    }
    if let Some(range) = headers.get(axum::http::header::RANGE) {
        if let Ok(value) = range.to_str() {
            request = request.header(reqwest::header::RANGE, value);
        }
    }

    let upstream = match request.send().await {
        Ok(response) => response,
        Err(err) => {
            let body = Body::from(format!("upstream request failed: {err}"));
            return (StatusCode::BAD_GATEWAY, body).into_response();
        }
    };

    let status =
        StatusCode::from_u16(upstream.status().as_u16()).unwrap_or(StatusCode::BAD_GATEWAY);
    let upstream_headers = upstream.headers().clone();

    let mut response = Response::new(Body::from_stream(upstream.bytes_stream()));
    *response.status_mut() = status;
    for name in FORWARDED_HEADERS {
        if let Some(value) = upstream_headers.get(name) {
            if let (Ok(header_name), Ok(header_value)) = (
                HeaderName::from_bytes(name.as_bytes()),
                HeaderValue::from_bytes(value.as_bytes()),
            ) {
                response.headers_mut().insert(header_name, header_value);
            }
        }
    }
    response
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn forwarded_header_allowlist_is_exact() {
        assert_eq!(
            FORWARDED_HEADERS,
            [
                "content-type",
                "content-length",
                "content-range",
                "accept-ranges",
                "etag"
            ]
        );
    }
}
