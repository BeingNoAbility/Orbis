//! High-throughput local HTTP streaming proxy with sliding-window RingBuffer
//! read-ahead cache, manual 302 header-preserving (cross-origin auth-safe)
//! redirects, transparent `401`/`403`/`410` link re-resolution, and seek
//! cancellation.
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
use bytes::{Bytes, BytesMut};
use futures_util::StreamExt;
use tokio::net::TcpListener;
use tokio::sync::{watch, Mutex as AsyncMutex, RwLock};
use uuid::Uuid;

use crate::error::{CoreError, CoreResult};
use crate::models::ResolvedStream;

/// Maximum concurrent media proxy sessions retained in RAM (oldest evicted FIFO).
const MAX_MEDIA_SESSIONS: usize = 32;

/// Maximum number of active media sessions allowed to retain warm block caches
/// simultaneously (older media sessions clear their RAM blocks on eviction while
/// keeping metadata alive so paused players can still resume cleanly).
const MAX_WARM_MEDIA_CACHES: usize = 2;

/// Maximum concurrent lightweight passthrough sessions (images, covers, subtitles).
/// Kept in an isolated pool so browsing galleries can NEVER evict an active video/audio stream.
const MAX_PASSTHROUGH_SESSIONS: usize = 256;

/// Hard memory cap (16 MiB) for buffering external text subtitles during automatic
/// non-UTF-8 -> UTF-8 transcoding; larger files transparently fall back to raw streaming.
pub const MAX_SUBTITLE_TRANSCODE_BYTES: usize = 16 * 1024 * 1024;

/// Global RAM ceiling across all cached transcoded subtitle sessions (32 MiB; clamped to
/// `max_cache_bytes` on low-RAM TV devices).
const MAX_GLOBAL_SUBTITLE_CACHE_BYTES: usize = 32 * 1024 * 1024;

/// Prefix sample size (64 KiB) used to detect legacy subtitle charsets before performing
/// a single full decode pass.
const SUBTITLE_DETECT_SAMPLE_BYTES: usize = 64 * 1024;

/// Response headers that are safe to forward to the player.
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
    /// passthrough pool with automatic non-UTF-8 (`UTF-16`/`GB18030`/`Big5`/`Shift-JIS`/`Windows-1252`)
    /// to UTF-8 transcoding (capped at [`MAX_SUBTITLE_TRANSCODE_BYTES`]).
    SubtitleText,
}

#[derive(Clone)]
struct TranscodedSubtitle {
    bytes: Bytes,
    content_type: String,
}

/// Global byte-bounded FIFO cache for transcoded external text subtitles.
#[derive(Default)]
struct SubtitleCachePool {
    entries: HashMap<String, TranscodedSubtitle>,
    order: VecDeque<String>,
    total_bytes: usize,
}

impl SubtitleCachePool {
    fn get(&self, session_id: &str) -> Option<TranscodedSubtitle> {
        self.entries.get(session_id).cloned()
    }

    fn insert(&mut self, session_id: String, sub: TranscodedSubtitle, max_total_bytes: usize) {
        let entry_len = sub.bytes.len();
        if entry_len > max_total_bytes {
            return;
        }
        if let Some(prev) = self.entries.remove(&session_id) {
            self.total_bytes = self.total_bytes.saturating_sub(prev.bytes.len());
            self.order.retain(|k| k != &session_id);
        }
        while self.total_bytes.saturating_add(entry_len) > max_total_bytes {
            let Some(oldest) = self.order.pop_front() else {
                break;
            };
            if let Some(evicted) = self.entries.remove(&oldest) {
                self.total_bytes = self.total_bytes.saturating_sub(evicted.bytes.len());
            }
        }
        self.total_bytes = self.total_bytes.saturating_add(entry_len);
        self.order.push_back(session_id.clone());
        self.entries.insert(session_id, sub);
    }

    fn remove(&mut self, session_id: &str) {
        if let Some(prev) = self.entries.remove(session_id) {
            self.total_bytes = self.total_bytes.saturating_sub(prev.bytes.len());
            self.order.retain(|k| k != session_id);
        }
    }
}

/// Callback used by the proxy to transparently refresh an expired 302 direct link
/// when upstream responds with `401`, `403`, or `410`.
#[async_trait]
pub trait StreamResolver: Send + Sync {
    async fn resolve(&self) -> CoreResult<ResolvedStream>;
}

type InFlightValue = Option<Result<Bytes, String>>;

/// Bounded FIFO/RingBuffer block cache with deadlock-free `watch` in-flight coalescing.
struct BlockCache {
    max_blocks: usize,
    blocks: HashMap<u64, Bytes>,
    order: VecDeque<u64>,
    in_flight: HashMap<u64, (u64, watch::Sender<InFlightValue>)>,
    next_in_flight_id: u64,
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
            next_in_flight_id: 1,
            content_type: None,
            etag: None,
        }
    }

    fn get(&self, block_idx: u64) -> Option<Bytes> {
        self.blocks.get(&block_idx).cloned()
    }

    fn has_or_in_flight(&self, block_idx: u64) -> bool {
        self.blocks.contains_key(&block_idx) || self.in_flight.contains_key(&block_idx)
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

    fn clear_blocks(&mut self) {
        self.blocks.clear();
        self.order.clear();
    }
}

struct ProxySession {
    kind: StreamKind,
    resolved: RwLock<(ResolvedStream, u64)>,
    resolver: Option<Arc<dyn StreamResolver>>,
    allow_insecure_tls: bool,
    re_resolve_lock: AsyncMutex<()>,
    cache: AsyncMutex<BlockCache>,
    subtitle_fetch_lock: AsyncMutex<()>,
    last_block: AtomicU64,
    seek_generation: AtomicU64,
    /// Broadcasts seek generation advances so in-flight background prefetches abort immediately.
    seek_watch: watch::Sender<u64>,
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
    media_sessions: Arc<RwLock<HashMap<String, Arc<ProxySession>>>>,
    passthrough_sessions: Arc<RwLock<HashMap<String, Arc<ProxySession>>>>,
    subtitle_cache_pool: Arc<AsyncMutex<SubtitleCachePool>>,
    max_cache_bytes: Arc<AtomicUsize>,
    client: reqwest::Client,
    insecure_client: reqwest::Client,
    config: ProxyConfig,
    runtime: tokio::runtime::Handle,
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

    fn subtitle_cache_budget(&self) -> usize {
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
}

impl std::fmt::Debug for LocalProxyServer {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("LocalProxyServer")
            .field("port", &self.port)
            .finish_non_exhaustive()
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
            build_proxy_client(false),
            build_proxy_client(true),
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
        Self::start_with_clients_and_config(runtime, client, build_proxy_client(true), config).await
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

