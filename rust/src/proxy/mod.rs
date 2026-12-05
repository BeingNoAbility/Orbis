//! High-throughput local HTTP streaming proxy with sliding-window RingBuffer
//! read-ahead cache, manual 302 header-preserving redirects, transparent
//! `401`/`403`/`410` link re-resolution, and seek cancellation.
//!
//! Flutter (and external players like PotPlayer / MPV / MX Player) never talk to
//! the remote host directly: they stream from `127.0.0.1:<ephemeral>` guarded by
//! a per-process random token.
//!
//! **axum 0.8 syntax**: path parameters use braces (`/stream/{token}/{session_id}`).

pub mod pairing;

use std::collections::{HashMap, VecDeque};
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::Duration;

use async_trait::async_trait;
use axum::body::Body;
use axum::extract::{Path, State};
use axum::http::{HeaderMap, HeaderName, HeaderValue, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::Router;
use bytes::Bytes;
use tokio::net::TcpListener;
use tokio::sync::{Mutex as AsyncMutex, Notify, RwLock};
use uuid::Uuid;

use crate::error::{CoreError, CoreResult};
use crate::models::ResolvedStream;

/// Response headers that are safe to forward to the player.
/// Maximum concurrent proxy sessions retained in RAM (oldest evicted FIFO).
const MAX_ACTIVE_SESSIONS: usize = 64;

const FORWARDED_HEADERS: [&str; 5] = [
    "content-type",
    "content-length",
    "content-range",
    "accept-ranges",
    "etag",
];

/// Tunable configuration for the local proxy's sliding-window cache.
#[derive(Debug, Clone)]
pub struct ProxyConfig {
    /// Fixed cache block size in bytes (default: 512 KiB).
    pub block_size: usize,
    /// Hard memory ceiling per session cache (default: 32 MiB; cap to 16 MiB on TV).
    pub max_cache_bytes: usize,
    /// Number of sequential blocks to prefetch ahead of the active read cursor.
    pub read_ahead_blocks: usize,
    /// Maximum manual redirect hops (preserving custom headers across cross-origin 302s).
    pub max_redirects: usize,
}

impl Default for ProxyConfig {
    fn default() -> Self {
        Self {
            block_size: 512 * 1024,
            max_cache_bytes: 32 * 1024 * 1024,
            read_ahead_blocks: 3,
            max_redirects: 5,
        }
    }
}

/// Callback used by the proxy to transparently refresh an expired 302 direct link
/// when upstream responds with `401`, `403`, or `410`.
#[async_trait]
pub trait StreamResolver: Send + Sync {
    async fn resolve(&self) -> CoreResult<ResolvedStream>;

    /// Optional direct byte-range read for non-HTTP upstreams (e.g. SMB 3.1.1).
    async fn read_range(&self, _offset: u64, _length: usize) -> CoreResult<Option<Bytes>> {
        Ok(None)
    }
}

/// Bounded FIFO/RingBuffer block cache with in-flight deduplication.
struct BlockCache {
    max_blocks: usize,
    blocks: HashMap<u64, Bytes>,
    order: VecDeque<u64>,
    in_flight: HashMap<u64, Arc<Notify>>,
    content_type: Option<String>,
    etag: Option<String>,
}

impl BlockCache {
    fn new(max_blocks: usize) -> Self {
        Self {
            max_blocks: max_blocks.max(2),
            blocks: HashMap::new(),
            order: VecDeque::new(),
            in_flight: HashMap::new(),
            content_type: None,
            etag: None,
        }
    }

    fn get(&self, block_idx: u64) -> Option<Bytes> {
        self.blocks.get(&block_idx).cloned()
    }

    fn insert(&mut self, block_idx: u64, data: Bytes) {
        if !self.blocks.contains_key(&block_idx) {
            while self.blocks.len() >= self.max_blocks {
                if let Some(evicted) = self.order.pop_front() {
                    self.blocks.remove(&evicted);
                } else {
                    break;
                }
            }
            self.order.push_back(block_idx);
        }
        self.blocks.insert(block_idx, data);
    }
}

struct ProxySession {
    resolved: RwLock<(ResolvedStream, u64)>,
    resolver: Option<Arc<dyn StreamResolver>>,
    allow_insecure_tls: bool,
    re_resolve_lock: AsyncMutex<()>,
    cache: AsyncMutex<BlockCache>,
    last_block: AtomicU64,
    seek_generation: AtomicU64,
}

impl ProxySession {
    fn new(
        resolved: ResolvedStream,
        resolver: Option<Arc<dyn StreamResolver>>,
        max_blocks: usize,
        allow_insecure_tls: bool,
    ) -> Self {
        Self {
            resolved: RwLock::new((resolved, 1)),
            resolver,
            allow_insecure_tls,
            re_resolve_lock: AsyncMutex::new(()),
            cache: AsyncMutex::new(BlockCache::new(max_blocks)),
            last_block: AtomicU64::new(u64::MAX),
            seek_generation: AtomicU64::new(0),
        }
    }

    async fn current_stream(&self) -> (ResolvedStream, u64) {
        self.resolved.read().await.clone()
    }

    /// Singleflight re-resolution of an expired direct link.
    async fn refresh_stream(&self, failed_epoch: u64) -> CoreResult<(ResolvedStream, u64)> {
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
struct ProxyState {
    access_token: String,
    sessions: Arc<RwLock<HashMap<String, Arc<ProxySession>>>>,
    client: reqwest::Client,
    insecure_client: reqwest::Client,
    config: ProxyConfig,
    runtime: tokio::runtime::Handle,
}

/// A running loopback proxy.
pub struct LocalProxyServer {
    port: u16,
    access_token: String,
    sessions: Arc<RwLock<HashMap<String, Arc<ProxySession>>>>,
    session_order: Arc<AsyncMutex<VecDeque<String>>>,
    config: ProxyConfig,
    max_cache_bytes: Arc<AtomicUsize>,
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
        Self::start_with_client_and_config(
            runtime,
            build_proxy_client(false),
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
        let listener = TcpListener::bind("127.0.0.1:0")
            .await
            .map_err(|e| CoreError::Io(format!("failed to bind proxy listener: {e}")))?;
        let port = listener
            .local_addr()
            .map_err(|e| CoreError::Io(format!("failed to read proxy port: {e}")))?
            .port();
        let access_token = Uuid::new_v4().simple().to_string();
        let sessions: Arc<RwLock<HashMap<String, Arc<ProxySession>>>> =
            Arc::new(RwLock::new(HashMap::new()));

        let state = ProxyState {
            access_token: access_token.clone(),
            sessions: Arc::clone(&sessions),
            client,
            insecure_client: build_proxy_client(true),
            config: config.clone(),
            runtime: runtime.clone(),
        };
        let app = Router::new()
            .route(
                "/stream/{token}/{session_id}",
                get(handle_stream).head(handle_head),
            )
            .with_state(state);

        let handle = runtime.clone();
        drop(handle.spawn(async move {
            let _ = axum::serve(listener, app).await;
        }));

        let max_cache_bytes = Arc::new(AtomicUsize::new(config.max_cache_bytes));
        Ok(Self {
            port,
            access_token,
            sessions,
            session_order: Arc::new(AsyncMutex::new(VecDeque::new())),
            config,
            max_cache_bytes,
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

    /// Registers a static resolved stream and returns the loopback URL to play it.
    pub async fn register_stream(&self, resolved: ResolvedStream) -> String {
        self.register_session(resolved, None, false).await
    }

    /// Registers a stream with a [`StreamResolver`] for transparent 401/403/410 link refresh.
    pub async fn register_resolvable_stream(
        &self,
        resolved: ResolvedStream,
        resolver: Arc<dyn StreamResolver>,
    ) -> String {
        self.register_session(resolved, Some(resolver), false).await
    }

    /// Registers a resolvable stream with explicit TLS verification preference
    /// (so self-signed HTTPS NAS servers stream cleanly through the loopback proxy).
    pub async fn register_resolvable_stream_with_tls(
        &self,
        resolved: ResolvedStream,
        resolver: Arc<dyn StreamResolver>,
        allow_insecure_tls: bool,
    ) -> String {
        self.register_session(resolved, Some(resolver), allow_insecure_tls)
            .await
    }

    async fn register_session(
        &self,
        resolved: ResolvedStream,
        resolver: Option<Arc<dyn StreamResolver>>,
        allow_insecure_tls: bool,
    ) -> String {
        let session_id = Uuid::new_v4().simple().to_string();
        let max_bytes = self.max_cache_bytes.load(Ordering::SeqCst);
        let max_blocks = (max_bytes / self.config.block_size.max(1)).max(2);
        let session = Arc::new(ProxySession::new(
            resolved,
            resolver,
            max_blocks,
            allow_insecure_tls,
        ));
        {
            let mut order = self.session_order.lock().await;
            let mut map = self.sessions.write().await;
            map.insert(session_id.clone(), session);
            order.push_back(session_id.clone());
            while order.len() > MAX_ACTIVE_SESSIONS {
                if let Some(evicted) = order.pop_front() {
                    map.remove(&evicted);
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

    /// Number of currently registered sessions (used by tests / diagnostics).
    pub async fn session_count(&self) -> usize {
        self.sessions.read().await.len()
    }
}

fn build_proxy_client(allow_insecure_tls: bool) -> reqwest::Client {
    reqwest::Client::builder()
        .redirect(reqwest::redirect::Policy::none())
        .connect_timeout(Duration::from_secs(15))
        .read_timeout(Duration::from_secs(20))
        .danger_accept_invalid_certs(allow_insecure_tls)
        .user_agent(concat!("Orbis-Proxy/", env!("CARGO_PKG_VERSION")))
        .build()
        .unwrap_or_default()
}

/// Sends an upstream request while manually following 301/302/303/307/308 redirects so
/// custom headers (`User-Agent`, `Referer`, `Authorization`) are never stripped cross-origin.
async fn send_preserving_headers(
    client: &reqwest::Client,
    method: reqwest::Method,
    resolved: &ResolvedStream,
    range_header: Option<&str>,
    max_redirects: usize,
) -> Result<reqwest::Response, reqwest::Error> {
    let mut current_url = resolved.url.clone();
    for _ in 0..=max_redirects {
        let mut req = client.request(method.clone(), &current_url);
        for h in &resolved.headers {
            req = req.header(h.name.as_str(), h.value.as_str());
        }
        if let Some(range) = range_header {
            req = req.header(reqwest::header::RANGE, range);
        }
        let resp = req.send().await?;
        if matches!(resp.status().as_u16(), 301 | 302 | 303 | 307 | 308) {
            if let Some(loc) = resp
                .headers()
                .get(reqwest::header::LOCATION)
                .and_then(|v| v.to_str().ok())
            {
                if let Ok(base) = url::Url::parse(&current_url) {
                    if let Ok(next) = base.join(loc) {
                        current_url = next.to_string();
                        continue;
                    }
                }
            }
        }
        return Ok(resp);
    }
    let mut req = client.request(method, &current_url);
    for h in &resolved.headers {
        req = req.header(h.name.as_str(), h.value.as_str());
    }
    if let Some(range) = range_header {
        req = req.header(reqwest::header::RANGE, range);
    }
    req.send().await
}

/// Sends an upstream request and performs a single transparent re-resolution retry
/// if upstream returns `401`, `403`, or `410` and a [`StreamResolver`] is present.
async fn send_with_refresh(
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
    .map_err(|e| format!("upstream request failed: {e}"))?;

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
            .map_err(|e| format!("upstream retry failed: {e}"));
        }
    }
    Ok(resp)
}

/// RAII guard that guarantees `block_idx` is ALWAYS removed from `cache.in_flight`
/// and waiters are woken even if the HTTP client disconnects or seeks away mid-fetch.
struct InFlightGuard {
    runtime: tokio::runtime::Handle,
    session: Arc<ProxySession>,
    block_idx: u64,
    disarmed: bool,
}

impl Drop for InFlightGuard {
    fn drop(&mut self) {
        if self.disarmed {
            return;
        }
        let session = Arc::clone(&self.session);
        let block_idx = self.block_idx;
        self.runtime.spawn(async move {
            let mut cache = session.cache.lock().await;
            if let Some(notify) = cache.in_flight.remove(&block_idx) {
                notify.notify_waiters();
            }
        });
    }
}

/// Fetches a single aligned block `[block_idx * block_size .. block_end]` from cache or upstream,
/// coalescing concurrent callers for the same block.
async fn fetch_block(
    state: &ProxyState,
    session: &Arc<ProxySession>,
    block_idx: u64,
    total_len: u64,
) -> Result<Bytes, String> {
    let block_size = state.config.block_size.max(1) as u64;
    let start = block_idx * block_size;
    if start >= total_len {
        return Ok(Bytes::new());
    }
    let end = (start + block_size - 1).min(total_len - 1);

    loop {
        let waiter = {
            let mut cache = session.cache.lock().await;
            if let Some(hit) = cache.get(block_idx) {
                return Ok(hit);
            }
            if let Some(existing) = cache.in_flight.get(&block_idx) {
                Some(Arc::clone(existing))
            } else {
                cache.in_flight.insert(block_idx, Arc::new(Notify::new()));
                None
            }
        };

        if let Some(notify) = waiter {
            notify.notified().await;
            continue;
        }

        // We own the fetch slot for `block_idx`. Ensure cancellation/drop never leaks it!
        let mut _in_flight_guard = InFlightGuard {
            runtime: state.runtime.clone(),
            session: Arc::clone(session),
            block_idx,
            disarmed: false,
        };
        let range = format!("bytes={start}-{end}");
        let result = async {
            let (resolved_now, _) = session.current_stream().await;
            let want_len = (end.saturating_sub(start) + 1) as usize;
            if let Some(resolver) = &session.resolver {
                match resolver.read_range(start, want_len).await {
                    Ok(Some(bytes)) => {
                        let mime = guess_mime_from_url(&resolved_now.url).to_string();
                        return Ok((bytes, Some(mime), None));
                    }
                    Ok(None) => {}
                    Err(e) => {
                        return Err(format!(
                            "direct range read failed for block {block_idx}: {e}"
                        ))
                    }
                }
            }
            if is_direct_non_http_stream(&resolved_now.url) {
                return Err(format!(
                    "direct stream reader unavailable for non-HTTP URL: {}",
                    resolved_now.url
                ));
            }
            let resp =
                send_with_refresh(state, session, reqwest::Method::GET, Some(&range)).await?;
            let status = resp.status().as_u16();
            if status == 200 && start > 0 {
                return Err(format!(
                    "upstream ignored Range header (returned 200 OK for offset {start})"
                ));
            }
            if status != 206 && status != 200 {
                return Err(format!("upstream returned {status} for block {block_idx}"));
            }
            let ct = resp
                .headers()
                .get(reqwest::header::CONTENT_TYPE)
                .and_then(|v| v.to_str().ok())
                .map(|v| v.to_string());
            let etag = resp
                .headers()
                .get(reqwest::header::ETAG)
                .and_then(|v| v.to_str().ok())
                .map(|v| v.to_string());
            let mut bytes = resp
                .bytes()
                .await
                .map_err(|e| format!("failed reading block {block_idx}: {e}"))?;
            if status == 200 && bytes.len() > want_len {
                bytes = bytes.slice(0..want_len);
            }
            Ok((bytes, ct, etag))
        }
        .await;

        _in_flight_guard.disarmed = true;
        let mut cache = session.cache.lock().await;
        let notify = cache.in_flight.remove(&block_idx);
        match result {
            Ok((bytes, ct, etag)) => {
                if cache.content_type.is_none() {
                    cache.content_type = ct;
                }
                if cache.etag.is_none() {
                    cache.etag = etag;
                }
                cache.insert(block_idx, bytes.clone());
                if let Some(n) = notify {
                    n.notify_waiters();
                }
                return Ok(bytes);
            }
            Err(err) => {
                if let Some(n) = notify {
                    n.notify_waiters();
                }
                return Err(err);
            }
        }
    }
}

/// Spawns read-ahead prefetch tasks for `start_block..` tied to `generation`.
/// If the player seeks elsewhere, `seek_generation` advances and stale prefetches abort.
fn spawn_read_ahead(
    state: ProxyState,
    session: Arc<ProxySession>,
    first_ahead_block: u64,
    total_len: u64,
    generation: u64,
) {
    let block_size = state.config.block_size.max(1) as u64;
    let last_file_block = (total_len.saturating_sub(1)) / block_size;
    let ahead = state.config.read_ahead_blocks as u64;
    for offset in 0..ahead {
        let target_block = first_ahead_block + offset;
        if target_block > last_file_block {
            break;
        }
        let st = state.clone();
        let sess = Arc::clone(&session);
        state.runtime.spawn(async move {
            if sess.seek_generation.load(Ordering::SeqCst) != generation {
                return;
            }
            let already_cached = sess.cache.lock().await.get(target_block).is_some();
            if already_cached {
                return;
            }
            if sess.seek_generation.load(Ordering::SeqCst) != generation {
                return;
            }
            let _ = fetch_block(&st, &sess, target_block, total_len).await;
        });
    }
}

/// Parses an HTTP `Range: bytes=start-[end]` header into inclusive `(start, end)`.
fn parse_byte_range(raw: &str, total_len: u64) -> Option<(u64, u64)> {
    if total_len == 0 {
        return None;
    }
    let spec = raw.trim().strip_prefix("bytes=")?;
    let first = spec.split(',').next()?.trim();
    let (s, e) = first.split_once('-')?;
    if s.is_empty() {
        // Suffix range `bytes=-N`
        let suffix: u64 = e.trim().parse().ok()?;
        let start = total_len.saturating_sub(suffix);
        return Some((start, total_len - 1));
    }
    let start: u64 = s.trim().parse().ok()?;
    if start >= total_len {
        return None;
    }
    let end = if e.trim().is_empty() {
        total_len - 1
    } else {
        e.trim().parse::<u64>().ok()?.min(total_len - 1)
    };
    if end < start {
        return None;
    }
    Some((start, end))
}

fn guess_mime_from_url(url: &str) -> &'static str {
    let lower = url.to_ascii_lowercase();
    if lower.ends_with(".mp4") || lower.ends_with(".m4v") {
        "video/mp4"
    } else if lower.ends_with(".mkv") {
        "video/x-matroska"
    } else if lower.ends_with(".webm") {
        "video/webm"
    } else if lower.ends_with(".avi") {
        "video/x-msvideo"
    } else if lower.ends_with(".mov") {
        "video/quicktime"
    } else if lower.ends_with(".ts") || lower.ends_with(".m2ts") {
        "video/mp2t"
    } else if lower.ends_with(".mp3") {
        "audio/mpeg"
    } else if lower.ends_with(".flac") {
        "audio/flac"
    } else if lower.ends_with(".wav") {
        "audio/wav"
    } else if lower.ends_with(".jpg") || lower.ends_with(".jpeg") {
        "image/jpeg"
    } else if lower.ends_with(".png") {
        "image/png"
    } else if lower.ends_with(".webp") {
        "image/webp"
    } else if lower.ends_with(".gif") {
        "image/gif"
    } else if lower.ends_with(".srt") || lower.ends_with(".ass") || lower.ends_with(".vtt") {
        "text/plain; charset=utf-8"
    } else {
        "application/octet-stream"
    }
}

fn is_direct_non_http_stream(url: &str) -> bool {
    !(url.starts_with("http://") || url.starts_with("https://"))
}

/// `HEAD /stream/{token}/{session_id}` — returns metadata headers without body.
async fn handle_head(
    State(state): State<ProxyState>,
    Path((token, session_id)): Path<(String, String)>,
) -> Response {
    if token != state.access_token {
        return StatusCode::FORBIDDEN.into_response();
    }
    let session = {
        let sessions = state.sessions.read().await;
        match sessions.get(&session_id) {
            Some(s) => Arc::clone(s),
            None => return StatusCode::NOT_FOUND.into_response(),
        }
    };

    let (resolved, _) = session.current_stream().await;
    if is_direct_non_http_stream(&resolved.url) {
        let mut response = Response::new(Body::empty());
        *response.status_mut() = StatusCode::OK;
        if let Some(len) = resolved.content_length {
            if let Ok(v) = HeaderValue::from_str(&len.max(0).to_string()) {
                response
                    .headers_mut()
                    .insert(axum::http::header::CONTENT_LENGTH, v);
            }
        }
        response.headers_mut().insert(
            axum::http::header::ACCEPT_RANGES,
            HeaderValue::from_static("bytes"),
        );
        response.headers_mut().insert(
            axum::http::header::CONTENT_TYPE,
            HeaderValue::from_static(guess_mime_from_url(&resolved.url)),
        );
        return response;
    }

    let upstream = match send_with_refresh(&state, &session, reqwest::Method::HEAD, None).await {
        Ok(r) => r,
        Err(msg) => return (StatusCode::BAD_GATEWAY, Body::from(msg)).into_response(),
    };
    let status =
        StatusCode::from_u16(upstream.status().as_u16()).unwrap_or(StatusCode::BAD_GATEWAY);
    let mut response = Response::new(Body::empty());
    *response.status_mut() = status;
    copy_forwarded_headers(upstream.headers(), response.headers_mut());
    response
}

/// `GET /stream/{token}/{session_id}` — serves via sliding-window read-ahead cache
/// for multi-block Range streams, or streams directly with 302/403 protection.
async fn handle_stream(
    State(state): State<ProxyState>,
    Path((token, session_id)): Path<(String, String)>,
    headers: HeaderMap,
) -> Response {
    if token != state.access_token {
        return StatusCode::FORBIDDEN.into_response();
    }

    let session = {
        let sessions = state.sessions.read().await;
        match sessions.get(&session_id) {
            Some(s) => Arc::clone(s),
            None => return StatusCode::NOT_FOUND.into_response(),
        }
    };

    let (resolved, _) = session.current_stream().await;
    let range_str = headers
        .get(axum::http::header::RANGE)
        .and_then(|v| v.to_str().ok());

    // Direct non-HTTP streams (e.g. SMB 3.1.1) MUST always be served via the
    // direct-range BlockCache path (never fall through to reqwest HTTP).
    if is_direct_non_http_stream(&resolved.url) {
        let total_len = resolved.content_length.unwrap_or(0).max(0) as u64;
        if total_len == 0 {
            let mut resp = Response::new(Body::empty());
            *resp.status_mut() = StatusCode::OK;
            resp.headers_mut().insert(
                axum::http::header::CONTENT_LENGTH,
                HeaderValue::from_static("0"),
            );
            resp.headers_mut().insert(
                axum::http::header::CONTENT_TYPE,
                HeaderValue::from_static(guess_mime_from_url(&resolved.url)),
            );
            return resp;
        }
        let block_size = state.config.block_size.max(1) as u64;
        if let Some(raw_range) = range_str {
            if let Some((req_start, req_end)) = parse_byte_range(raw_range, total_len) {
                return serve_from_window_cache(
                    state, session, req_start, req_end, total_len, block_size,
                )
                .await;
            }
            return StatusCode::RANGE_NOT_SATISFIABLE.into_response();
        }
        let mut resp =
            serve_from_window_cache(state, session, 0, total_len - 1, total_len, block_size).await;
        // Full-body GET without Range header should return 200 OK instead of 206.
        if resp.status() == StatusCode::PARTIAL_CONTENT {
            *resp.status_mut() = StatusCode::OK;
            resp.headers_mut().remove(axum::http::header::CONTENT_RANGE);
        }
        return resp;
    }

    // Activate sliding-window RingBuffer cache when file spans multiple blocks and Range is requested.
    if let (Some(raw_range), Some(total_i64)) = (range_str, resolved.content_length) {
        let total_len = total_i64.max(0) as u64;
        let block_size = state.config.block_size.max(1) as u64;
        if resolved.accept_ranges && total_len > block_size {
            if let Some((req_start, req_end)) = parse_byte_range(raw_range, total_len) {
                return serve_from_window_cache(
                    state, session, req_start, req_end, total_len, block_size,
                )
                .await;
            }
            return StatusCode::RANGE_NOT_SATISFIABLE.into_response();
        }
    }

    // Pass-through path (full-body GET or sub-block Range) with manual redirect & 401/403/410 refresh.
    let upstream = match send_with_refresh(&state, &session, reqwest::Method::GET, range_str).await
    {
        Ok(response) => response,
        Err(msg) => {
            return (StatusCode::BAD_GATEWAY, Body::from(msg)).into_response();
        }
    };

    let status =
        StatusCode::from_u16(upstream.status().as_u16()).unwrap_or(StatusCode::BAD_GATEWAY);
    let upstream_headers = upstream.headers().clone();

    let mut response = Response::new(Body::from_stream(upstream.bytes_stream()));
    *response.status_mut() = status;
    copy_forwarded_headers(&upstream_headers, response.headers_mut());
    response
}

async fn serve_from_window_cache(
    state: ProxyState,
    session: Arc<ProxySession>,
    req_start: u64,
    req_end: u64,
    total_len: u64,
    block_size: u64,
) -> Response {
    let start_block = req_start / block_size;
    let end_block = req_end / block_size;

    // Detect seeks outside the current sliding window and cancel obsolete read-ahead tasks.
    let prev_block = session.last_block.swap(start_block, Ordering::SeqCst);
    let window = state.config.read_ahead_blocks as u64 + 2;
    let is_seek = prev_block != u64::MAX
        && (start_block < prev_block || start_block > prev_block.saturating_add(window));
    let generation = if is_seek {
        session.seek_generation.fetch_add(1, Ordering::SeqCst) + 1
    } else {
        session.seek_generation.load(Ordering::SeqCst)
    };

    // Prefetch upcoming blocks asynchronously.
    spawn_read_ahead(
        state.clone(),
        Arc::clone(&session),
        end_block + 1,
        total_len,
        generation,
    );

    // Fetch the first block synchronously so we can fail cleanly with 502 if upstream is down
    // and populate Content-Type / ETag headers accurately.
    let first_block = match fetch_block(&state, &session, start_block, total_len).await {
        Ok(b) => b,
        Err(err) => return (StatusCode::BAD_GATEWAY, Body::from(err)).into_response(),
    };

    let (content_type, etag) = {
        let cache = session.cache.lock().await;
        let (resolved_now, _) = session.current_stream().await;
        let ct = cache
            .content_type
            .clone()
            .or_else(|| Some(guess_mime_from_url(&resolved_now.url).to_string()));
        (ct, cache.etag.clone())
    };

    let response_len = req_end - req_start + 1;
    let stream = futures_util::stream::unfold(
        (start_block, Some(first_block), state, session),
        move |(cur_block, preloaded, st, sess)| async move {
            if cur_block > end_block {
                return None;
            }
            let block_data = match preloaded {
                Some(b) => b,
                None => match fetch_block(&st, &sess, cur_block, total_len).await {
                    Ok(b) => b,
                    Err(err) => {
                        return Some((
                            Err(std::io::Error::other(err)),
                            (end_block + 1, None, st, sess),
                        ));
                    }
                },
            };
            let block_start = cur_block * block_size;
            let slice_start = req_start.saturating_sub(block_start) as usize;
            let slice_end = ((req_end - block_start + 1) as usize).min(block_data.len());
            let chunk = if slice_start < slice_end {
                block_data.slice(slice_start..slice_end)
            } else {
                Bytes::new()
            };
            Some((Ok(chunk), (cur_block + 1, None, st, sess)))
        },
    );

    let mut response = Response::new(Body::from_stream(stream));
    *response.status_mut() = StatusCode::PARTIAL_CONTENT;
    let headers = response.headers_mut();
    if let Ok(v) = HeaderValue::from_str(&format!("bytes {req_start}-{req_end}/{total_len}")) {
        headers.insert(axum::http::header::CONTENT_RANGE, v);
    }
    if let Ok(v) = HeaderValue::from_str(&response_len.to_string()) {
        headers.insert(axum::http::header::CONTENT_LENGTH, v);
    }
    headers.insert(
        axum::http::header::ACCEPT_RANGES,
        HeaderValue::from_static("bytes"),
    );
    if let Some(ct) = content_type.and_then(|s| HeaderValue::from_str(&s).ok()) {
        headers.insert(axum::http::header::CONTENT_TYPE, ct);
    }
    if let Some(et) = etag.and_then(|s| HeaderValue::from_str(&s).ok()) {
        headers.insert(axum::http::header::ETAG, et);
    }
    response
}

fn copy_forwarded_headers(src: &reqwest::header::HeaderMap, dst: &mut HeaderMap) {
    for name in FORWARDED_HEADERS {
        if let Some(value) = src.get(name) {
            if let (Ok(header_name), Ok(header_value)) = (
                HeaderName::from_bytes(name.as_bytes()),
                HeaderValue::from_bytes(value.as_bytes()),
            ) {
                dst.insert(header_name, header_value);
            }
        }
    }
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

    #[test]
    fn parses_standard_and_suffix_byte_ranges() {
        assert_eq!(parse_byte_range("bytes=0-9", 100), Some((0, 9)));
        assert_eq!(parse_byte_range("bytes=50-", 100), Some((50, 99)));
        assert_eq!(parse_byte_range("bytes=50-500", 100), Some((50, 99)));
        assert_eq!(parse_byte_range("bytes=-10", 100), Some((90, 99)));
        assert_eq!(parse_byte_range("bytes=100-110", 100), None);
    }
}
