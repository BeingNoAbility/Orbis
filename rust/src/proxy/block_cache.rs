//! Sliding-window FIFO/RingBuffer block cache with deadlock-free `watch`
//! singleflight coalescing, seek-cancel read-ahead, and 64-bit-safe slice bounds.

use std::collections::{HashMap, VecDeque};
use std::sync::atomic::Ordering;
use std::sync::Arc;

use axum::body::Body;
use axum::http::{HeaderValue, StatusCode};
use axum::response::{IntoResponse, Response};
use bytes::{Bytes, BytesMut};
use futures_util::StreamExt;
use tokio::sync::watch;

use super::http_client::validate_content_range_start;
use super::local_stream::guess_mime_from_url;
use super::{send_with_refresh, ProxySession, ProxyState};

#[derive(Debug, Clone)]
pub(crate) struct BlockFetchError {
    pub(crate) status: StatusCode,
    pub(crate) message: String,
    pub(crate) is_aborted: bool,
}

impl BlockFetchError {
    fn aborted() -> Self {
        Self {
            status: StatusCode::BAD_GATEWAY,
            message: ABORTED_MARKER.to_string(),
            is_aborted: true,
        }
    }

    fn bad_gateway(message: impl Into<String>) -> Self {
        Self {
            status: StatusCode::BAD_GATEWAY,
            message: message.into(),
            is_aborted: false,
        }
    }

    fn upstream_status(status: StatusCode, message: impl Into<String>) -> Self {
        Self {
            status,
            message: message.into(),
            is_aborted: false,
        }
    }
}

type InFlightValue = Option<Result<Bytes, BlockFetchError>>;

const ABORTED_MARKER: &str = "__orbis_inflight_aborted__";

/// Bounded FIFO/RingBuffer block cache with deadlock-free `watch` in-flight coalescing.
pub(crate) struct BlockCache {
    max_blocks: usize,
    blocks: HashMap<u64, Bytes>,
    order: VecDeque<u64>,
    in_flight: HashMap<u64, (u64, watch::Sender<InFlightValue>)>,
    next_in_flight_id: u64,
    pub(crate) content_type: Option<String>,
    pub(crate) etag: Option<String>,
}

