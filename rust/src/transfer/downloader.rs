//! Concurrent Range chunked downloader and resumable single-stream fallback.
//!
//! Hardened guarantees:
//! * Positional writes use `pwrite` (`write_all_at`) on Unix and atomic `OVERLAPPED`
//!   `FileExt::seek_write` on Windows — never sharing a mutable kernel file offset
//!   across concurrent handles.
//! * All HTTP requests use `send_preserving_headers` (same-origin Auth preserved,
//!   cross-origin Auth stripped, explicit anti-hotlink headers preserved).
//! * Expired 302 links (`401`/`403`/`410`) transparently re-resolve while preserving
//!   the folder password.
//! * Single-stream downloads resume from existing `.part` bytes via `Range: bytes=N-`
//!   when upstream honors `206 Partial Content`.

use std::fs::OpenOptions;
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use bytes::BytesMut;
use futures_util::StreamExt;
use tokio::io::{AsyncWriteExt, BufWriter};
use tokio::sync::{broadcast, Mutex as AsyncMutex, RwLock};
use tokio::task::JoinSet;

use crate::db::repository::TransferChunkRow;
use crate::db::Database;
use crate::error::{CoreError, CoreResult};
use crate::models::{ResolvedStream, TransferProgressEvent, TransferStatus};
use crate::proxy::send_preserving_headers;
use crate::storage::provider::StorageProvider;
use crate::transfer::aimd::{AimdController, TaskControl};
use crate::transfer::limiter::SharedRateLimiter;
use crate::transfer::manager::{now_ms, part_path_for, TransferConfig, PROGRESS_INTERVAL_MS};
use crate::transfer::planner::plan_chunks;

const MAX_REDIRECT_HOPS: usize = 5;
/// Per-worker write batching buffer (256 KiB) cutting `spawn_blocking` + `pwrite` overhead by 32x–64x.
const CHUNK_WRITE_BUFFER_BYTES: usize = 256 * 1024;

/// Shared stream resolution state with singleflight refresh on 401/403/410 expiry.
struct SharedStreamState {
    provider: Arc<dyn StorageProvider>,
    remote_path: String,
    folder_password: Option<String>,
    stream: RwLock<(ResolvedStream, u64)>,
    refresh_lock: AsyncMutex<()>,
}

impl SharedStreamState {
    fn new(
        provider: Arc<dyn StorageProvider>,
        remote_path: String,
        folder_password: Option<String>,
        initial: ResolvedStream,
    ) -> Self {
        Self {
            provider,
            remote_path,
            folder_password,
            stream: RwLock::new((initial, 1)),
            refresh_lock: AsyncMutex::new(()),
        }
    }

    async fn current(&self) -> (ResolvedStream, u64) {
        self.stream.read().await.clone()
    }

    async fn refresh_if_stale(&self, failed_epoch: u64) -> CoreResult<(ResolvedStream, u64)> {
        let _guard = self.refresh_lock.lock().await;
        {
            let current = self.stream.read().await;
            if current.1 != failed_epoch {
                return Ok(current.clone());
            }
        }
        let fresh = self
            .provider
            .resolve_stream(&self.remote_path, self.folder_password.as_deref())
            .await?;
        let mut guard = self.stream.write().await;
        let next_epoch = guard.1.wrapping_add(1);
        *guard = (fresh.clone(), next_epoch);
        Ok((fresh, next_epoch))
    }
}

struct UpstreamProbe {
    content_length: Option<i64>,
    accept_ranges: bool,
    etag: Option<String>,
}

async fn probe_upstream(http: &reqwest::Client, resolved: &ResolvedStream) -> UpstreamProbe {
    match send_preserving_headers(
        http,
        reqwest::Method::HEAD,
        resolved,
        None,
        MAX_REDIRECT_HOPS,
    )
    .await
    {
        Ok(resp) if resp.status().is_success() => {
            let content_length = resp
                .headers()
                .get(reqwest::header::CONTENT_LENGTH)
                .and_then(|v| v.to_str().ok())
                .and_then(|v| v.trim().parse::<i64>().ok())
                .or(resolved.content_length);
            let accept_ranges = resp
                .headers()
                .get(reqwest::header::ACCEPT_RANGES)
                .and_then(|v| v.to_str().ok())
                .map(|v| v.to_ascii_lowercase().contains("bytes"))
                .unwrap_or(false);
            let etag = resp
                .headers()
                .get(reqwest::header::ETAG)
                .or_else(|| resp.headers().get(reqwest::header::LAST_MODIFIED))
                .and_then(|v| v.to_str().ok())
                .map(|v| v.to_string());
            UpstreamProbe {
                content_length,
                accept_ranges,
                etag,
            }
        }
        _ => UpstreamProbe {
            content_length: resolved.content_length,
            accept_ranges: false,
            etag: None,
        },
    }
}