        let handle = runtime.clone();
        drop(handle.spawn(async move {
            let _ = axum::serve(listener, app).await;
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

    /// Registers a resolvable media stream with explicit TLS verification preference
    /// (so self-signed HTTPS NAS servers stream cleanly through the loopback proxy).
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
                    // Keep total RAM strictly bounded: on low-RAM TV targets (<= 16 MiB cap),
                    // retain only 1 warm media cache so aggregate usage stays <= 16 MiB.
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

    /// Total number of currently registered sessions across both pools (used by tests/diagnostics).
    pub async fn session_count(&self) -> usize {
        self.media_sessions.read().await.len() + self.passthrough_sessions.read().await.len()
    }

    /// Number of currently registered media sessions (used by tests/diagnostics).
    pub async fn media_session_count(&self) -> usize {
        self.media_sessions.read().await.len()
    }
}

pub(crate) fn build_proxy_client(allow_insecure_tls: bool) -> reqwest::Client {
    reqwest::Client::builder()
        .redirect(reqwest::redirect::Policy::none())
        // Disable automatic `Accept-Encoding: gzip` so upstream servers preserve exact
        // byte `Content-Length` and Range offsets for compressible files (.srt/.txt/.pdf/.epub).
        .no_gzip()
        .connect_timeout(Duration::from_secs(15))
        .read_timeout(Duration::from_secs(20))
        .danger_accept_invalid_certs(allow_insecure_tls)
        .user_agent(concat!("Orbis-Proxy/", env!("CARGO_PKG_VERSION")))
        .build()
        .unwrap_or_default()
}

fn is_sensitive_auth_header(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    matches!(
        lower.as_str(),
        "authorization" | "proxy-authorization" | "cookie"
    )
}

/// Sends an upstream request while manually following `301`/`302`/`303`/`307`/`308`
/// redirects.
///
/// Security & compatibility rule:
/// * Same-origin hops preserve **all** headers (including WebDAV Basic Auth).
/// * Cross-origin hops automatically strip `Authorization`, `Proxy-Authorization`,
///   and `Cookie` (preventing credential leaks to third-party CDNs and preventing
///   S3/OSS `400 InvalidArgument` conflicts with signed URLs), while preserving
///   explicit anti-hotlink headers (`User-Agent`, `Referer`, custom tokens).
pub(crate) async fn send_preserving_headers(
    client: &reqwest::Client,
    method: reqwest::Method,
    resolved: &ResolvedStream,
    range_header: Option<&str>,
    max_redirects: usize,
) -> Result<reqwest::Response, reqwest::Error> {
    let initial_origin = url::Url::parse(&resolved.url).ok().map(|u| u.origin());
    let mut current_url = resolved.url.clone();

    for hop in 0..=max_redirects {
        let same_origin = if hop == 0 {
            true
        } else {
            match (
                &initial_origin,
                url::Url::parse(&current_url).ok().map(|u| u.origin()),
            ) {
                (Some(a), Some(b)) => *a == b,
                _ => false,
            }
        };

        let mut req = client.request(method.clone(), &current_url);
        for h in &resolved.headers {
            if !same_origin && is_sensitive_auth_header(&h.name) {
                continue;
            }
            req = req.header(h.name.as_str(), h.value.as_str());
        }
        if let Some(range) = range_header {
            req = req.header(reqwest::header::RANGE, range);
        }
        let resp = req.send().await?;
        if hop < max_redirects && matches!(resp.status().as_u16(), 301 | 302 | 303 | 307 | 308) {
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

    // Unreachable because `hop == max_redirects` always returns above,
    // kept as a defensive fallback.
    client.request(method, &current_url).send().await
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
    .map_err(|e| format!("upstream request failed: {}", e.without_url()))?;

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
            .map_err(|e| format!("upstream retry failed: {}", e.without_url()));
        }
    }
    Ok(resp)
}

const ABORTED_MARKER: &str = "__orbis_inflight_aborted__";

/// RAII guard that guarantees waiters are woken synchronously on cancellation
/// (via `watch::Sender`) and the matching `in_flight` entry is always removed.
struct InFlightGuard {
    runtime: tokio::runtime::Handle,
    session: Arc<ProxySession>,
    block_idx: u64,
    owner_id: u64,
    tx: Option<watch::Sender<InFlightValue>>,
}

impl Drop for InFlightGuard {
    fn drop(&mut self) {
        if let Some(tx) = self.tx.take() {
            // Wake every subscribed waiter immediately without needing an async task first.
            let _ = tx.send(Some(Err(ABORTED_MARKER.to_string())));
            let session = Arc::clone(&self.session);
            let block_idx = self.block_idx;
            let owner_id = self.owner_id;
            self.runtime.spawn(async move {
                let mut cache = session.cache.lock().await;
                if cache
                    .in_flight
                    .get(&block_idx)
                    .is_some_and(|(id, _)| *id == owner_id)
                {
                    cache.in_flight.remove(&block_idx);
                }
            });
        }
    }
}

enum BlockAcquire {
    Hit(Bytes),
    Wait(u64, watch::Receiver<InFlightValue>),
    Owned(u64, watch::Sender<InFlightValue>),
}

/// Fetches a single aligned block `[block_idx * block_size .. block_end]` from cache or upstream,
/// coalescing concurrent callers with deadlock-free `watch` subscriptions.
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
        let acquired = {
            let mut cache = session.cache.lock().await;
            if let Some(hit) = cache.get(block_idx) {
                BlockAcquire::Hit(hit)
            } else if let Some((existing_id, existing_tx)) = cache.in_flight.get(&block_idx) {
                BlockAcquire::Wait(*existing_id, existing_tx.subscribe())
            } else {
                let owner_id = cache.next_in_flight_id;
                cache.next_in_flight_id = owner_id.wrapping_add(1).max(1);
                let (tx, _rx) = watch::channel::<InFlightValue>(None);
                cache.in_flight.insert(block_idx, (owner_id, tx.clone()));
                BlockAcquire::Owned(owner_id, tx)
            }
        };

        let (owner_id, tx_owned) = match acquired {
            BlockAcquire::Hit(bytes) => return Ok(bytes),
            BlockAcquire::Wait(waited_id, mut rx) => {
                // `rx` was created BEFORE unlocking `session.cache`, so even if the owner
                // finishes immediately after unlock, `wait_for` observes the terminal value
                // immediately with zero possibility of a lost wakeup.
                if rx.wait_for(|v| v.is_some()).await.is_ok() {
                    let outcome = rx.borrow().clone();
                    if let Some(res) = outcome {
                        match res {
                            Ok(bytes) => return Ok(bytes),
                            Err(ref msg) if msg == ABORTED_MARKER => {
                                // Clear the dead entry synchronously under lock before retrying
                                // so we never re-subscribe to the same ABORTED_MARKER in a hot spin.
                                let mut cache = session.cache.lock().await;
                                if cache
                                    .in_flight
                                    .get(&block_idx)
                                    .is_some_and(|(id, _)| *id == waited_id)
                                {
                                    cache.in_flight.remove(&block_idx);
                                }
                                continue;
                            }
                            Err(err) => return Err(err),
                        }
                    }
                }
                continue;
            }
            BlockAcquire::Owned(owner_id, tx) => (owner_id, tx),
        };

        let mut guard = InFlightGuard {
            runtime: state.runtime.clone(),
            session: Arc::clone(session),
            block_idx,
            owner_id,
            tx: Some(tx_owned),
        };

        let range = format!("bytes={start}-{end}");
        let want_len = (end.saturating_sub(start) + 1) as usize;
        let result = async {
            let mut last_err = String::new();
            for attempt in 0..2 {
                let attempt_res = async {
                    let resp =
                        send_with_refresh(state, session, reqwest::Method::GET, Some(&range))
                            .await?;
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
                    // Stream-read at most `want_len` bytes instead of calling `resp.bytes().await`.
                    // If an upstream ignores `Range` and replies `200 OK` on a 40 GB Blu-ray,
                    // unbounded buffering would trigger an immediate OOM kill.
                    let mut stream = resp.bytes_stream();
                    let mut buf = BytesMut::with_capacity(want_len.min(block_size as usize));
                    while let Some(chunk_res) = stream.next().await {
                        let chunk = chunk_res.map_err(|e| {
                            format!("failed reading block {block_idx}: {}", e.without_url())
                        })?;
                        if buf.len().saturating_add(chunk.len()) >= want_len {
                            let remaining = want_len.saturating_sub(buf.len());
                            buf.extend_from_slice(&chunk[..remaining]);
                            break;
                        }
                        buf.extend_from_slice(&chunk);
                    }
                    // Guard against premature upstream EOF: NEVER cache or serve a truncated
                    // block, which would shift subsequent MKV offsets and corrupt demuxing.
                    if buf.len() < want_len {
                        return Err(format!(
                            "short read for block {block_idx}: got {} of {want_len} bytes",
                            buf.len()
                        ));
                    }
                    let bytes = buf.freeze();
                    Ok((bytes, ct, etag))
                }
                .await;

                match attempt_res {
                    Ok(ok) => return Ok(ok),
                    Err(e) => {
                        last_err = e;
                        if attempt == 0 {
                            continue;
                        }
                    }
                }
            }
            Err(last_err)
        }
        .await;

        let mut cache = session.cache.lock().await;
        let removed = if cache
            .in_flight
            .get(&block_idx)
            .is_some_and(|(id, _)| *id == owner_id)
        {
            cache.in_flight.remove(&block_idx).map(|(_, tx)| tx)
        } else {
            None
        };
        let sender = removed.or_else(|| guard.tx.take());
        guard.tx = None; // Disarm drop handler now that we're completing cleanly.
        match result {
            Ok((bytes, ct, etag)) => {
                if cache.content_type.is_none() {
                    cache.content_type = ct;
                }
                if cache.etag.is_none() {
                    cache.etag = etag;
                }
                cache.insert(block_idx, bytes.clone());
                if let Some(tx) = sender {
                    let _ = tx.send(Some(Ok(bytes.clone())));
                }
                return Ok(bytes);
            }
            Err(err) => {
                if let Some(tx) = sender {
                    let _ = tx.send(Some(Err(err.clone())));
                }
                return Err(err);
            }
        }
    }
}

/// Spawns concurrent read-ahead prefetch tasks for missing blocks in
/// `first_ahead_block .. first_ahead_block + ahead` tied to `generation`.
/// Checks cache residency in a single short lock before spawning to avoid task churn.
async fn spawn_read_ahead(
    state: ProxyState,
    session: Arc<ProxySession>,
    first_ahead_block: u64,
    total_len: u64,
    generation: u64,
) {
    if total_len == 0 || state.config.read_ahead_blocks == 0 {
        return;
    }
    if session.seek_generation.load(Ordering::SeqCst) != generation {
        return;
    }
    let block_size = state.config.block_size.max(1) as u64;
    let last_file_block = (total_len - 1) / block_size;
    let ahead = state.config.read_ahead_blocks as u64;
    let to_fetch: Vec<u64> = {
        let cache = session.cache.lock().await;
        (0..ahead)
            .map(|offset| first_ahead_block + offset)
            .take_while(|&b| b <= last_file_block)
            .filter(|&b| !cache.has_or_in_flight(b))
            .collect()
    };
    for target_block in to_fetch {
        let st = state.clone();
        let sess = Arc::clone(&session);
        let mut seek_rx = session.seek_watch.subscribe();
        state.runtime.spawn(async move {
            if sess.seek_generation.load(Ordering::SeqCst) != generation {
                return;
            }
            tokio::select! {
                _ = fetch_block(&st, &sess, target_block, total_len) => {}
                _ = async {
                    while seek_rx.changed().await.is_ok() {
                        if *seek_rx.borrow() != generation {
                            break;
                        }
                    }
                } => {}
            }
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
        // Suffix range `bytes=-N` (RFC 9110 §14.1.2: `bytes=-0` is unsatisfiable).
        let suffix: u64 = e.trim().parse().ok()?;
        if suffix == 0 {
            return None;
        }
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

fn guess_mime_from_url(url: &str) -> String {
    let without_query = url.split(['?', '#']).next().unwrap_or(url);
    crate::models::infer_mime_type(without_query)
}

/// Returns true if the virtual/file path refers to a text-based subtitle format
/// eligible for automatic non-UTF-8 -> UTF-8 transcoding (excludes binary `.sup`/`.idx`).
pub fn is_text_subtitle_path(path: &str) -> bool {
    let clean = path.split(['?', '#']).next().unwrap_or(path);
    let Some((_, ext)) = clean.rsplit_once('.') else {
        return false;
    };
    matches!(
        ext.to_ascii_lowercase().as_str(),
        "srt" | "ass" | "ssa" | "vtt" | "sub" | "lrc"
    )
}

/// Automatically converts non-UTF-8 text subtitles (`UTF-16 LE/BE`, `GB18030`/`GBK`,
/// `Big5`, `Shift-JIS`, `Windows-1252`) to BOM-free UTF-8.
///
/// Returns `(payload, is_utf8_text)`. Already-valid UTF-8 is returned without re-encoding
/// (stripping any leading UTF-8 BOM). Binary streams such as VobSub MPEG-PS `.sub` files
/// are detected and returned untouched with `is_utf8_text = false`.
pub fn transcode_text_subtitle_utf8(raw: &[u8]) -> (Bytes, bool) {
    if raw.is_empty() {
        return (Bytes::new(), true);
    }

    // 1. UTF-8 BOM (EF BB BF) -> strip BOM if rest is valid UTF-8.
    if raw.len() >= 3
        && raw[0] == 0xEF
        && raw[1] == 0xBB
        && raw[2] == 0xBF
        && std::str::from_utf8(&raw[3..]).is_ok()
    {
        return (Bytes::copy_from_slice(&raw[3..]), true);
    }

    // 2. UTF-16 LE / BE BOM (skip UTF-32 LE BOM `FF FE 00 00` just in case).
    if raw.len() >= 2
        && raw[0] == 0xFF
        && raw[1] == 0xFE
        && !(raw.len() >= 4 && raw[2] == 0x00 && raw[3] == 0x00)
    {
        let (cow, _) = encoding_rs::UTF_16LE.decode_with_bom_removal(raw);
        return (Bytes::from(cow.into_owned().into_bytes()), true);
    }
    if raw.len() >= 2 && raw[0] == 0xFE && raw[1] == 0xFF {
        let (cow, _) = encoding_rs::UTF_16BE.decode_with_bom_removal(raw);
        return (Bytes::from(cow.into_owned().into_bytes()), true);
    }

    // 3. Binary guard (e.g. VobSub MPEG-PS `.sub` starting with 00 00 01 BA, PGS `PG`,
    // or unexpected NUL bytes outside UTF-16 BOM).
    if raw.starts_with(&[0x00, 0x00, 0x01, 0xBA]) || raw.starts_with(b"PG") || raw.contains(&0) {
        return (Bytes::copy_from_slice(raw), false);
    }

    // 4. Fast path: already valid UTF-8.
    if std::str::from_utf8(raw).is_ok() {
        return (Bytes::copy_from_slice(raw), true);
    }

    // 5. Legacy charset detection & transcoding: sample up to 64 KiB (snapping to a
    // clean newline boundary when available) to pick the winning encoding, then decode
    // the full buffer once instead of allocating 4 full-file decoded strings simultaneously.
    let sample = if raw.len() > SUBTITLE_DETECT_SAMPLE_BYTES {
        let prefix = &raw[..SUBTITLE_DETECT_SAMPLE_BYTES];
        match prefix.iter().rposition(|&b| b == b'\n') {
            Some(nl) if nl > 0 => &prefix[..=nl],
            _ => prefix,
        }
    } else {
        raw
    };

    let (gb_sample, _) = encoding_rs::GB18030.decode_without_bom_handling(sample);
    let gb_score = score_gb18030(sample, &gb_sample);

    let (big5_sample, _) = encoding_rs::BIG5.decode_without_bom_handling(sample);
    let big5_score = score_big5(sample, &big5_sample);

    let (sjis_sample, _) = encoding_rs::SHIFT_JIS.decode_without_bom_handling(sample);
    let sjis_score = score_shift_jis(&sjis_sample);

    let (_win_sample, _) = encoding_rs::WINDOWS_1252.decode_without_bom_handling(sample);
    let win_score = score_windows_1252(sample);

    let mut best_score = gb_score;
    let mut best_encoding: &'static encoding_rs::Encoding = encoding_rs::GB18030;

    if big5_score > best_score {
        best_score = big5_score;
        best_encoding = encoding_rs::BIG5;
    }
    if sjis_score > best_score {
        best_score = sjis_score;
        best_encoding = encoding_rs::SHIFT_JIS;
    }
    if win_score > best_score {
        best_encoding = encoding_rs::WINDOWS_1252;
    }

    let (decoded, _) = best_encoding.decode_without_bom_handling(raw);
    (Bytes::from(decoded.into_owned().into_bytes()), true)
}

fn count_bad_decoded_chars(decoded: &str) -> (i64, i64) {
    let mut replacements = 0i64;
    let mut ctrl = 0i64;
    for ch in decoded.chars() {
        if ch == '\u{FFFD}' {
            replacements += 1;
        } else if (ch as u32) < 0x20 && ch != '\t' && ch != '\n' && ch != '\r' {
            ctrl += 1;
        }
    }
    (replacements, ctrl)
}

fn score_gb18030(raw: &[u8], decoded: &str) -> i64 {
    let (replacements, ctrl) = count_bad_decoded_chars(decoded);
    let mut score = -50 * replacements - 20 * ctrl;
    let mut i = 0usize;
    while i < raw.len() {
        let b1 = raw[i];
        if b1 < 0x80 {
            i += 1;
            continue;
        }
        if i + 1 < raw.len() {
            let b2 = raw[i + 1];
            if (0x81..=0xFE).contains(&b1) && (0x40..=0xFE).contains(&b2) && b2 != 0x7F {
                // GB2312 Level 1 + punctuation (0xA1..=0xA9, 0xB0..=0xD7 x 0xA1..=0xFE).
                if ((0xA1..=0xA9).contains(&b1) || (0xB0..=0xD7).contains(&b1))
                    && (0xA1..=0xFE).contains(&b2)
                {
                    score += 4;
                } else if (0xD8..=0xF7).contains(&b1) && (0xA1..=0xFE).contains(&b2) {
                    // GB2312 Level 2.
                    score += 2;
                }
                i += 2;
                continue;
            }
            if (0x81..=0xFE).contains(&b1) && (0x30..=0x39).contains(&b2) && i + 3 < raw.len() {
                i += 4;
                continue;
            }
        }
        i += 1;
    }
    score
}

fn score_big5(raw: &[u8], decoded: &str) -> i64 {
    let (replacements, ctrl) = count_bad_decoded_chars(decoded);
    let mut score = -50 * replacements - 20 * ctrl;
    let mut i = 0usize;
    while i < raw.len() {
        let b1 = raw[i];
        if b1 < 0x80 {
            i += 1;
            continue;
        }
        if i + 1 < raw.len() {
            let b2 = raw[i + 1];
            let valid_trail = (0x40..=0x7E).contains(&b2) || (0xA1..=0xFE).contains(&b2);
            if (0xA1..=0xF9).contains(&b1) && valid_trail {
                let in_level1 =
                    (0xA1..=0xC5).contains(&b1) || (b1 == 0xC6 && (0x40..=0x7E).contains(&b2));
                if in_level1 {
                    if (0x40..=0x7E).contains(&b2) {
                        // Lower-plane Big5 trail bytes are a strong Big5 discriminator vs GB2312.
                        score += 5;
                    } else {
                        score += 3;
                    }
                } else if (0xC9..=0xF9).contains(&b1) {
                    score += 1;
                }
                i += 2;
                continue;
            }
        }
        i += 1;
    }
    score
}

fn score_shift_jis(decoded: &str) -> i64 {
    let (replacements, ctrl) = count_bad_decoded_chars(decoded);
    let mut score = -50 * replacements - 20 * ctrl;
    for ch in decoded.chars() {
        match ch {
            // Full-width Hiragana & Katakana are unmistakable Japanese signals.
            '\u{3040}'..='\u{30FF}' => score += 6,
            // Common Japanese/CJK punctuation.
            '\u{3000}'..='\u{303F}' | '\u{FF01}'..='\u{FF5E}' => score += 3,
            // Kanji.
            '\u{4E00}'..='\u{9FFF}' => score += 2,
            // Half-width katakana explodes when GBK/Big5 is mis-decoded as Shift-JIS.
            '\u{FF61}'..='\u{FF9F}' => score -= 3,
            _ => {}
        }
    }
    score
}

fn score_windows_1252(raw: &[u8]) -> i64 {
    let mut score = 0i64;
    for (idx, &b) in raw.iter().enumerate() {
        if b < 0x80 {
            continue;
        }
        if matches!(b, 0x81 | 0x8D | 0x8F | 0x90 | 0x9D) {
            score -= 10;
            continue;
        }
        let prev_high = idx > 0 && raw[idx - 1] >= 0x80;
        let next_high = idx + 1 < raw.len() && raw[idx + 1] >= 0x80;
        if !prev_high && !next_high {
            // Isolated accented Latin-1 letter or Windows-1252 smart quote/dash next to ASCII.
            score += 3;
        } else {
            // Consecutive high bytes strongly point to a multibyte CJK encoding.
            score -= 2;
        }
    }
    score
}

fn range_not_satisfiable_response(total_len: u64) -> Response {
    let mut response = Response::new(Body::empty());
    *response.status_mut() = StatusCode::RANGE_NOT_SATISFIABLE;
    if let Ok(v) = HeaderValue::from_str(&format!("bytes */{total_len}")) {
        response
            .headers_mut()
            .insert(axum::http::header::CONTENT_RANGE, v);
    }
    response
}

fn build_bytes_response(
    data: &Bytes,
    content_type: &str,
    range_str: Option<&str>,
    head_only: bool,
) -> Response {
    let total_len = data.len() as u64;
    let (status, slice, content_range) = match range_str {
        Some(raw) if total_len > 0 => match parse_byte_range(raw, total_len) {
            Some((s, e)) => (
                StatusCode::PARTIAL_CONTENT,
                data.slice(s as usize..=(e as usize)),
                Some(format!("bytes {s}-{e}/{total_len}")),
            ),
            None => return range_not_satisfiable_response(total_len),
        },
        _ => (StatusCode::OK, data.clone(), None),
    };
    let len = slice.len();
    let mut response = if head_only {
        Response::new(Body::empty())
    } else {
        Response::new(Body::from(slice))
    };
    *response.status_mut() = status;
    let headers = response.headers_mut();
    if let Ok(v) = HeaderValue::from_str(content_type) {
        headers.insert(axum::http::header::CONTENT_TYPE, v);
    }
    if let Ok(v) = HeaderValue::from_str(&len.to_string()) {
        headers.insert(axum::http::header::CONTENT_LENGTH, v);
    }
    headers.insert(
        axum::http::header::ACCEPT_RANGES,
        HeaderValue::from_static("bytes"),
    );
    if let Some(cr) = content_range {
        if let Ok(v) = HeaderValue::from_str(&cr) {
            headers.insert(axum::http::header::CONTENT_RANGE, v);
        }
    }
    response
}

async fn handle_remote_passthrough(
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

/// Serves an external text subtitle stream, transparently transcoding non-UTF-8 files
/// (<= [`MAX_SUBTITLE_TRANSCODE_BYTES`]) to UTF-8 with accurate `Content-Length` & Range support,
/// singleflight fetch coalescing, off-runtime blocking transcode, and a global cache RAM budget.
async fn serve_text_subtitle(
    state: &ProxyState,
    session_id: &str,
    session: &ProxySession,
    range_str: Option<&str>,
    head_only: bool,
) -> Response {
    if let Some(cached) = state.subtitle_cache_pool.lock().await.get(session_id) {
        return build_bytes_response(&cached.bytes, &cached.content_type, range_str, head_only);
    }

    let _singleflight = session.subtitle_fetch_lock.lock().await;
    if let Some(cached) = state.subtitle_cache_pool.lock().await.get(session_id) {
        return build_bytes_response(&cached.bytes, &cached.content_type, range_str, head_only);
    }

    let (resolved, _) = session.current_stream().await;
    if let Some(local_path) = resolved.url.strip_prefix("local://") {
        let Ok(meta) = tokio::fs::metadata(local_path).await else {
            return StatusCode::NOT_FOUND.into_response();
        };
        if meta.len() > MAX_SUBTITLE_TRANSCODE_BYTES as u64 {
            return serve_local_file(local_path, range_str, head_only).await;
        }
        let Ok(raw) = tokio::fs::read(local_path).await else {
            return StatusCode::NOT_FOUND.into_response();
        };
        let (payload, is_utf8_text) =
            tokio::task::spawn_blocking(move || transcode_text_subtitle_utf8(&raw))
                .await
                .unwrap_or_else(|_| (Bytes::new(), true));
        let content_type = if is_utf8_text {
            "text/plain; charset=utf-8".to_string()
        } else {
            guess_mime_from_url(local_path)
        };
        let cached = TranscodedSubtitle {
            bytes: payload,
            content_type,
        };
        state.subtitle_cache_pool.lock().await.insert(
            session_id.to_string(),
            cached.clone(),
            state.subtitle_cache_budget(),
        );
        return build_bytes_response(&cached.bytes, &cached.content_type, range_str, head_only);
    }

    // Safety cap: never buffer oversized remote files (> 16 MiB).
    if resolved
        .content_length
        .is_some_and(|n| n > MAX_SUBTITLE_TRANSCODE_BYTES as i64)
    {
        return handle_remote_passthrough(state, session, range_str, head_only).await;
    }

    let upstream = match send_with_refresh(state, session, reqwest::Method::GET, None).await {
        Ok(r) => r,
        Err(msg) => return (StatusCode::BAD_GATEWAY, Body::from(msg)).into_response(),
    };
    let status =
        StatusCode::from_u16(upstream.status().as_u16()).unwrap_or(StatusCode::BAD_GATEWAY);
    let upstream_headers = upstream.headers().clone();

    if !status.is_success() {
        let mut response = if head_only {
            Response::new(Body::empty())
        } else {
            Response::new(Body::from_stream(upstream.bytes_stream()))
        };
        *response.status_mut() = status;
        copy_forwarded_headers(&upstream_headers, response.headers_mut());
        return response;
    }

    let declared_len = upstream_headers
        .get(reqwest::header::CONTENT_LENGTH)
        .and_then(|v| v.to_str().ok())
        .and_then(|s| s.parse::<usize>().ok());
    if declared_len.is_some_and(|n| n > MAX_SUBTITLE_TRANSCODE_BYTES) {
        if head_only {
            let mut response = Response::new(Body::empty());
            *response.status_mut() = status;
            copy_forwarded_headers(&upstream_headers, response.headers_mut());
            return response;
        }
        if range_str.is_some() {
            return handle_remote_passthrough(state, session, range_str, false).await;
        }
        let mut response = Response::new(Body::from_stream(upstream.bytes_stream()));
        *response.status_mut() = status;
        copy_forwarded_headers(&upstream_headers, response.headers_mut());
        return response;
    }

    let mut raw = Vec::with_capacity(declared_len.unwrap_or(16 * 1024).min(256 * 1024));
    let mut stream = upstream.bytes_stream();
    let mut exceeded = false;
    while let Some(chunk_res) = stream.next().await {
        let chunk = match chunk_res {
            Ok(c) => c,
            Err(e) => {
                return (
                    StatusCode::BAD_GATEWAY,
                    Body::from(format!(
                        "failed reading subtitle upstream: {}",
                        e.without_url()
                    )),
                )
                    .into_response();
            }
        };
        if raw.len().saturating_add(chunk.len()) > MAX_SUBTITLE_TRANSCODE_BYTES {
            raw.extend_from_slice(&chunk);
            exceeded = true;
            break;
        }
        raw.extend_from_slice(&chunk);
    }

    if exceeded {
        if head_only {
            let mut response = Response::new(Body::empty());
            *response.status_mut() = status;
            copy_forwarded_headers(&upstream_headers, response.headers_mut());
            return response;
        }
        if range_str.is_some() {
            return handle_remote_passthrough(state, session, range_str, false).await;
        }
        let prefix = Bytes::from(raw);
        let combined =
            futures_util::stream::once(async move { Ok::<Bytes, reqwest::Error>(prefix) })
                .chain(stream);
        let mut response = Response::new(Body::from_stream(combined));
        *response.status_mut() = status;
        copy_forwarded_headers(&upstream_headers, response.headers_mut());
        return response;
    }

    let (payload, is_utf8_text) =
        tokio::task::spawn_blocking(move || transcode_text_subtitle_utf8(&raw))
            .await
            .unwrap_or_else(|_| (Bytes::new(), true));
    let content_type = if is_utf8_text {
        "text/plain; charset=utf-8".to_string()
    } else {
        upstream_headers
            .get(reqwest::header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .map(|s| s.to_string())
            .unwrap_or_else(|| "application/octet-stream".to_string())
    };
    let cached = TranscodedSubtitle {
        bytes: payload,
        content_type,
    };
    state.subtitle_cache_pool.lock().await.insert(
        session_id.to_string(),
        cached.clone(),
        state.subtitle_cache_budget(),
    );
    build_bytes_response(&cached.bytes, &cached.content_type, range_str, head_only)
}

/// `HEAD /stream/{token}/{session_id}` — returns metadata headers without body.
async fn handle_head(
    State(state): State<ProxyState>,
    Path((token, session_id)): Path<(String, String)>,
) -> Response {
    if !crate::crypto::ct_eq(token.as_bytes(), state.access_token.as_bytes()) {
        return StatusCode::FORBIDDEN.into_response();
    }
    let Some(session) = state.find_session(&session_id).await else {
        return StatusCode::NOT_FOUND.into_response();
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
        return StatusCode::FORBIDDEN.into_response();
    }

    let Some(session) = state.find_session(&session_id).await else {
        return StatusCode::NOT_FOUND.into_response();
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
            let total_len = total_i64.max(0) as u64;
            let block_size = state.config.block_size.max(1) as u64;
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

    // Pass-through path (Passthrough sessions, full-body GET, or sub-block files)
    // with manual cross-origin-safe redirects & 401/403/410 refresh.
    handle_remote_passthrough(&state, &session, range_str, false).await
}

/// Serves a bounded text preview slice (`<= 256 KiB + 16`), automatically
/// decoding UTF-16LE/BE, GB18030/GBK, Big5, Shift-JIS, and Windows-1252 to
/// UTF-8 while preserving binary files verbatim so the UI can detect them.
async fn serve_decoded_text_preview(
    state: &ProxyState,
    session: &Arc<ProxySession>,
    _range_str: Option<&str>,
) -> Response {
    use tokio::io::AsyncReadExt;

    // Read 16 extra bytes past 256 KiB so trimming an incomplete multi-byte
    // sequence at the read cap never drops below 256 KiB + 1 (which the UI
    // uses to detect truncation) and never causes valid UTF-8 to fail
    // `std::str::from_utf8` and fall back to legacy GB18030 mojibake.
    const MAX_PREVIEW_READ: usize = 256 * 1024 + 16;
    const PREVIEW_RANGE_HDR: &str = "bytes=0-262159";
    let (resolved, _) = session.current_stream().await;
    let mut raw = if let Some(local_path) = resolved.url.strip_prefix("local://") {
        let Ok(file) = tokio::fs::File::open(local_path).await else {
            return StatusCode::NOT_FOUND.into_response();
        };
        let mut buf = Vec::with_capacity(16 * 1024);
        let mut limited = file.take(MAX_PREVIEW_READ as u64);
        if limited.read_to_end(&mut buf).await.is_err() {
            return StatusCode::BAD_GATEWAY.into_response();
        }
        buf
    } else {
        let upstream = match send_with_refresh(
            state,
            session,
            reqwest::Method::GET,
            Some(PREVIEW_RANGE_HDR),
        )
        .await
        {
            Ok(r) => r,
            Err(msg) => return (StatusCode::BAD_GATEWAY, Body::from(msg)).into_response(),
        };
        let status =
            StatusCode::from_u16(upstream.status().as_u16()).unwrap_or(StatusCode::BAD_GATEWAY);
        if !status.is_success() {
            return (status, Body::empty()).into_response();
        }
        let mut buf = Vec::with_capacity(16 * 1024);
        let mut stream = upstream.bytes_stream();
        while let Some(chunk_res) = stream.next().await {
            match chunk_res {
                Ok(chunk) => {
                    let remain = MAX_PREVIEW_READ.saturating_sub(buf.len());
                    if remain == 0 {
                        break;
                    }
                    buf.extend_from_slice(&chunk[..chunk.len().min(remain)]);
                    if buf.len() >= MAX_PREVIEW_READ {
                        break;
                    }
                }
                Err(e) => {
                    return (
                        StatusCode::BAD_GATEWAY,
                        Body::from(format!("failed reading text preview: {}", e.without_url())),
                    )
                        .into_response();
                }
            }
        }
        buf
    };

    let has_utf16_bom = (raw.len() >= 2 && raw[0] == 0xFF && raw[1] == 0xFE)
        || (raw.len() >= 2 && raw[0] == 0xFE && raw[1] == 0xFF);
    let sample_len = raw.len().min(4096);
    let nul_count = raw[..sample_len].iter().filter(|&&b| b == 0).count();
    let looks_binary = !has_utf16_bom && nul_count >= 2;

    if looks_binary {
        return build_bytes_response(&Bytes::from(raw), "application/octet-stream", None, false);
    }

    if has_utf16_bom {
        if raw.len() % 2 == 1 {
            raw.pop();
        }
        if raw.len() >= MAX_PREVIEW_READ - 1 && raw.len() >= 4 {
            let last_u16 = if raw[0] == 0xFF && raw[1] == 0xFE {
                u16::from_le_bytes([raw[raw.len() - 2], raw[raw.len() - 1]])
            } else {
                u16::from_be_bytes([raw[raw.len() - 2], raw[raw.len() - 1]])
            };
            if (0xD800..=0xDBFF).contains(&last_u16) {
                raw.truncate(raw.len() - 2);
            }
        }
    } else if raw.len() >= MAX_PREVIEW_READ {
        // Trim an incomplete trailing UTF-8 codepoint split by our bounded read
        // so valid >256 KiB UTF-8 files stay UTF-8 instead of falling through
        // to legacy charset heuristics.
        if let Err(err) = std::str::from_utf8(&raw) {
            if err.error_len().is_none() && err.valid_up_to() > 0 {
                raw.truncate(err.valid_up_to());
            }
        }
    }

    let decoded = tokio::task::spawn_blocking(move || transcode_text_subtitle_utf8(&raw).0)
        .await
        .unwrap_or_default();
    build_bytes_response(&decoded, "text/plain; charset=utf-8", None, false)
}

/// Streams a local OS file with full HTTP 206 byte-range support so every Orbis
/// previewer/player (Media3, libmpv, PDF, EPUB, Image, Archive) works seamlessly
/// on `LocalStorageProvider` files with zero RAM caching overhead.
async fn serve_local_file(fs_path: &str, range_str: Option<&str>, head_only: bool) -> Response {
    use tokio::io::{AsyncReadExt, AsyncSeekExt};

    let Ok(mut file) = tokio::fs::File::open(fs_path).await else {
        return StatusCode::NOT_FOUND.into_response();
    };
    let Ok(meta) = file.metadata().await else {
        return StatusCode::NOT_FOUND.into_response();
    };
    let total_len = meta.len();
    let mime = guess_mime_from_url(fs_path);

    let (status, start, length, content_range) = match range_str {
        Some(raw) if total_len > 0 => match parse_byte_range(raw, total_len) {
            Some((s, e)) => (
                StatusCode::PARTIAL_CONTENT,
                s,
                e - s + 1,
                Some(format!("bytes {s}-{e}/{total_len}")),
            ),
            None => return range_not_satisfiable_response(total_len),
        },
        _ => (StatusCode::OK, 0, total_len, None),
    };

    let mut response = if head_only {
        Response::new(Body::empty())
    } else {
        if start > 0 && file.seek(std::io::SeekFrom::Start(start)).await.is_err() {
            return StatusCode::INTERNAL_SERVER_ERROR.into_response();
        }
        let stream = futures_util::stream::try_unfold(
            (file, BytesMut::with_capacity(128 * 1024), length),
            |(mut f, mut buf, remaining)| async move {
                if remaining == 0 {
                    return Ok::<_, std::io::Error>(None);
                }
                let to_read = remaining.min(64 * 1024) as usize;
                if buf.capacity() < to_read {
                    buf.reserve(to_read);
                }
                let mut limited = (&mut f).take(to_read as u64);
                let n = limited.read_buf(&mut buf).await?;
                if n == 0 {
                    return Ok(None);
                }
                let chunk = buf.split().freeze();
                Ok(Some((chunk, (f, buf, remaining - n as u64))))
            },
        );
        Response::new(Body::from_stream(stream))
    };

    *response.status_mut() = status;
    let resp_headers = response.headers_mut();
    if let Ok(v) = HeaderValue::from_str(&mime) {
        resp_headers.insert(axum::http::header::CONTENT_TYPE, v);
    }
    if let Ok(v) = HeaderValue::from_str(&length.to_string()) {
        resp_headers.insert(axum::http::header::CONTENT_LENGTH, v);
    }
    resp_headers.insert(
        axum::http::header::ACCEPT_RANGES,
        HeaderValue::from_static("bytes"),
    );
    if let Some(cr) = content_range {
        if let Ok(v) = HeaderValue::from_str(&cr) {
            resp_headers.insert(axum::http::header::CONTENT_RANGE, v);
        }
    }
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
    let response_len = req_end - req_start + 1;
    let is_small_probe = start_block == end_block && response_len <= 128 * 1024;

    // Detect seeks outside the current sliding window and cancel obsolete read-ahead tasks,
    // EXCEPT for tiny metadata probes (e.g. tail MP4 moov / MKV Cues <= 128 KiB) which must
    // never bump `seek_generation` or perturb `last_block` and starve the main playback stream.
    let generation = if is_small_probe {
        session.seek_generation.load(Ordering::SeqCst)
    } else {
        let prev_block = session.last_block.swap(start_block, Ordering::SeqCst);
        let window = state.config.read_ahead_blocks as u64 + 2;
        let is_seek = prev_block != u64::MAX
            && (start_block < prev_block || start_block > prev_block.saturating_add(window));
        if is_seek {
            let next = session.seek_generation.fetch_add(1, Ordering::SeqCst) + 1;
            let _ = session.seek_watch.send(next);
            next
        } else {
            session.seek_generation.load(Ordering::SeqCst)
        }
    };

    // Kick off concurrent read-ahead right after `start_block` — NOT `end_block + 1`!
    // Video players send open-ended `Range: bytes=0-` where `end_block == last_file_block`.
    // Skip speculative 6 MiB prefetch on tiny metadata probes (e.g. moov/cues <= 128 KiB).
    if !is_small_probe {
        spawn_read_ahead(
            state.clone(),
            Arc::clone(&session),
            start_block + 1,
            total_len,
            generation,
        )
        .await;
    }

    // Fetch the first block synchronously so we can fail cleanly with 502 if upstream is down
    // and populate Content-Type / ETag headers accurately.
    let first_block = match fetch_block(&state, &session, start_block, total_len).await {
        Ok(b) => b,
        Err(err) => return (StatusCode::BAD_GATEWAY, Body::from(err)).into_response(),
    };

    let (cached_ct, etag) = {
        let cache = session.cache.lock().await;
        (cache.content_type.clone(), cache.etag.clone())
    };
    let content_type = match cached_ct {
        Some(ct) => Some(ct),
        None => {
            let (resolved_now, _) = session.current_stream().await;
            Some(guess_mime_from_url(&resolved_now.url))
        }
    };

    let stream = futures_util::stream::unfold(
        (start_block, Some(first_block), state, session, generation),
        move |(cur_block, preloaded, st, sess, gen_id)| async move {
            if cur_block > end_block {
                return None;
            }
            // Continuously pipeline read-ahead blocks as the player consumes the stream.
            if cur_block < end_block {
                sess.last_block.store(cur_block, Ordering::Relaxed);
                spawn_read_ahead(
                    st.clone(),
                    Arc::clone(&sess),
                    cur_block + 1,
                    total_len,
                    gen_id,
                )
                .await;
            }
            let block_data = match preloaded {
                Some(b) => b,
                None => match fetch_block(&st, &sess, cur_block, total_len).await {
                    Ok(b) => b,
                    Err(err) => {
                        return Some((
                            Err(std::io::Error::other(err)),
                            (end_block + 1, None, st, sess, gen_id),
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
            Some((Ok(chunk), (cur_block + 1, None, st, sess, gen_id)))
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

    #[test]
    fn sensitive_auth_headers_identified_case_insensitively() {
        assert!(is_sensitive_auth_header("Authorization"));
        assert!(is_sensitive_auth_header("authorization"));
        assert!(is_sensitive_auth_header("Cookie"));
        assert!(is_sensitive_auth_header("Proxy-Authorization"));
        assert!(!is_sensitive_auth_header("Referer"));
        assert!(!is_sensitive_auth_header("User-Agent"));
        assert!(!is_sensitive_auth_header("X-Referer-Guard"));
    }

    #[test]
    fn identifies_text_subtitle_extensions_excluding_binary_graphics() {
        assert!(is_text_subtitle_path("/Movies/1917.ass"));
        assert!(is_text_subtitle_path("/Movies/1917.SRT"));
        assert!(is_text_subtitle_path("/Anime/ep01.ssa"));
        assert!(is_text_subtitle_path("/Web/video.vtt?sign=abc"));
        assert!(is_text_subtitle_path("/Legacy/movie.sub"));
        assert!(!is_text_subtitle_path("/Bluray/movie.sup"));
        assert!(!is_text_subtitle_path("/DVD/movie.idx"));
        assert!(!is_text_subtitle_path("/Movies/1917.mkv"));
    }

    #[test]
    fn transcodes_utf8_bom_utf16_gb18030_big5_shift_jis_and_win1252() {
        // 1. Plain UTF-8 passthrough.
        let utf8 = "1\n00:00:01,000 --> 00:00:04,000\n你好世界 1917\n";
        let (out, is_text) = transcode_text_subtitle_utf8(utf8.as_bytes());
        assert!(is_text);
        assert_eq!(out.as_ref(), utf8.as_bytes());

        // 2. UTF-8 with BOM stripped cleanly.
        let mut with_bom = vec![0xEF, 0xBB, 0xBF];
        with_bom.extend_from_slice(utf8.as_bytes());
        let (out, is_text) = transcode_text_subtitle_utf8(&with_bom);
        assert!(is_text);
        assert_eq!(out.as_ref(), utf8.as_bytes());

        // 3. UTF-16 LE with BOM.
        let mut utf16le = vec![0xFF, 0xFE];
        for unit in utf8.encode_utf16() {
            utf16le.extend_from_slice(&unit.to_le_bytes());
        }
        let (out, is_text) = transcode_text_subtitle_utf8(&utf16le);
        assert!(is_text);
        assert_eq!(std::str::from_utf8(&out).unwrap(), utf8);

        // 4. UTF-16 BE with BOM.
        let mut utf16be = vec![0xFE, 0xFF];
        for unit in utf8.encode_utf16() {
            utf16be.extend_from_slice(&unit.to_be_bytes());
        }
        let (out, is_text) = transcode_text_subtitle_utf8(&utf16be);
        assert!(is_text);
        assert_eq!(std::str::from_utf8(&out).unwrap(), utf8);

        // 5. GB18030 / GBK Simplified Chinese SRT.
        let zh_sample =
            "1\r\n00:00:01,000 --> 00:00:04,500\r\n欢迎观看经典战争电影，字幕测试正常显示！\r\n";
        let (gb_bytes, _, unmappable) = encoding_rs::GB18030.encode(zh_sample);
        assert!(!unmappable);
        let (out, is_text) = transcode_text_subtitle_utf8(&gb_bytes);
        assert!(is_text);
        assert_eq!(std::str::from_utf8(&out).unwrap(), zh_sample);

        // 6. Big5 Traditional Chinese ASS.
        let tw_sample = "[Events]\r\nDialogue: 0,0:00:01.00,0:00:05.00,Default,,0,0,0,,歡迎來到電影世界，這是繁體中文字幕測試！\r\n";
        let (big5_bytes, _, unmappable) = encoding_rs::BIG5.encode(tw_sample);
        assert!(!unmappable);
        let (out, is_text) = transcode_text_subtitle_utf8(&big5_bytes);
        assert!(is_text);
        assert_eq!(std::str::from_utf8(&out).unwrap(), tw_sample);

        // 7. Shift-JIS Japanese anime ASS.
        let jp_sample = "[Events]\r\nDialogue: 0,0:00:01.00,0:00:05.00,Default,,0,0,0,,こんにちは世界！これはテスト字幕です。\r\n";
        let (sjis_bytes, _, unmappable) = encoding_rs::SHIFT_JIS.encode(jp_sample);
        assert!(!unmappable);
        let (out, is_text) = transcode_text_subtitle_utf8(&sjis_bytes);
        assert!(is_text);
        assert_eq!(std::str::from_utf8(&out).unwrap(), jp_sample);

        // 8. Windows-1252 European SRT (smart quotes + accented chars).
        let eu_sample =
            "1\n00:00:01,000 --> 00:00:04,000\n\u{201C}Café résumé naïve — über Español\u{201D}\n";
        let (win_bytes, _, unmappable) = encoding_rs::WINDOWS_1252.encode(eu_sample);
        assert!(!unmappable);
        let (out, is_text) = transcode_text_subtitle_utf8(&win_bytes);
        assert!(is_text);
        assert_eq!(std::str::from_utf8(&out).unwrap(), eu_sample);

        // 9. Binary VobSub MPEG-PS `.sub` must remain untouched.
        let vobsub_raw = [0x00u8, 0x00, 0x01, 0xBA, 0x44, 0x00, 0x04, 0x00];
        let (out, is_text) = transcode_text_subtitle_utf8(&vobsub_raw);
        assert!(!is_text);
        assert_eq!(out.as_ref(), &vobsub_raw);
    }

    #[tokio::test]
    async fn proxy_transcodes_gbk_subtitle_and_respects_16mib_cap() {
        let rt = tokio::runtime::Handle::current();
        let proxy = LocalProxyServer::start(&rt).await.unwrap();
        let client = reqwest::Client::new();

        // Local GB18030 `.srt` file -> served as UTF-8 with accurate expanded Content-Length.
        let dir = tempfile::tempdir().unwrap();
        let srt_path = dir.path().join("legacy_gbk.srt");
        let zh = "1\n00:00:01,000 --> 00:00:03,000\n老电影经典中文字幕\n";
        let (gb_bytes, _, _) = encoding_rs::GB18030.encode(zh);
        std::fs::write(&srt_path, gb_bytes.as_ref()).unwrap();

        let url = proxy
            .register_subtitle_text_stream(
                ResolvedStream {
                    url: format!("local://{}", srt_path.display()),
                    headers: Vec::new(),
                    content_length: Some(gb_bytes.len() as i64),
                    accept_ranges: true,
                    expires_at: None,
                },
                None,
                false,
            )
            .await;

        let head = client.head(&url).send().await.unwrap();
        assert_eq!(head.status(), 200);
        assert_eq!(
            head.headers()
                .get("content-type")
                .and_then(|v| v.to_str().ok()),
            Some("text/plain; charset=utf-8")
        );
        assert_eq!(
            head.headers()
                .get("content-length")
                .and_then(|v| v.to_str().ok()),
            Some(zh.len().to_string().as_str())
        );

        let get = client.get(&url).send().await.unwrap();
        assert_eq!(get.status(), 200);
        assert_eq!(get.text().await.unwrap(), zh);

        // Oversized (> 16 MiB) file must bypass buffering/transcoding and stream raw safely.
        let big_path = dir.path().join("oversized.sub");
        let big_len = MAX_SUBTITLE_TRANSCODE_BYTES + 4096;
        std::fs::write(&big_path, vec![0xB0u8; big_len]).unwrap();
        let big_url = proxy
            .register_subtitle_text_stream(
                ResolvedStream {
                    url: format!("local://{}", big_path.display()),
                    headers: Vec::new(),
                    content_length: Some(big_len as i64),
                    accept_ranges: true,
                    expires_at: None,
                },
                None,
                false,
            )
            .await;
        let head_big = client.head(&big_url).send().await.unwrap();
        assert_eq!(head_big.status(), 200);
        assert_eq!(
            head_big
                .headers()
                .get("content-length")
                .and_then(|v| v.to_str().ok()),
            Some(big_len.to_string().as_str())
        );

        // Remote HTTP Shift-JIS subtitle -> transcoded to UTF-8 with Range support.
        let mock_server = wiremock::MockServer::start().await;
        let jp = "[Events]\nDialogue: 0,0:00:01.00,0:00:04.00,Default,,0,0,0,,こんにちは世界！\n";
        let (sjis_bytes, _, _) = encoding_rs::SHIFT_JIS.encode(jp);
        wiremock::Mock::given(wiremock::matchers::method("GET"))
            .and(wiremock::matchers::path("/sub.ass"))
            .respond_with(
                wiremock::ResponseTemplate::new(200)
                    .insert_header("content-type", "application/octet-stream")
                    .set_body_bytes(sjis_bytes.as_ref().to_vec()),
            )
            .mount(&mock_server)
            .await;

        let remote_url = proxy
            .register_subtitle_text_stream(
                ResolvedStream {
                    url: format!("{}/sub.ass", mock_server.uri()),
                    headers: Vec::new(),
                    content_length: Some(sjis_bytes.len() as i64),
                    accept_ranges: true,
                    expires_at: None,
                },
                None,
                false,
            )
            .await;

        let remote_resp = client.get(&remote_url).send().await.unwrap();
        assert_eq!(remote_resp.status(), 200);
        assert_eq!(
            remote_resp
                .headers()
                .get("content-type")
                .and_then(|v| v.to_str().ok()),
            Some("text/plain; charset=utf-8")
        );
        assert_eq!(remote_resp.text().await.unwrap(), jp);

        // Byte-range request on cached transcoded UTF-8 returns exact 206 slice.
        let ranged = client
            .get(&remote_url)
            .header("range", "bytes=0-7")
            .send()
            .await
            .unwrap();
        assert_eq!(ranged.status(), 206);
        assert_eq!(ranged.text().await.unwrap(), "[Events]");
    }

    #[tokio::test]
    async fn fetch_block_retries_on_short_read_and_never_caches_truncated_block() {
        let rt = tokio::runtime::Handle::current();
        let cfg = ProxyConfig {
            block_size: 16,
            max_cache_bytes: 64,
            read_ahead_blocks: 0,
            max_redirects: 3,
        };
        let proxy =
            LocalProxyServer::start_with_client_and_config(&rt, build_proxy_client(false), cfg)
                .await
                .unwrap();

        let mock_server = wiremock::MockServer::start().await;
        let full_payload: Vec<u8> = (0u8..32u8).collect();
        // Attempt 1 returns a truncated 8-byte block for bytes=0-15; attempt 2 returns full 16 bytes.
        wiremock::Mock::given(wiremock::matchers::method("GET"))
            .and(wiremock::matchers::path("/video.mkv"))
            .and(wiremock::matchers::header("range", "bytes=0-15"))
            .respond_with(
                wiremock::ResponseTemplate::new(206).set_body_bytes(full_payload[..8].to_vec()),
            )
            .up_to_n_times(1)
            .mount(&mock_server)
            .await;
        wiremock::Mock::given(wiremock::matchers::method("GET"))
            .and(wiremock::matchers::path("/video.mkv"))
            .and(wiremock::matchers::header("range", "bytes=0-15"))
            .respond_with(
                wiremock::ResponseTemplate::new(206).set_body_bytes(full_payload[..16].to_vec()),
            )
            .mount(&mock_server)
            .await;

        let url = proxy
            .register_stream(ResolvedStream {
                url: format!("{}/video.mkv", mock_server.uri()),
                headers: Vec::new(),
                content_length: Some(32),
                accept_ranges: true,
                expires_at: None,
            })
            .await;

        let resp = reqwest::Client::new()
            .get(&url)
            .header("range", "bytes=0-15")
            .send()
            .await
            .unwrap();
        assert_eq!(resp.status(), 206);
        assert_eq!(resp.bytes().await.unwrap().as_ref(), &full_payload[..16]);
    }
}