impl BlockCache {
    pub(crate) fn new(max_blocks: usize) -> Self {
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

    pub(crate) fn get(&self, block_idx: u64) -> Option<Bytes> {
        self.blocks.get(&block_idx).cloned()
    }

    pub(crate) fn has_or_in_flight(&self, block_idx: u64) -> bool {
        self.blocks.contains_key(&block_idx) || self.in_flight.contains_key(&block_idx)
    }

    pub(crate) fn insert(&mut self, block_idx: u64, data: Bytes) {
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

    pub(crate) fn clear_blocks(&mut self) {
        self.blocks.clear();
        self.order.clear();
    }
}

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
            let _ = tx.send(Some(Err(BlockFetchError::aborted())));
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

/// Computes `(slice_start, slice_end)` within a cached block without 32-bit truncation
/// on files >4 GiB (`req_end - block_start + 1` is clamped to `block_len` in `u64`
/// BEFORE converting to `usize`).
pub(crate) fn compute_block_slice_bounds(
    req_start: u64,
    req_end: u64,
    block_start: u64,
    block_len: usize,
) -> (usize, usize) {
    let block_len_u64 = u64::try_from(block_len).unwrap_or(u64::MAX);
    let start_u64 = req_start.saturating_sub(block_start).min(block_len_u64);
    let end_u64 = req_end
        .saturating_sub(block_start)
        .saturating_add(1)
        .min(block_len_u64);
    let slice_start = usize::try_from(start_u64).unwrap_or(block_len);
    let slice_end = usize::try_from(end_u64).unwrap_or(block_len);
    (slice_start, slice_end)
}

/// Fetches a single aligned block `[block_idx * block_size .. block_end]` from cache or upstream,
/// coalescing concurrent callers with deadlock-free `watch` subscriptions.
pub(crate) async fn fetch_block(
    state: &ProxyState,
    session: &Arc<ProxySession>,
    block_idx: u64,
    total_len: u64,
) -> Result<Bytes, BlockFetchError> {
    let block_size_usize = state.config.block_size.max(1);
    let block_size = u64::try_from(block_size_usize).unwrap_or(1);
    let start = block_idx.saturating_mul(block_size);
    if start >= total_len {
        return Ok(Bytes::new());
    }
    let end = start
        .saturating_add(block_size)
        .saturating_sub(1)
        .min(total_len.saturating_sub(1));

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
                if rx.wait_for(Option::is_some).await.is_ok() {
                    let outcome = rx.borrow().clone();
                    if let Some(res) = outcome {
                        match res {
                            Ok(bytes) => return Ok(bytes),
                            Err(ref err) if err.is_aborted => {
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
        let want_u64 = end.saturating_sub(start).saturating_add(1);
        let want_len = usize::try_from(want_u64).unwrap_or(block_size_usize);
        let result = async {
            let mut last_err: Option<BlockFetchError> = None;
            for attempt in 0..2 {
                let attempt_res = async {
                    let resp =
                        send_with_refresh(state, session, reqwest::Method::GET, Some(&range))
                            .await
                            .map_err(BlockFetchError::bad_gateway)?;
                    let raw_status = resp.status().as_u16();
                    let status =
                        StatusCode::from_u16(raw_status).unwrap_or(StatusCode::BAD_GATEWAY);
                    if raw_status == 206 {
                        validate_content_range_start(resp.headers(), start)
                            .map_err(BlockFetchError::bad_gateway)?;
                    } else if raw_status == 200 && start > 0 {
                        return Err(BlockFetchError::bad_gateway(format!(
                            "upstream ignored Range header (returned 200 OK for offset {start})"
                        )));
                    } else if raw_status != 200 {
                        return Err(BlockFetchError::upstream_status(
                            status,
                            format!("upstream returned {raw_status} for block {block_idx}"),
                        ));
                    }
                    let ct = resp
                        .headers()
                        .get(reqwest::header::CONTENT_TYPE)
                        .and_then(|v| v.to_str().ok())
                        .map(ToOwned::to_owned);
                    let etag = resp
                        .headers()
                        .get(reqwest::header::ETAG)
                        .and_then(|v| v.to_str().ok())
                        .map(ToOwned::to_owned);
                    // Stream-read at most `want_len` bytes instead of calling `resp.bytes().await`.
                    let mut stream = resp.bytes_stream();
                    let mut buf = BytesMut::with_capacity(want_len.min(block_size_usize));
                    while let Some(chunk_res) = stream.next().await {
                        let chunk = chunk_res.map_err(|e| {
                            BlockFetchError::bad_gateway(format!(
                                "failed reading block {block_idx}: {}",
                                e.without_url()
                            ))
                        })?;
                        if buf.len().saturating_add(chunk.len()) >= want_len {
                            let remaining = want_len.saturating_sub(buf.len());
                            if let Some(slice) = chunk.get(..remaining) {
                                buf.extend_from_slice(slice);
                            }
                            break;
                        }
                        buf.extend_from_slice(&chunk);
                    }
                    // Never cache or serve a truncated block.
                    if buf.len() < want_len {
                        return Err(BlockFetchError::bad_gateway(format!(
                            "short read for block {block_idx}: got {} of {want_len} bytes",
                            buf.len()
                        )));
                    }
                    let bytes = buf.freeze();
                    Ok((bytes, ct, etag))
                }
                .await;

                match attempt_res {
                    Ok(ok) => return Ok(ok),
                    Err(e) => {
                        let is_non_retryable_client_error =
                            e.status.is_client_error() && e.status != StatusCode::TOO_MANY_REQUESTS;
                        last_err = Some(e);
                        if attempt == 0 && !is_non_retryable_client_error {
                            continue;
                        }
                        break;
                    }
                }
            }
            Err(last_err.unwrap_or_else(|| BlockFetchError::bad_gateway("block fetch failed")))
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
        guard.tx = None;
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
    let block_size = u64::try_from(state.config.block_size.max(1)).unwrap_or(1);
    let last_file_block = (total_len - 1) / block_size;
    let ahead = u64::try_from(state.config.read_ahead_blocks).unwrap_or(0);
    let to_fetch: Vec<u64> = {
        let cache = session.cache.lock().await;
        (0..ahead)
            .map(|offset| first_ahead_block.saturating_add(offset))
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

pub(crate) async fn serve_from_window_cache(
    state: ProxyState,
    session: Arc<ProxySession>,
    req_start: u64,
    req_end: u64,
    total_len: u64,
    block_size: u64,
) -> Response {
    let start_block = req_start / block_size;
    let end_block = req_end / block_size;
    let response_len = req_end.saturating_sub(req_start).saturating_add(1);
    let is_small_probe = start_block == end_block && response_len <= 128 * 1024;

    let generation = if is_small_probe {
        session.seek_generation.load(Ordering::SeqCst)
    } else {
        let prev_block = session.last_block.swap(start_block, Ordering::SeqCst);
        let window = u64::try_from(state.config.read_ahead_blocks)
            .unwrap_or(0)
            .saturating_add(2);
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

    if !is_small_probe {
        spawn_read_ahead(
            state.clone(),
            Arc::clone(&session),
            start_block.saturating_add(1),
            total_len,
            generation,
        )
        .await;
    }

    let first_block = match fetch_block(&state, &session, start_block, total_len).await {
        Ok(b) => b,
        Err(err) => return (err.status, Body::from(err.message)).into_response(),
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
            if cur_block < end_block {
                sess.last_block.store(cur_block, Ordering::Relaxed);
                spawn_read_ahead(
                    st.clone(),
                    Arc::clone(&sess),
                    cur_block.saturating_add(1),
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
                            Err(std::io::Error::other(err.message)),
                            (end_block.saturating_add(1), None, st, sess, gen_id),
                        ));
                    }
                },
            };
            let block_start = cur_block.saturating_mul(block_size);
            let (slice_start, slice_end) =
                compute_block_slice_bounds(req_start, req_end, block_start, block_data.len());
            let chunk = if slice_start < slice_end {
                block_data.slice(slice_start..slice_end)
            } else {
                Bytes::new()
            };
            Some((
                Ok(chunk),
                (cur_block.saturating_add(1), None, st, sess, gen_id),
            ))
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

#[cfg(test)]
mod tests {
    use super::*;
    use crate::models::ResolvedStream;
    use crate::proxy::http_client::build_proxy_client;
    use crate::proxy::{LocalProxyServer, ProxyConfig};

    #[test]
    fn compute_block_slice_bounds_handles_over_4gib_ranges_safely() {
        let block_len = 2 * 1024 * 1024;
        // Exact 4 GiB boundary (u32::MAX + 1) previously wrapped to 0/1 on 32-bit targets.
        let (s, e) = compute_block_slice_bounds(0, 1u64 << 32, 0, block_len);
        assert_eq!((s, e), (0, block_len));

        // 10 GiB open-ended Range: bytes=1024-10_737_418_239 at block 0.
        let (s2, e2) = compute_block_slice_bounds(1024, 10 * (1u64 << 30) - 1, 0, block_len);
        assert_eq!((s2, e2), (1024, block_len));

        // Final partial tail block above 8 GiB.
        let block_start = 8 * (1u64 << 30);
        let (s3, e3) =
            compute_block_slice_bounds(block_start, block_start + 512 - 1, block_start, block_len);
        assert_eq!((s3, e3), (0, 512));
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
        let proxy = LocalProxyServer::start_with_client_and_config(
            &rt,
            build_proxy_client(false).unwrap(),
            cfg,
        )
        .await
        .unwrap();

        let mock_server = wiremock::MockServer::start().await;
        let full_payload: Vec<u8> = (0u8..32u8).collect();
        wiremock::Mock::given(wiremock::matchers::method("GET"))
            .and(wiremock::matchers::path("/video.mkv"))
            .and(wiremock::matchers::header("range", "bytes=0-15"))
            .respond_with(
                wiremock::ResponseTemplate::new(206)
                    .insert_header("content-range", "bytes 0-15/32")
                    .set_body_bytes(full_payload[..8].to_vec()),
            )
            .up_to_n_times(1)
            .mount(&mock_server)
            .await;
        wiremock::Mock::given(wiremock::matchers::method("GET"))
            .and(wiremock::matchers::path("/video.mkv"))
            .and(wiremock::matchers::header("range", "bytes=0-15"))
            .respond_with(
                wiremock::ResponseTemplate::new(206)
                    .insert_header("content-range", "bytes 0-15/32")
                    .set_body_bytes(full_payload[..16].to_vec()),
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

    #[tokio::test]
    async fn window_cache_preserves_upstream_http_403_404_and_423_statuses() {
        let rt = tokio::runtime::Handle::current();
        let cfg = ProxyConfig {
            block_size: 16,
            max_cache_bytes: 64,
            read_ahead_blocks: 0,
            max_redirects: 3,
        };
        let proxy = LocalProxyServer::start_with_client_and_config(
            &rt,
            build_proxy_client(false).unwrap(),
            cfg,
        )
        .await
        .unwrap();

        let mock_server = wiremock::MockServer::start().await;
        for (route, status_code) in [
            ("/forbidden.mkv", 403u16),
            ("/missing.mkv", 404u16),
            ("/locked.mkv", 423u16),
        ] {
            wiremock::Mock::given(wiremock::matchers::method("GET"))
                .and(wiremock::matchers::path(route))
                .respond_with(wiremock::ResponseTemplate::new(status_code))
                .mount(&mock_server)
                .await;

            let url = proxy
                .register_stream(ResolvedStream {
                    url: format!("{}{route}?sign=SENSITIVE_SIG", mock_server.uri()),
                    headers: Vec::new(),
                    content_length: Some(64),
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
            assert_eq!(
                resp.status().as_u16(),
                status_code,
                "block_cache must preserve upstream HTTP {status_code} instead of flattening to 502"
            );
            let body = resp.text().await.unwrap();
            assert!(!body.contains("SENSITIVE_SIG"));
        }
    }
}
