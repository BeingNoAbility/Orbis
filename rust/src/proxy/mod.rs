//! High-throughput local HTTP streaming proxy with sliding-window RingBuffer
//! read-ahead cache, manual 302 header-preserving (cross-origin auth-safe and
//! SSRF-guarded) redirects, transparent `401`/`403`/`410` link re-resolution,
//! and seek cancellation.
//!
//! Flutter (and external players like PotPlayer / MPV / MX Player) never talk to
//! the remote host directly: they stream from `127.0.0.1:<ephemeral>` guarded by
//! a per-process random token.

pub(crate) mod block_cache;
pub(crate) mod http_client;
pub(crate) mod local_stream;
pub mod pairing;
pub(crate) mod subtitle;

use std::collections::{HashMap, VecDeque};
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex as StdMutex};

use async_trait::async_trait;
use axum::body::Body;
use axum::extract::{Path, State};
use axum::http::{HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::Router;
use tokio::net::TcpListener;
use tokio::sync::{oneshot, watch, Mutex as AsyncMutex, RwLock};
use uuid::Uuid;

use crate::error::{CoreError, CoreResult};
use crate::models::ResolvedStream;

use block_cache::{serve_from_window_cache, BlockCache};
pub(crate) use http_client::{build_proxy_client, send_preserving_headers};
use local_stream::{
    copy_forwarded_headers, parse_byte_range, proxy_error_response, range_not_satisfiable_response,
    serve_decoded_text_preview, serve_local_file,
};
use subtitle::{serve_text_subtitle, SubtitleCachePool, MAX_GLOBAL_SUBTITLE_CACHE_BYTES};

pub use subtitle::{
    is_text_subtitle_path, transcode_text_subtitle_utf8, MAX_SUBTITLE_TRANSCODE_BYTES,
};

/// Maximum concurrent media proxy sessions retained in RAM (oldest evicted FIFO).
const MAX_MEDIA_SESSIONS: usize = 32;

/// Maximum number of active media sessions allowed to retain warm block caches
/// simultaneously (older media sessions clear their RAM blocks on eviction while
/// keeping metadata alive so paused players can still resume cleanly).
const MAX_WARM_MEDIA_CACHES: usize = 2;

/// Maximum concurrent lightweight passthrough sessions (images, covers, subtitles).
/// Kept in an isolated pool so browsing galleries can never evict an active video/audio stream.
const MAX_PASSTHROUGH_SESSIONS: usize = 256;

/// Tunable configuration for the local proxy's sliding-window cache.
#[derive(Debug, Clone)]
pub struct ProxyConfig {
    /// Fixed cache block size in bytes (default: 2 MiB to cut WAN RTTs 4x on 4K REMUX).
    pub block_size: usize,
    /// Hard memory ceiling per warm media session cache (default: 32 MiB; cap to 16 MiB on TV).
    pub max_cache_bytes: usize,
    /// Number of sequential blocks to prefetch concurrently ahead of the active read cursor.
    pub read_ahead_blocks: usize,
    /// Maximum manual redirect hops (preserving anti-hotlink headers across cross-origin 302s).
    pub max_redirects: usize,
}

impl Default for ProxyConfig {
    fn default() -> Self {
        Self {
            block_size: 2 * 1024 * 1024,
            max_cache_bytes: 32 * 1024 * 1024,
            read_ahead_blocks: 3,
            max_redirects: 5,
        }
    }
}

/// Distinguishes full sliding-window media sessions from zero-cache passthrough streams.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StreamKind {
    /// Audio/video/PDF/archive stream backed by the sliding-window read-ahead cache.
    Media,
    /// Lightweight passthrough stream (thumbnails, inline images, binary subtitles, covers).
    Passthrough,
    /// Text subtitle stream (`.srt`/`.ass`/`.ssa`/`.vtt`/`.sub`) served from the isolated
    /// passthrough pool with automatic non-UTF-8 -> UTF-8 transcoding.
    SubtitleText,
}

/// Callback used by the proxy to transparently refresh an expired 302 direct link
/// when upstream responds with `401`, `403`, or `410`.
#[async_trait]
pub trait StreamResolver: Send + Sync {
    async fn resolve(&self) -> CoreResult<ResolvedStream>;
}