#[allow(clippy::too_many_arguments)]
pub(crate) async fn run_download(
    db: &Arc<Database>,
    http: &reqwest::Client,
    config: &TransferConfig,
    provider: Arc<dyn StorageProvider>,
    server_id: &str,
    task_id: &str,
    remote_path: &str,
    local_path: &str,
    max_concurrency: i32,
    control: &Arc<TaskControl>,
    rate_limiter: &Arc<SharedRateLimiter>,
    tx: &broadcast::Sender<TransferProgressEvent>,
) -> CoreResult<(i64, i64)> {
    db.update_transfer_status(task_id, TransferStatus::Running, None, now_ms())?;
    let _ = tx.send(TransferProgressEvent {
        task_id: task_id.to_string(),
        transferred_bytes: 0,
        total_bytes: 0,
        speed_bytes_per_sec: 0,
        status: TransferStatus::Running,
        error_message: None,
    });

    let folder_password = db
        .get_folder_password_for_path(server_id, remote_path)
        .ok()
        .flatten();
    let resolved = provider
        .resolve_stream(remote_path, folder_password.as_deref())
        .await?;
    let local = std::path::Path::new(local_path);
    if let Some(parent) = local.parent() {
        if !parent.as_os_str().is_empty() {
            tokio::fs::create_dir_all(parent).await.map_err(|e| {
                CoreError::Io(format!("failed to create {}: {e}", parent.display()))
            })?;
        }
    }

    let probe = probe_upstream(http, &resolved).await;
    let total_bytes = probe.content_length.unwrap_or(0);
    let can_chunk =
        probe.accept_ranges && total_bytes > config.min_chunk_size && max_concurrency > 1;

    if can_chunk {
        download_chunked(
            db,
            http,
            config,
            provider,
            resolved,
            folder_password,
            total_bytes,
            probe.etag,
            task_id,
            remote_path,
            local_path,
            max_concurrency,
            control,
            rate_limiter,
            tx,
        )
        .await
    } else {
        download_single_stream(
            db,
            http,
            config,
            resolved,
            probe.accept_ranges,
            probe.content_length,
            probe.etag,
            task_id,
            remote_path,
            local_path,
            control,
            rate_limiter,
            tx,
        )
        .await
    }
}

