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
    /// Lightweight passthrough stream (thumbnails, inline images, sidecar subtitles, covers).
    Passthrough,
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
}

/// A running loopback proxy with isolated Media and Passthrough session pools.
pub struct LocalProxyServer {
    port: u16,
    access_token: String,
    media_sessions: Arc<RwLock<HashMap<String, Arc<ProxySession>>>>,
    media_order: Arc<AsyncMutex<VecDeque<String>>>,
    passthrough_sessions: Arc<RwLock<HashMap<String, Arc<ProxySession>>>>,
    passthrough_order: Arc<AsyncMutex<VecDeque<String>>>,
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

        let state = ProxyState {
            access_token: access_token.clone(),
            media_sessions: Arc::clone(&media_sessions),
            passthrough_sessions: Arc::clone(&passthrough_sessions),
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

        let max_cache_bytes = Arc::new(AtomicUsize::new(config.max_cache_bytes));
        Ok(Self {
            port,
            access_token,
            media_sessions,
            media_order: Arc::new(AsyncMutex::new(VecDeque::new())),
            passthrough_sessions,
            passthrough_order: Arc::new(AsyncMutex::new(VecDeque::new())),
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

    /// Registers a lightweight zero-cache passthrough stream (thumbnails, artwork, subtitles)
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
                    // Keep RAM strictly bounded: only the most recent MAX_WARM_MEDIA_CACHES
                    // media sessions retain cached blocks; older ones free their RAM blocks.
                    let warm_cutoff = order.len().saturating_sub(MAX_WARM_MEDIA_CACHES);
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
            StreamKind::Passthrough => {
                let mut order = self.passthrough_order.lock().await;
                let mut map = self.passthrough_sessions.write().await;
                map.insert(session_id.clone(), session);
                order.push_back(session_id.clone());
                while order.len() > MAX_PASSTHROUGH_SESSIONS {
                    if let Some(evicted) = order.pop_front() {
                        map.remove(&evicted);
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
            // Stream-read at most `want_len` bytes instead of calling `resp.bytes().await`.
            // If an upstream ignores `Range` and replies `200 OK` on a 40 GB Blu-ray,
            // unbounded buffering would trigger an immediate OOM kill.
            let mut stream = resp.bytes_stream();
            let mut buf = BytesMut::with_capacity(want_len.min(block_size as usize));
            while let Some(chunk_res) = stream.next().await {
                let chunk = chunk_res
                    .map_err(|e| format!("failed reading block {block_idx}: {e}"))?;
                if buf.len().saturating_add(chunk.len()) >= want_len {
                    let remaining = want_len.saturating_sub(buf.len());
                    buf.extend_from_slice(&chunk[..remaining]);
                    break;
                }
                buf.extend_from_slice(&chunk);
            }
            let bytes = buf.freeze();
            Ok((bytes, ct, etag))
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

fn guess_mime_from_url(url: &str) -> String {
    let without_query = url.split(['?', '#']).next().unwrap_or(url);
    crate::models::infer_mime_type(without_query)
}

/// `HEAD /stream/{token}/{session_id}` — returns metadata headers without body.
async fn handle_head(
    State(state): State<ProxyState>,
    Path((token, session_id)): Path<(String, String)>,
) -> Response {
    if token != state.access_token {
        return StatusCode::FORBIDDEN.into_response();
    }
    let Some(session) = state.find_session(&session_id).await else {
        return StatusCode::NOT_FOUND.into_response();
    };
    let (resolved, _) = session.current_stream().await;
    if let Some(local_path) = resolved.url.strip_prefix("local://") {
        return serve_local_file(local_path, None, true).await;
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

/// `GET /stream/{token}/{session_id}` — serves Media sessions via sliding-window
/// concurrent read-ahead cache for multi-block Range streams, or streams directly
/// with cross-origin-safe redirects and 401/403/410 re-resolution.
async fn handle_stream(
    State(state): State<ProxyState>,
    Path((token, session_id)): Path<(String, String)>,
    headers: HeaderMap,
) -> Response {
    if token != state.access_token {
        return StatusCode::FORBIDDEN.into_response();
    }

    let Some(session) = state.find_session(&session_id).await else {
        return StatusCode::NOT_FOUND.into_response();
    };

    let (resolved, _) = session.current_stream().await;
    let range_str = headers
        .get(axum::http::header::RANGE)
        .and_then(|v| v.to_str().ok());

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
                return StatusCode::RANGE_NOT_SATISFIABLE.into_response();
            }
        }
    }

    // Pass-through path (Passthrough sessions, full-body GET, or sub-block files)
    // with manual cross-origin-safe redirects & 401/403/410 refresh.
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
            None => return StatusCode::RANGE_NOT_SATISFIABLE.into_response(),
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

    // Detect seeks outside the current sliding window and cancel obsolete read-ahead tasks.
    let prev_block = session.last_block.swap(start_block, Ordering::SeqCst);
    let window = state.config.read_ahead_blocks as u64 + 2;
    let is_seek = prev_block != u64::MAX
        && (start_block < prev_block || start_block > prev_block.saturating_add(window));
    let generation = if is_seek {
        let next = session.seek_generation.fetch_add(1, Ordering::SeqCst) + 1;
        let _ = session.seek_watch.send(next);
        next
    } else {
        session.seek_generation.load(Ordering::SeqCst)
    };

    let response_len = req_end - req_start + 1;
    let is_small_probe = start_block == end_block && response_len <= 128 * 1024;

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
}