pub(crate) struct ProxySession {
    pub(crate) kind: StreamKind,
    resolved: RwLock<(ResolvedStream, u64)>,
    pub(crate) resolver: Option<Arc<dyn StreamResolver>>,
    pub(crate) allow_insecure_tls: bool,
    re_resolve_lock: AsyncMutex<()>,
    pub(crate) cache: AsyncMutex<BlockCache>,
    pub(crate) subtitle_fetch_lock: AsyncMutex<()>,
    pub(crate) last_block: AtomicU64,
    pub(crate) seek_generation: AtomicU64,
    /// Broadcasts seek generation advances so in-flight background prefetches abort immediately.
    pub(crate) seek_watch: watch::Sender<u64>,
}

impl ProxySession {
    fn new(
        kind: StreamKind,
        resolved: ResolvedStream,
        resolver: Option<Arc<dyn StreamResolver>>,
        max_blocks: usize,
        allow_insecure_tls: bool,
    ) -> Self {
        let (seek_watch, _) = watch::channel(0u64);
        Self {
            kind,
            resolved: RwLock::new((resolved, 1)),
            resolver,
            allow_insecure_tls,
            re_resolve_lock: AsyncMutex::new(()),
            cache: AsyncMutex::new(BlockCache::new(max_blocks)),
            subtitle_fetch_lock: AsyncMutex::new(()),
            last_block: AtomicU64::new(u64::MAX),
            seek_generation: AtomicU64::new(0),
            seek_watch,
        }
    }

    pub(crate) async fn current_stream(&self) -> (ResolvedStream, u64) {
        self.resolved.read().await.clone()
    }

    /// Singleflight re-resolution of an expired direct link.
    pub(crate) async fn refresh_stream(
        &self,
        failed_epoch: u64,
    ) -> CoreResult<(ResolvedStream, u64)> {
        let Some(resolver) = &self.resolver else {
            return Err(CoreError::Auth(
                "no stream resolver registered for session".to_string(),
            ));
        };
        let _guard = self.re_resolve_lock.lock().await;
        {
            let cur = self.resolved.read().await;
            if cur.1 != failed_epoch {
                return Ok(cur.clone());
            }
        }
        let fresh = resolver.resolve().await?;
        let mut guard = self.resolved.write().await;
        let next_epoch = guard.1.wrapping_add(1);
        *guard = (fresh.clone(), next_epoch);
        Ok((fresh, next_epoch))
    }
}

#[derive(Clone)]
pub(crate) struct ProxyState {
    access_token: String,
    media_sessions: Arc<RwLock<HashMap<String, Arc<ProxySession>>>>,
    passthrough_sessions: Arc<RwLock<HashMap<String, Arc<ProxySession>>>>,
    pub(crate) subtitle_cache_pool: Arc<AsyncMutex<SubtitleCachePool>>,
    max_cache_bytes: Arc<AtomicUsize>,
    pub(crate) client: reqwest::Client,
    pub(crate) insecure_client: reqwest::Client,
    pub(crate) config: ProxyConfig,
    pub(crate) runtime: tokio::runtime::Handle,
}

impl ProxyState {
    async fn find_session(&self, session_id: &str) -> Option<Arc<ProxySession>> {
        if let Some(s) = self.media_sessions.read().await.get(session_id) {
            return Some(Arc::clone(s));
        }
        self.passthrough_sessions
            .read()
            .await
            .get(session_id)
            .cloned()
    }

    pub(crate) fn subtitle_cache_budget(&self) -> usize {
        self.max_cache_bytes
            .load(Ordering::SeqCst)
            .min(MAX_GLOBAL_SUBTITLE_CACHE_BYTES)
    }
}

/// A running loopback proxy with isolated Media and Passthrough session pools.
pub struct LocalProxyServer {
    port: u16,
    access_token: String,
    media_sessions: Arc<RwLock<HashMap<String, Arc<ProxySession>>>>,
    media_order: Arc<AsyncMutex<VecDeque<String>>>,
    passthrough_sessions: Arc<RwLock<HashMap<String, Arc<ProxySession>>>>,
    passthrough_order: Arc<AsyncMutex<VecDeque<String>>>,
    subtitle_cache_pool: Arc<AsyncMutex<SubtitleCachePool>>,
    config: ProxyConfig,
    max_cache_bytes: Arc<AtomicUsize>,
    shutdown_tx: StdMutex<Option<oneshot::Sender<()>>>,
}