#[allow(clippy::too_many_arguments)]
async fn download_chunked(
    db: &Arc<Database>,
    http: &reqwest::Client,
    config: &TransferConfig,
    provider: Arc<dyn StorageProvider>,
    initial_stream: ResolvedStream,
    folder_password: Option<String>,
    total_bytes: i64,
    upstream_etag: Option<String>,
    task_id: &str,
    remote_path: &str,
    local_path: &str,
    max_concurrency: i32,
    control: &Arc<TaskControl>,
    rate_limiter: &Arc<SharedRateLimiter>,
    tx: &broadcast::Sender<TransferProgressEvent>,
) -> CoreResult<(i64, i64)> {
    let part_path = part_path_for(local_path);
    let existing_task = db.get_transfer_task(task_id)?;
    let existing_chunks = db.list_transfer_chunks_with_progress(task_id)?;

    let part_exists_with_size = tokio::fs::metadata(&part_path)
        .await
        .map(|m| m.len() == total_bytes as u64)
        .unwrap_or(false);
    let etag_matches = match (
        &existing_task.as_ref().and_then(|t| t.etag.clone()),
        &upstream_etag,
    ) {
        (Some(old), Some(cur)) => old == cur,
        (None, None) => true,
        _ => false,
    };
    let size_matches = existing_task
        .as_ref()
        .map(|t| t.total_bytes == total_bytes)
        .unwrap_or(false);

    let chunks: Vec<TransferChunkRow> =
        if part_exists_with_size && etag_matches && size_matches && !existing_chunks.is_empty() {
            existing_chunks
        } else {
            let part_clone = part_path.clone();
            tokio::task::spawn_blocking(move || -> CoreResult<()> {
                let file = OpenOptions::new()
                    .create(true)
                    .write(true)
                    .truncate(true)
                    .open(&part_clone)
                    .map_err(|e| CoreError::Io(format!("failed to create {part_clone}: {e}")))?;
                file.set_len(total_bytes as u64).map_err(|e| {
                    CoreError::Io(format!("failed to preallocate {part_clone}: {e}"))
                })?;
                Ok(())
            })
            .await
            .map_err(|e| CoreError::Io(format!("preallocate task panicked: {e}")))??;

            let planned = plan_chunks(total_bytes, config.min_chunk_size, max_concurrency);
            let tuples: Vec<(i32, i64, i64)> =
                planned.iter().map(|c| (c.index, c.start, c.end)).collect();
            db.save_transfer_chunks(task_id, &tuples)?;
            planned
                .into_iter()
                .map(|c| TransferChunkRow {
                    chunk_index: c.index,
                    start_byte: c.start,
                    end_byte: c.end,
                    downloaded_bytes: 0,
                    completed: false,
                })
                .collect()
        };

    let already_downloaded: i64 = chunks
        .iter()
        .map(|c| {
            if c.completed {
                c.end_byte - c.start_byte + 1
            } else {
                c.downloaded_bytes
            }
        })
        .sum();

    if let Some(mut task) = existing_task {
        task.total_bytes = total_bytes;
        task.transferred_bytes = already_downloaded;
        task.status = TransferStatus::Running;
        task.etag = upstream_etag;
        task.updated_at = now_ms();
        let _ = db.update_transfer_task_if_exists(&task)?;
    }

    let part_open = part_path.clone();
    let file = Arc::new(
        tokio::task::spawn_blocking(move || {
            OpenOptions::new()
                .read(true)
                .write(true)
                .open(&part_open)
                .map_err(|e| CoreError::Io(format!("failed to open {part_open}: {e}")))
        })
        .await
        .map_err(|e| CoreError::Io(format!("open task panicked: {e}")))??,
    );

    let shared_stream = Arc::new(SharedStreamState::new(
        provider,
        remote_path.to_string(),
        folder_password,
        initial_stream,
    ));
    let aimd = Arc::new(AimdController::new(max_concurrency as usize));
    let transferred_total = Arc::new(AtomicI64::new(already_downloaded));
    let progress_gate = Arc::new(Mutex::new((Instant::now(), already_downloaded)));

    let (abort_tx, _) = tokio::sync::watch::channel(false);
    let mut join_set = JoinSet::new();
    for chunk in chunks {
        if chunk.completed {
            continue;
        }
        let db = Arc::clone(db);
        let http = http.clone();
        let config = config.clone();
        let file = Arc::clone(&file);
        let shared_stream = Arc::clone(&shared_stream);
        let aimd = Arc::clone(&aimd);
        let transferred_total = Arc::clone(&transferred_total);
        let progress_gate = Arc::clone(&progress_gate);
        let control = Arc::clone(control);
        let rate_limiter = Arc::clone(rate_limiter);
        let tx = tx.clone();
        let task_id = task_id.to_string();
        let abort_rx = abort_tx.subscribe();

        join_set.spawn(async move {
            download_single_chunk(
                &db,
                &http,
                &config,
                &file,
                &shared_stream,
                &aimd,
                &transferred_total,
                &progress_gate,
                &control,
                abort_rx,
                &rate_limiter,
                &tx,
                &task_id,
                total_bytes,
                chunk,
            )
            .await
        });
    }

    let mut first_err: Option<CoreError> = None;
    while let Some(res) = join_set.join_next().await {
        match res {
            Ok(Ok(())) => {}
            Ok(Err(err)) => {
                if first_err.is_none() {
                    first_err = Some(err);
                }
                // On pause or cancel, NEVER call `join_set.abort_all()` — let sibling
                // chunks observe `control.stopped()` cooperatively so each flushes its
                // buffer & SQLite checkpoint and releases its `Arc<File>` cleanly before
                // returning (avoiding lost progress & Windows `ERROR_SHARING_VIOLATION`).
                // On a non-stop fatal chunk failure, signal siblings via `abort_tx` so
                // they also exit cooperatively without detaching `spawn_blocking` writes.
                if !control.is_stopped() {
                    let _ = abort_tx.send(true);
                }
            }
            Err(join_err) => {
                if first_err.is_none() {
                    first_err = Some(CoreError::Io(format!("chunk worker panicked: {join_err}")));
                }
                let _ = abort_tx.send(true);
            }
        }
    }

    if let Some(err) = first_err {
        drop(file);
        if control.is_cancelled() {
            let _ = tokio::fs::remove_file(&part_path).await;
            return Err(CoreError::Cancelled);
        }
        if control.is_paused() {
            let saved = transferred_total.load(Ordering::SeqCst);
            let _ = db.update_transfer_progress(
                task_id,
                saved,
                total_bytes,
                TransferStatus::Paused,
                None,
                now_ms(),
            );
            return Err(CoreError::Cancelled);
        }
        return Err(err);
    }

    if control.is_cancelled() {
        drop(file);
        let _ = tokio::fs::remove_file(&part_path).await;
        return Err(CoreError::Cancelled);
    }
    if control.is_paused() {
        drop(file);
        return Err(CoreError::Cancelled);
    }

    let file_to_sync = Arc::clone(&file);
    let part_label = part_path.clone();
    tokio::task::spawn_blocking(move || {
        file_to_sync
            .sync_data()
            .map_err(|e| CoreError::Io(format!("failed to sync {part_label}: {e}")))
    })
    .await
    .map_err(|e| CoreError::Io(format!("sync task panicked: {e}")))??;
    drop(file);

    tokio::fs::rename(&part_path, local_path)
        .await
        .map_err(|e| CoreError::Io(format!("failed to finalize {local_path}: {e}")))?;

    let final_bytes = transferred_total.load(Ordering::SeqCst).max(total_bytes);
    Ok((final_bytes, total_bytes))
}