impl std::fmt::Debug for LocalProxyServer {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("LocalProxyServer")
            .field("port", &self.port)
            .finish_non_exhaustive()
    }
}

impl Drop for LocalProxyServer {
    fn drop(&mut self) {
        self.shutdown();
    }
}

impl LocalProxyServer {
    /// Binds `127.0.0.1:0` using shared process-wide no-redirect HTTP clients.
    pub async fn start_with_clients(
        runtime: &tokio::runtime::Handle,
        clients: &crate::storage::HttpClients,
    ) -> CoreResult<Self> {
        Self::start_with_clients_and_config(
            runtime,
            clients.no_redirect.clone(),
            clients.insecure_no_redirect.clone(),
            ProxyConfig::default(),
        )
        .await
    }

    /// Binds `127.0.0.1:0`, generates a random token and serves in the background.
    pub async fn start(runtime: &tokio::runtime::Handle) -> CoreResult<Self> {
        Self::start_with_clients_and_config(
            runtime,
            build_proxy_client(false)?,
            build_proxy_client(true)?,
            ProxyConfig::default(),
        )
        .await
    }

    /// Same as [`Self::start`] but with an injected client (used by tests).
    pub async fn start_with_client(
        runtime: &tokio::runtime::Handle,
        client: reqwest::Client,
    ) -> CoreResult<Self> {
        Self::start_with_client_and_config(runtime, client, ProxyConfig::default()).await
    }

    /// Starts the proxy with a custom HTTP client and sliding-window cache configuration.
    pub async fn start_with_client_and_config(
        runtime: &tokio::runtime::Handle,
        client: reqwest::Client,
        config: ProxyConfig,
    ) -> CoreResult<Self> {
        Self::start_with_clients_and_config(runtime, client, build_proxy_client(true)?, config)
            .await
    }

    /// Starts the proxy with shared secure + insecure no-redirect clients and config.
    pub async fn start_with_clients_and_config(
        runtime: &tokio::runtime::Handle,
        client: reqwest::Client,
        insecure_client: reqwest::Client,
        config: ProxyConfig,
    ) -> CoreResult<Self> {
        let listener = TcpListener::bind("127.0.0.1:0")
            .await
            .map_err(|e| CoreError::Io(format!("failed to bind proxy listener: {e}")))?;
        let port = listener
            .local_addr()
            .map_err(|e| CoreError::Io(format!("failed to read proxy port: {e}")))?
            .port();
        let access_token = Uuid::new_v4().simple().to_string();
        let media_sessions: Arc<RwLock<HashMap<String, Arc<ProxySession>>>> =
            Arc::new(RwLock::new(HashMap::new()));
        let passthrough_sessions: Arc<RwLock<HashMap<String, Arc<ProxySession>>>> =
            Arc::new(RwLock::new(HashMap::new()));
        let subtitle_cache_pool = Arc::new(AsyncMutex::new(SubtitleCachePool::default()));
        let max_cache_bytes = Arc::new(AtomicUsize::new(config.max_cache_bytes));

        let state = ProxyState {
            access_token: access_token.clone(),
            media_sessions: Arc::clone(&media_sessions),
            passthrough_sessions: Arc::clone(&passthrough_sessions),
            subtitle_cache_pool: Arc::clone(&subtitle_cache_pool),
            max_cache_bytes: Arc::clone(&max_cache_bytes),
            client,
            insecure_client,
            config: config.clone(),
            runtime: runtime.clone(),
        };
        let app = Router::new()
            .route(
                "/stream/{token}/{session_id}",
                get(handle_stream).head(handle_head),
            )
            .with_state(state);

        let (shutdown_tx, shutdown_rx) = oneshot::channel::<()>();
        let handle = runtime.clone();
        drop(handle.spawn(async move {
            let _ = axum::serve(listener, app)
                .with_graceful_shutdown(async move {
                    let _ = shutdown_rx.await;
                })
                .await;
        }));

        Ok(Self {
            port,
            access_token,
            media_sessions,
            media_order: Arc::new(AsyncMutex::new(VecDeque::new())),
            passthrough_sessions,
            passthrough_order: Arc::new(AsyncMutex::new(VecDeque::new())),
            subtitle_cache_pool,
            config,
            max_cache_bytes,
            shutdown_tx: StdMutex::new(Some(shutdown_tx)),
        })
    }

    /// Gracefully stops the background HTTP server task and releases the loopback listener.
    pub fn shutdown(&self) {
        if let Ok(mut guard) = self.shutdown_tx.lock() {
            if let Some(tx) = guard.take() {
                let _ = tx.send(());
            }
        }
    }

    /// The port the proxy listens on.
    pub fn port(&self) -> u16 {
        self.port
    }

    /// The random token that must appear in every proxied URL.
    pub fn access_token(&self) -> &str {
        &self.access_token
    }

    /// Registers a static resolved media stream and returns the loopback URL to play it.
    pub async fn register_stream(&self, resolved: ResolvedStream) -> String {
        self.register_session(StreamKind::Media, resolved, None, false)
            .await
    }

    /// Registers a lightweight zero-cache passthrough stream (thumbnails, artwork, binary subtitles)
    /// that lives in an isolated pool and can never evict active media sessions.
    pub async fn register_passthrough_stream(
        &self,
        resolved: ResolvedStream,
        resolver: Option<Arc<dyn StreamResolver>>,
        allow_insecure_tls: bool,
    ) -> String {
        self.register_session(
            StreamKind::Passthrough,
            resolved,
            resolver,
            allow_insecure_tls,
        )
        .await
    }

    /// Registers an external text subtitle stream in the isolated passthrough pool with
    /// automatic non-UTF-8 -> UTF-8 transcoding (up to [`MAX_SUBTITLE_TRANSCODE_BYTES`]).
    pub async fn register_subtitle_text_stream(
        &self,
        resolved: ResolvedStream,
        resolver: Option<Arc<dyn StreamResolver>>,
        allow_insecure_tls: bool,
    ) -> String {
        self.register_session(
            StreamKind::SubtitleText,
            resolved,
            resolver,
            allow_insecure_tls,
        )
        .await
    }

    /// Registers a media stream with a [`StreamResolver`] for transparent 401/403/410 link refresh.
    pub async fn register_resolvable_stream(
        &self,
        resolved: ResolvedStream,
        resolver: Arc<dyn StreamResolver>,
    ) -> String {
        self.register_session(StreamKind::Media, resolved, Some(resolver), false)
            .await
    }

    /// Registers a resolvable media stream with explicit TLS verification preference.
    pub async fn register_resolvable_stream_with_tls(
        &self,
        resolved: ResolvedStream,
        resolver: Arc<dyn StreamResolver>,
        allow_insecure_tls: bool,
    ) -> String {
        self.register_session(
            StreamKind::Media,
            resolved,
            Some(resolver),
            allow_insecure_tls,
        )
        .await
    }

    async fn register_session(
        &self,
        kind: StreamKind,
        resolved: ResolvedStream,
        resolver: Option<Arc<dyn StreamResolver>>,
        allow_insecure_tls: bool,
    ) -> String {
        let session_id = Uuid::new_v4().simple().to_string();
        let max_bytes = self.max_cache_bytes.load(Ordering::SeqCst);
        let max_blocks = (max_bytes / self.config.block_size.max(1)).max(2);
        let session = Arc::new(ProxySession::new(
            kind,
            resolved,
            resolver,
            max_blocks,
            allow_insecure_tls,
        ));

        match kind {
            StreamKind::Media => {
                let sessions_to_cool: Vec<Arc<ProxySession>> = {
                    let mut order = self.media_order.lock().await;
                    let mut map = self.media_sessions.write().await;
                    map.insert(session_id.clone(), session);
                    order.push_back(session_id.clone());
                    while order.len() > MAX_MEDIA_SESSIONS {
                        if let Some(evicted) = order.pop_front() {
                            map.remove(&evicted);
                        }
                    }
                    let warm_limit = if max_bytes <= 16 * 1024 * 1024 {
                        1
                    } else {
                        MAX_WARM_MEDIA_CACHES
                    };
                    let warm_cutoff = order.len().saturating_sub(warm_limit);
                    order
                        .iter()
                        .take(warm_cutoff)
                        .filter_map(|id| map.get(id).cloned())
                        .collect()
                };
                for cold in sessions_to_cool {
                    cold.cache.lock().await.clear_blocks();
                }
            }
            StreamKind::Passthrough | StreamKind::SubtitleText => {
                let mut evicted_ids = Vec::new();
                {
                    let mut order = self.passthrough_order.lock().await;
                    let mut map = self.passthrough_sessions.write().await;
                    map.insert(session_id.clone(), session);
                    order.push_back(session_id.clone());
                    while order.len() > MAX_PASSTHROUGH_SESSIONS {
                        if let Some(evicted) = order.pop_front() {
                            map.remove(&evicted);
                            evicted_ids.push(evicted);
                        }
                    }
                }
                if !evicted_ids.is_empty() {
                    let mut sub_pool = self.subtitle_cache_pool.lock().await;
                    for id in evicted_ids {
                        sub_pool.remove(&id);
                    }
                }
            }
        }

        format!(
            "http://127.0.0.1:{}/stream/{}/{session_id}",
            self.port, self.access_token
        )
    }