async fn wait_sibling_abort(rx: &mut tokio::sync::watch::Receiver<bool>) {
    if *rx.borrow() {
        return;
    }
    while rx.changed().await.is_ok() {
        if *rx.borrow() {
            return;
        }
    }
    std::future::pending::<()>().await;
}

async fn sleep_or_interrupt(
    duration: Duration,
    control: &TaskControl,
    abort_rx: &mut tokio::sync::watch::Receiver<bool>,
) -> bool {
    if control.is_stopped() || *abort_rx.borrow() {
        return true;
    }
    tokio::select! {
        biased;
        _ = control.stopped() => true,
        _ = wait_sibling_abort(abort_rx) => true,
        _ = tokio::time::sleep(duration) => control.is_stopped() || *abort_rx.borrow(),
    }
}

#[allow(clippy::too_many_arguments)]
async fn download_single_chunk(
    db: &Arc<Database>,
    http: &reqwest::Client,
    config: &TransferConfig,
    file: &Arc<std::fs::File>,
    shared_stream: &Arc<SharedStreamState>,
    aimd: &Arc<AimdController>,
    transferred_total: &Arc<AtomicI64>,
    progress_gate: &Arc<Mutex<(Instant, i64)>>,
    control: &Arc<TaskControl>,
    mut abort_rx: tokio::sync::watch::Receiver<bool>,
    rate_limiter: &Arc<SharedRateLimiter>,
    tx: &broadcast::Sender<TransferProgressEvent>,
    task_id: &str,
    total_bytes: i64,
    chunk: TransferChunkRow,
) -> CoreResult<()> {
    let expected_len = chunk.end_byte - chunk.start_byte + 1;
    let mut chunk_downloaded = chunk.downloaded_bytes.clamp(0, expected_len);
    let mut attempt = 0usize;

    while chunk_downloaded < expected_len {
        if control.is_stopped() || *abort_rx.borrow() {
            return Err(CoreError::Cancelled);
        }

        let _permit = tokio::select! {
            biased;
            _ = wait_sibling_abort(&mut abort_rx) => return Err(CoreError::Cancelled),
            res = aimd.acquire(control) => res?,
        };
        let (resolved, epoch) = shared_stream.current().await;
        let range_start = chunk.start_byte + chunk_downloaded;
        let range_end = chunk.end_byte;
        let range_hdr = format!("bytes={range_start}-{range_end}");

        let send_outcome = tokio::select! {
            biased;
            _ = control.stopped() => return Err(CoreError::Cancelled),
            _ = wait_sibling_abort(&mut abort_rx) => return Err(CoreError::Cancelled),
            res = tokio::time::timeout(
                config.stall_timeout,
                send_preserving_headers(
                    http,
                    reqwest::Method::GET,
                    &resolved,
                    Some(&range_hdr),
                    MAX_REDIRECT_HOPS,
                ),
            ) => res,
        };
        let resp = match send_outcome {
            Ok(Ok(r)) => r,
            Ok(Err(e)) => {
                attempt += 1;
                if attempt > config.max_chunk_retries {
                    return Err(CoreError::Network(e.without_url().to_string()));
                }
                if sleep_or_interrupt(
                    backoff_delay(config.base_backoff, attempt),
                    control,
                    &mut abort_rx,
                )
                .await
                {
                    return Err(CoreError::Cancelled);
                }
                continue;
            }
            Err(_) => {
                attempt += 1;
                if attempt > config.max_chunk_retries {
                    return Err(CoreError::Network(format!(
                        "chunk {} stalled connecting",
                        chunk.chunk_index
                    )));
                }
                if sleep_or_interrupt(
                    backoff_delay(config.base_backoff, attempt),
                    control,
                    &mut abort_rx,
                )
                .await
                {
                    return Err(CoreError::Cancelled);
                }
                continue;
            }
        };

        let status = resp.status().as_u16();
        if status == 429 {
            aimd.on_rate_limited();
            let retry_after = resp
                .headers()
                .get(reqwest::header::RETRY_AFTER)
                .and_then(|v| v.to_str().ok())
                .and_then(|v| v.trim().parse::<u64>().ok());
            attempt += 1;
            if attempt > config.max_chunk_retries {
                return Err(CoreError::RateLimited {
                    retry_after_secs: retry_after.map(|s| s as i64),
                });
            }
            let wait = retry_after
                .map(|s| Duration::from_secs(s).min(Duration::from_secs(30)))
                .unwrap_or_else(|| backoff_delay(config.base_backoff, attempt));
            drop(_permit);
            if sleep_or_interrupt(wait, control, &mut abort_rx).await {
                return Err(CoreError::Cancelled);
            }
            continue;
        }

        if matches!(status, 401 | 403 | 410) {
            attempt += 1;
            if attempt > config.max_chunk_retries {
                return Err(CoreError::Auth(format!(
                    "stream link expired ({status}) on chunk {}",
                    chunk.chunk_index
                )));
            }
            let _ = shared_stream.refresh_if_stale(epoch).await?;
            continue;
        }

        if status != 206 && !(status == 200 && range_start == 0) {
            attempt += 1;
            if attempt > config.max_chunk_retries {
                return Err(CoreError::Upstream {
                    status,
                    message: format!("unexpected status {status} for chunk {}", chunk.chunk_index),
                });
            }
            if sleep_or_interrupt(
                backoff_delay(config.base_backoff, attempt),
                control,
                &mut abort_rx,
            )
            .await
            {
                return Err(CoreError::Cancelled);
            }
            continue;
        }

        let mut body_stream = resp.bytes_stream();
        let mut stalled = false;
        let mut write_buf = BytesMut::with_capacity(CHUNK_WRITE_BUFFER_BYTES);
        let mut last_buf_flush = Instant::now();

        while chunk_downloaded + write_buf.len() as i64 <= expected_len {
            if chunk_downloaded + write_buf.len() as i64 >= expected_len {
                break;
            }
            if control.is_stopped() || *abort_rx.borrow() {
                if !control.is_cancelled() && !*abort_rx.borrow() {
                    let _ = flush_chunk_buffer(
                        &mut write_buf,
                        chunk.start_byte,
                        &mut chunk_downloaded,
                        file,
                    )
                    .await;
                    let _ = db.update_transfer_chunk_progress(
                        task_id,
                        chunk.chunk_index,
                        chunk_downloaded,
                        false,
                    );
                }
                return Err(CoreError::Cancelled);
            }
            let next_item = tokio::select! {
                biased;
                _ = control.stopped() => {
                    if !control.is_cancelled() {
                        let _ = flush_chunk_buffer(
                            &mut write_buf,
                            chunk.start_byte,
                            &mut chunk_downloaded,
                            file,
                        )
                        .await;
                        let _ = db.update_transfer_chunk_progress(
                            task_id,
                            chunk.chunk_index,
                            chunk_downloaded,
                            false,
                        );
                    }
                    return Err(CoreError::Cancelled);
                }
                _ = wait_sibling_abort(&mut abort_rx) => {
                    let _ = flush_chunk_buffer(
                        &mut write_buf,
                        chunk.start_byte,
                        &mut chunk_downloaded,
                        file,
                    )
                    .await;
                    let _ = db.update_transfer_chunk_progress(
                        task_id,
                        chunk.chunk_index,
                        chunk_downloaded,
                        false,
                    );
                    return Err(CoreError::Cancelled);
                }
                res = tokio::time::timeout(config.stall_timeout, body_stream.next()) => res,
            };
            let bytes = match next_item {
                Ok(Some(Ok(b))) => b,
                Ok(Some(Err(_))) | Err(_) => {
                    stalled = true;
                    break;
                }
                Ok(None) => break,
            };
            let remaining = (expected_len - chunk_downloaded - write_buf.len() as i64) as usize;
            let to_write = bytes.len().min(remaining);
            if to_write == 0 {
                break;
            }
            write_buf.extend_from_slice(&bytes[..to_write]);
            rate_limiter.acquire(to_write, control).await;
            let current_total =
                transferred_total.fetch_add(to_write as i64, Ordering::SeqCst) + to_write as i64;

            let ready_to_flush = write_buf.len() >= CHUNK_WRITE_BUFFER_BYTES
                || (chunk_downloaded + write_buf.len() as i64) >= expected_len
                || last_buf_flush.elapsed().as_millis() >= PROGRESS_INTERVAL_MS;
            if ready_to_flush {
                flush_chunk_buffer(
                    &mut write_buf,
                    chunk.start_byte,
                    &mut chunk_downloaded,
                    file,
                )
                .await?;
                last_buf_flush = Instant::now();
                maybe_emit_progress(
                    db,
                    progress_gate,
                    tx,
                    task_id,
                    current_total,
                    total_bytes,
                    chunk.chunk_index,
                    chunk_downloaded,
                );
            }
        }

        if !write_buf.is_empty() && !control.is_cancelled() {
            flush_chunk_buffer(
                &mut write_buf,
                chunk.start_byte,
                &mut chunk_downloaded,
                file,
            )
            .await?;
        }

        if control.is_stopped() || *abort_rx.borrow() {
            if !control.is_cancelled() {
                let _ = db.update_transfer_chunk_progress(
                    task_id,
                    chunk.chunk_index,
                    chunk_downloaded,
                    chunk_downloaded >= expected_len,
                );
            }
            return Err(CoreError::Cancelled);
        }

        if chunk_downloaded >= expected_len {
            db.update_transfer_chunk_progress(task_id, chunk.chunk_index, expected_len, true)?;
            aimd.on_success();
            return Ok(());
        }

        let _ =
            db.update_transfer_chunk_progress(task_id, chunk.chunk_index, chunk_downloaded, false);
        attempt += 1;
        if attempt > config.max_chunk_retries {
            return Err(CoreError::Network(format!(
                "chunk {} incomplete ({chunk_downloaded}/{expected_len}, stalled={stalled})",
                chunk.chunk_index
            )));
        }
        if sleep_or_interrupt(
            backoff_delay(config.base_backoff, attempt),
            control,
            &mut abort_rx,
        )
        .await
        {
            return Err(CoreError::Cancelled);
        }
    }

    Ok(())
}