    /// Updates the per-session memory cap (e.g., 16 MiB on Android TV, 32 MiB on Desktop).
    pub fn set_max_cache_bytes(&self, bytes: usize) {
        self.max_cache_bytes
            .store(bytes.max(self.config.block_size * 2), Ordering::SeqCst);
    }

    /// Returns the currently configured per-session cache memory cap in bytes.
    pub fn max_cache_bytes(&self) -> usize {
        self.max_cache_bytes.load(Ordering::SeqCst)
    }

    /// Total number of currently registered sessions across both pools.
    pub async fn session_count(&self) -> usize {
        self.media_sessions.read().await.len() + self.passthrough_sessions.read().await.len()
    }

    /// Number of currently registered media sessions.
    pub async fn media_session_count(&self) -> usize {
        self.media_sessions.read().await.len()
    }
}

/// Strips any embedded `http://` / `https://` URLs (including presigned `?sign=`
/// query parameters) from an upstream error string before returning it in a proxy
/// response body.
fn sanitize_upstream_error(err: &CoreError) -> String {
    strip_urls_from_text(&err.to_string())
}

fn strip_urls_from_text(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut rest = input;
    loop {
        let next_http = rest.find("http://");
        let next_https = rest.find("https://");
        let start = match (next_http, next_https) {
            (Some(a), Some(b)) => a.min(b),
            (Some(a), None) => a,
            (None, Some(b)) => b,
            (None, None) => {
                out.push_str(rest);
                break;
            }
        };
        if let Some(prefix) = rest.get(..start) {
            out.push_str(prefix);
        }
        out.push_str("[redacted-url]");
        let after_scheme = rest.get(start..).unwrap_or("");
        let end_offset = after_scheme
            .find(|c: char| c.is_whitespace() || matches!(c, ')' | ']' | '}' | '"' | '\'' | ','))
            .unwrap_or(after_scheme.len());
        rest = after_scheme.get(end_offset..).unwrap_or("");
    }
    out
}

/// Sends an upstream request and performs a single transparent re-resolution retry
/// if upstream returns `401`, `403`, or `410` and a [`StreamResolver`] is present.
pub(crate) async fn send_with_refresh(
    state: &ProxyState,
    session: &ProxySession,
    method: reqwest::Method,
    range_header: Option<&str>,
) -> Result<reqwest::Response, String> {
    let http_client = if session.allow_insecure_tls {
        &state.insecure_client
    } else {
        &state.client
    };
    let (resolved, epoch) = session.current_stream().await;
    let resp = send_preserving_headers(
        http_client,
        method.clone(),
        &resolved,
        range_header,
        state.config.max_redirects,
    )
    .await
    .map_err(|e| format!("upstream request failed: {}", sanitize_upstream_error(&e)))?;

    if matches!(resp.status().as_u16(), 401 | 403 | 410) && session.resolver.is_some() {
        if let Ok((fresh, _)) = session.refresh_stream(epoch).await {
            return send_preserving_headers(
                http_client,
                method,
                &fresh,
                range_header,
                state.config.max_redirects,
            )
            .await
            .map_err(|e| format!("upstream retry failed: {}", sanitize_upstream_error(&e)));
        }
    }
    Ok(resp)
}

pub(crate) async fn handle_remote_passthrough(
    state: &ProxyState,
    session: &ProxySession,
    range_str: Option<&str>,
    head_only: bool,
) -> Response {
    let method = if head_only {
        reqwest::Method::HEAD
    } else {
        reqwest::Method::GET
    };
    let upstream = match send_with_refresh(state, session, method, range_str).await {
        Ok(r) => r,
        Err(msg) => return (StatusCode::BAD_GATEWAY, Body::from(msg)).into_response(),
    };
    let status =
        StatusCode::from_u16(upstream.status().as_u16()).unwrap_or(StatusCode::BAD_GATEWAY);
    let upstream_headers = upstream.headers().clone();
    let mut response = if head_only {
        Response::new(Body::empty())
    } else {
        Response::new(Body::from_stream(upstream.bytes_stream()))
    };
    *response.status_mut() = status;
    copy_forwarded_headers(&upstream_headers, response.headers_mut());
    response
}

/// `HEAD /stream/{token}/{session_id}` — returns metadata headers without body.
async fn handle_head(
    State(state): State<ProxyState>,
    Path((token, session_id)): Path<(String, String)>,
) -> Response {
    if !crate::crypto::ct_eq(token.as_bytes(), state.access_token.as_bytes()) {
        return proxy_error_response(StatusCode::FORBIDDEN, "forbidden");
    }
    let Some(session) = state.find_session(&session_id).await else {
        return proxy_error_response(StatusCode::NOT_FOUND, "session_expired");
    };
    if session.kind == StreamKind::SubtitleText {
        return serve_text_subtitle(&state, &session_id, &session, None, true).await;
    }
    let (resolved, _) = session.current_stream().await;
    if let Some(local_path) = resolved.url.strip_prefix("local://") {
        return serve_local_file(local_path, None, true).await;
    }

    handle_remote_passthrough(&state, &session, None, true).await
}

/// `GET /stream/{token}/{session_id}` — serves Media sessions via sliding-window
/// concurrent read-ahead cache for multi-block Range streams, or streams directly
/// with cross-origin-safe redirects and 401/403/410 re-resolution.
async fn handle_stream(
    State(state): State<ProxyState>,
    Path((token, session_id)): Path<(String, String)>,
    uri: axum::http::Uri,
    headers: HeaderMap,
) -> Response {
    if !crate::crypto::ct_eq(token.as_bytes(), state.access_token.as_bytes()) {
        return proxy_error_response(StatusCode::FORBIDDEN, "forbidden");
    }

    let Some(session) = state.find_session(&session_id).await else {
        return proxy_error_response(StatusCode::NOT_FOUND, "session_expired");
    };

    let range_str = headers
        .get(axum::http::header::RANGE)
        .and_then(|v| v.to_str().ok());

    if session.kind == StreamKind::SubtitleText {
        return serve_text_subtitle(&state, &session_id, &session, range_str, false).await;
    }

    if uri
        .query()
        .is_some_and(|q| q.split('&').any(|pair| pair == "decode_text=1"))
    {
        return serve_decoded_text_preview(&state, &session, range_str).await;
    }

    let (resolved, _) = session.current_stream().await;
    if let Some(local_path) = resolved.url.strip_prefix("local://") {
        return serve_local_file(local_path, range_str, false).await;
    }

    // Activate sliding-window RingBuffer cache for Media sessions spanning multiple blocks.
    if session.kind == StreamKind::Media {
        if let (Some(raw_range), Some(total_i64)) = (range_str, resolved.content_length) {
            let total_len = u64::try_from(total_i64).unwrap_or(0);
            let block_size = u64::try_from(state.config.block_size.max(1)).unwrap_or(1);
            if resolved.accept_ranges && total_len > block_size {
                if let Some((req_start, req_end)) = parse_byte_range(raw_range, total_len) {
                    return serve_from_window_cache(
                        state, session, req_start, req_end, total_len, block_size,
                    )
                    .await;
                }
                return range_not_satisfiable_response(total_len);
            }
        }
    }

    handle_remote_passthrough(&state, &session, range_str, false).await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn strip_urls_from_text_redacts_presigned_query_urls() {
        let raw = "network error: error sending request for url (https://cdn.example.com/v.mkv?sign=SECRET_123&exp=999): connection reset";
        let sanitized = strip_urls_from_text(raw);
        assert_eq!(
            sanitized,
            "network error: error sending request for url ([redacted-url]): connection reset"
        );
        assert!(!sanitized.contains("SECRET_123"));
        assert!(!sanitized.contains("sign="));

        let plain = "connection refused";
        assert_eq!(strip_urls_from_text(plain), plain);
    }
}