async fn flush_chunk_buffer(
    buf: &mut BytesMut,
    start_byte: i64,
    downloaded: &mut i64,
    file: &Arc<std::fs::File>,
) -> CoreResult<()> {
    if buf.is_empty() {
        return Ok(());
    }
    let offset = (start_byte + *downloaded) as u64;
    let payload = buf.split().freeze();
    let written = payload.len() as i64;
    let file_clone = Arc::clone(file);
    tokio::task::spawn_blocking(move || write_at_offset(&file_clone, offset, &payload))
        .await
        .map_err(|e| CoreError::Io(format!("disk write task panicked: {e}")))??;
    *downloaded += written;
    Ok(())
}

/// Atomic offset write that never touches a shared kernel file pointer.
#[cfg(unix)]
pub(crate) fn write_at_offset(file: &std::fs::File, offset: u64, buf: &[u8]) -> CoreResult<()> {
    use std::os::unix::fs::FileExt;
    file.write_all_at(buf, offset)
        .map_err(|e| CoreError::Io(format!("failed positional write at {offset}: {e}")))
}

/// Atomic `OVERLAPPED` offset write on Windows — completely immune to the
/// `DuplicateHandle` shared-file-pointer corruption bug.
#[cfg(windows)]
pub(crate) fn write_at_offset(
    file: &std::fs::File,
    mut offset: u64,
    mut buf: &[u8],
) -> CoreResult<()> {
    use std::os::windows::fs::FileExt;
    while !buf.is_empty() {
        let written = file
            .seek_write(buf, offset)
            .map_err(|e| CoreError::Io(format!("failed positional write at {offset}: {e}")))?;
        if written == 0 {
            return Err(CoreError::Io(format!(
                "short positional write (0 bytes) at {offset}"
            )));
        }
        offset += written as u64;
        buf = &buf[written..];
    }
    Ok(())
}

#[allow(clippy::too_many_arguments)]
fn maybe_emit_progress(
    db: &Arc<Database>,
    progress_gate: &Arc<Mutex<(Instant, i64)>>,
    tx: &broadcast::Sender<TransferProgressEvent>,
    task_id: &str,
    current_total: i64,
    total_bytes: i64,
    chunk_index: i32,
    chunk_downloaded: i64,
) {
    let maybe_speed = {
        let Ok(mut gate) = progress_gate.lock() else {
            return;
        };
        if gate.0.elapsed().as_millis() < PROGRESS_INTERVAL_MS {
            None
        } else {
            let elapsed_secs = gate.0.elapsed().as_secs_f64().max(0.001);
            let delta = (current_total - gate.1).max(0);
            let speed = (delta as f64 / elapsed_secs) as i64;
            *gate = (Instant::now(), current_total);
            Some(speed)
        }
    };
    if let Some(speed) = maybe_speed {
        let _ = db.update_transfer_chunk_progress(task_id, chunk_index, chunk_downloaded, false);
        let _ = db.update_transfer_progress(
            task_id,
            current_total,
            total_bytes,
            TransferStatus::Running,
            None,
            now_ms(),
        );
        let _ = tx.send(TransferProgressEvent {
            task_id: task_id.to_string(),
            transferred_bytes: current_total,
            total_bytes,
            speed_bytes_per_sec: speed,
            status: TransferStatus::Running,
            error_message: None,
        });
    }
}

fn backoff_delay(base: Duration, attempt: usize) -> Duration {
    let shift = attempt.saturating_sub(1).min(5) as u32;
    base.saturating_mul(1u32 << shift)
}

#[allow(clippy::too_many_arguments)]
async fn download_single_stream(
    db: &Arc<Database>,
    http: &reqwest::Client,
    config: &TransferConfig,
    resolved: ResolvedStream,
    probe_accept_ranges: bool,
    probed_total: Option<i64>,
    probed_etag: Option<String>,
    task_id: &str,
    remote_path: &str,
    local_path: &str,
    control: &Arc<TaskControl>,
    rate_limiter: &Arc<SharedRateLimiter>,
    tx: &broadcast::Sender<TransferProgressEvent>,
) -> CoreResult<(i64, i64)> {
    let part_path = part_path_for(local_path);
    let existing_task = db.get_transfer_task(task_id)?;
    let had_chunked_rows = !db.list_transfer_chunks(task_id)?.is_empty();
    if had_chunked_rows {
        // Prior attempt preallocated a sparse `.part` file for multi-chunk mode.
        // Never append to a sparse chunked `.part` in single-stream mode!
        let _ = db.save_transfer_chunks(task_id, &[]);
        let _ = tokio::fs::remove_file(&part_path).await;
    }
    let existing_part_len = if had_chunked_rows {
        0
    } else {
        tokio::fs::metadata(&part_path)
            .await
            .map(|m| m.len() as i64)
            .unwrap_or(0)
    };
    let stored_etag = existing_task.as_ref().and_then(|t| t.etag.clone());
    let etag_ok = match (&stored_etag, &probed_etag) {
        (Some(old), Some(cur)) => old == cur,
        (None, _) | (_, None) => true,
    };
    let expected_total = probed_total
        .filter(|&n| n > 0)
        .or_else(|| resolved.content_length.filter(|&n| n > 0))
        .or_else(|| {
            existing_task
                .as_ref()
                .map(|t| t.total_bytes)
                .filter(|&n| n > 0)
        });
    let effective_accept_ranges = probe_accept_ranges && resolved.accept_ranges;
    let mut resume_offset = if existing_part_len > 0
        && etag_ok
        && effective_accept_ranges
        && expected_total.is_none_or(|tot| existing_part_len < tot)
    {
        existing_part_len
    } else {
        0
    };

    let response = loop {
        let range_hdr = if resume_offset > 0 {
            Some(format!("bytes={resume_offset}-"))
        } else {
            None
        };
        let resp = tokio::select! {
            biased;
            _ = control.stopped() => return Err(CoreError::Cancelled),
            res = tokio::time::timeout(
                config.stall_timeout,
                send_preserving_headers(
                    http,
                    reqwest::Method::GET,
                    &resolved,
                    range_hdr.as_deref(),
                    MAX_REDIRECT_HOPS,
                ),
            ) => res.map_err(|_| CoreError::Network(format!("connect/response stalled for {remote_path}")))??,
        };
        if resp.status().as_u16() == 416 && resume_offset > 0 {
            // Stale `.part` size >= remote size: discard `.part` and retry cleanly from 0.
            resume_offset = 0;
            let _ = tokio::fs::remove_file(&part_path).await;
            continue;
        }
        break resp;
    };

    let status = response.status();
    if status.as_u16() == 429 {
        return Err(CoreError::RateLimited {
            retry_after_secs: response
                .headers()
                .get(reqwest::header::RETRY_AFTER)
                .and_then(|v| v.to_str().ok())
                .and_then(|v| v.trim().parse::<i64>().ok()),
        });
    }
    if !status.is_success() {
        return Err(CoreError::Upstream {
            status: status.as_u16(),
            message: format!("download failed for {remote_path}"),
        });
    }

    let resumed = status.as_u16() == 206 && resume_offset > 0;
    let body_len = response
        .headers()
        .get(reqwest::header::CONTENT_LENGTH)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.trim().parse::<i64>().ok());
    let total = if resumed {
        body_len
            .map(|rem| rem + resume_offset)
            .or(resolved.content_length)
            .unwrap_or(0)
    } else {
        body_len.or(resolved.content_length).unwrap_or(0)
    };

    let etag = response
        .headers()
        .get(reqwest::header::ETAG)
        .and_then(|v| v.to_str().ok())
        .map(|v| v.to_string())
        .or(probed_etag);

    let mut transferred: i64 = if resumed { resume_offset } else { 0 };
    if let Some(mut updated) = existing_task {
        updated.total_bytes = total;
        updated.transferred_bytes = transferred;
        updated.status = TransferStatus::Running;
        updated.etag = etag;
        updated.updated_at = now_ms();
        let _ = db.update_transfer_task_if_exists(&updated)?;
    }

    let raw_file = if resumed {
        tokio::fs::OpenOptions::new()
            .append(true)
            .open(&part_path)
            .await
            .map_err(|e| CoreError::Io(format!("failed to reopen {part_path}: {e}")))?
    } else {
        tokio::fs::File::create(&part_path)
            .await
            .map_err(|e| CoreError::Io(format!("failed to create {part_path}: {e}")))?
    };
    let mut file = BufWriter::with_capacity(CHUNK_WRITE_BUFFER_BYTES, raw_file);

    let mut stream = response.bytes_stream();
    let mut last_flush = Instant::now();
    let mut last_bytes = transferred;

    loop {
        if control.is_cancelled() {
            drop(file);
            let _ = tokio::fs::remove_file(&part_path).await;
            return Err(CoreError::Cancelled);
        }
        if control.is_paused() {
            let _ = file.flush().await;
            drop(file);
            let _ = db.update_transfer_progress(
                task_id,
                transferred,
                total,
                TransferStatus::Paused,
                None,
                now_ms(),
            );
            return Err(CoreError::Cancelled);
        }
        let next = tokio::select! {
            biased;
            _ = control.stopped() => {
                if control.is_cancelled() {
                    drop(file);
                    let _ = tokio::fs::remove_file(&part_path).await;
                } else {
                    let _ = file.flush().await;
                    drop(file);
                    let _ = db.update_transfer_progress(
                        task_id,
                        transferred,
                        total,
                        TransferStatus::Paused,
                        None,
                        now_ms(),
                    );
                }
                return Err(CoreError::Cancelled);
            }
            res = tokio::time::timeout(config.stall_timeout, stream.next()) => {
                res.map_err(|_| CoreError::Network(format!("stream stalled for {remote_path}")))?
            }
        };
        let Some(chunk) = next else {
            break;
        };
        let bytes = chunk?;
        file.write_all(&bytes)
            .await
            .map_err(|e| CoreError::Io(format!("failed to write {part_path:?}: {e}")))?;
        rate_limiter.acquire(bytes.len(), control).await;
        transferred += bytes.len() as i64;

        if last_flush.elapsed().as_millis() >= PROGRESS_INTERVAL_MS {
            let elapsed_secs = last_flush.elapsed().as_secs_f64().max(0.001);
            let speed = (((transferred - last_bytes) as f64) / elapsed_secs) as i64;
            last_flush = Instant::now();
            last_bytes = transferred;
            db.update_transfer_progress(
                task_id,
                transferred,
                total,
                TransferStatus::Running,
                None,
                now_ms(),
            )?;
            let _ = tx.send(TransferProgressEvent {
                task_id: task_id.to_string(),
                transferred_bytes: transferred,
                total_bytes: total,
                speed_bytes_per_sec: speed,
                status: TransferStatus::Running,
                error_message: None,
            });
        }
    }

    file.flush()
        .await
        .map_err(|e| CoreError::Io(format!("failed to flush {part_path:?}: {e}")))?;
    drop(file);

    if control.is_cancelled() {
        let _ = tokio::fs::remove_file(&part_path).await;
        return Err(CoreError::Cancelled);
    }
    if control.is_paused() {
        return Err(CoreError::Cancelled);
    }

    tokio::fs::rename(&part_path, local_path)
        .await
        .map_err(|e| CoreError::Io(format!("failed to finalize {local_path}: {e}")))?;

    let final_total = if total > 0 { total } else { transferred };
    Ok((transferred, final_total))
}
