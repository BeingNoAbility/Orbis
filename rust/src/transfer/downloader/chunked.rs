//! Concurrent multi-chunk HTTP Range downloader with AIMD 429 control,
//! 64-bit-safe slice arithmetic, `206 Content-Range` validation, and progress-aware retry reset.

use std::fs::OpenOptions;
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use bytes::BytesMut;
use futures_util::StreamExt;
use tokio::task::JoinSet;

use super::io::{
    backoff_delay, flush_chunk_buffer, maybe_emit_progress, sleep_or_interrupt, wait_sibling_abort,
};
use super::{SharedStreamState, CHUNK_WRITE_BUFFER_BYTES, MAX_REDIRECT_HOPS};
use crate::db::repository::TransferChunkRow;
use crate::error::{CoreError, CoreResult};
use crate::models::{ResolvedStream, TransferStatus};
use crate::proxy::http_client::validate_content_range_start;
use crate::proxy::send_preserving_headers;
use crate::storage::parse_retry_after;
use crate::transfer::aimd::AimdController;
use crate::transfer::context::{DownloadRequest, TransferContext};
use crate::transfer::manager::{now_ms, part_path_for, TransferConfig, PROGRESS_INTERVAL_MS};
use crate::transfer::planner::plan_chunks;

/// Shared worker state passed to every concurrent chunk task.
#[derive(Clone)]
struct ChunkWorkerContext {
    transfer: TransferContext,
    http: reqwest::Client,
    config: TransferConfig,
    file: Arc<std::fs::File>,
    shared_stream: Arc<SharedStreamState>,
    aimd: Arc<AimdController>,
    transferred_total: Arc<AtomicI64>,
    progress_gate: Arc<Mutex<(Instant, i64)>>,
    total_bytes: i64,
}

/// Computes remaining chunk bytes to copy without 32-bit `usize` truncation on >4 GiB chunks.
pub(crate) fn compute_chunk_remaining(
    expected_len: i64,
    chunk_downloaded: i64,
    buffered_len: usize,
    incoming_len: usize,
) -> usize {
    let buffered_i64 = i64::try_from(buffered_len).unwrap_or(i64::MAX);
    let rem_i64 = expected_len
        .saturating_sub(chunk_downloaded)
        .saturating_sub(buffered_i64)
        .max(0);
    incoming_len.min(usize::try_from(rem_i64).unwrap_or(usize::MAX))
}

pub(super) async fn download_chunked(
    ctx: &TransferContext,
    req: DownloadRequest,
    initial_stream: ResolvedStream,
    folder_password: Option<String>,
    total_bytes: i64,
    upstream_etag: Option<String>,
) -> CoreResult<(i64, i64)> {
    let part_path = part_path_for(&req.local_path);
    let tid = ctx.task_id.clone();
    let (existing_task, existing_chunks) = ctx
        .db
        .run_blocking(move |db| {
            Ok((
                db.get_transfer_task(&tid)?,
                db.list_transfer_chunks_with_progress(&tid)?,
            ))
        })
        .await?;

    let total_u64 = u64::try_from(total_bytes)
        .map_err(|_| CoreError::InvalidArgument("negative download total_bytes".to_string()))?;
    let part_exists_with_size = tokio::fs::metadata(&part_path)
        .await
        .is_ok_and(|m| m.len() == total_u64);
    let etag_matches = match (
        existing_task.as_ref().and_then(|t| t.etag.as_ref()),
        upstream_etag.as_ref(),
    ) {
        (Some(old), Some(cur)) => old == cur,
        (None, None) => true,
        (Some(_), None) | (None, Some(_)) => false,
    };
    let size_matches = existing_task
        .as_ref()
        .is_some_and(|t| t.total_bytes == total_bytes);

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
                file.set_len(total_u64).map_err(|e| {
                    CoreError::Io(format!("failed to preallocate {part_clone}: {e}"))
                })?;
                Ok(())
            })
            .await
            .map_err(|e| CoreError::Io(format!("preallocate task panicked: {e}")))??;

            let planned = plan_chunks(total_bytes, req.config.min_chunk_size, req.max_concurrency);
            let tuples: Vec<(i32, i64, i64)> =
                planned.iter().map(|c| (c.index, c.start, c.end)).collect();
            let tid_c = ctx.task_id.clone();
            ctx.db
                .run_blocking(move |db| db.save_transfer_chunks(&tid_c, &tuples))
                .await?;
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
                c.end_byte.saturating_sub(c.start_byte).saturating_add(1)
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
        let _ = ctx
            .db
            .run_blocking(move |db| db.update_transfer_task_if_exists(&task))
            .await?;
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
        req.provider,
        req.remote_path,
        folder_password,
        initial_stream,
    ));
    let conc_usize = usize::try_from(req.max_concurrency.max(1)).unwrap_or(4);
    let aimd = Arc::new(AimdController::new(conc_usize));
    let transferred_total = Arc::new(AtomicI64::new(already_downloaded));
    let progress_gate = Arc::new(Mutex::new((Instant::now(), already_downloaded)));

    let worker_ctx = ChunkWorkerContext {
        transfer: ctx.clone(),
        http: req.http,
        config: req.config,
        file: Arc::clone(&file),
        shared_stream,
        aimd,
        transferred_total: Arc::clone(&transferred_total),
        progress_gate,
        total_bytes,
    };

    let (abort_tx, _) = tokio::sync::watch::channel(false);
    let mut join_set = JoinSet::new();
    for chunk in chunks {
        if chunk.completed {
            continue;
        }
        let wctx = worker_ctx.clone();
        let abort_rx = abort_tx.subscribe();
        join_set.spawn(async move { download_single_chunk(&wctx, abort_rx, chunk).await });
    }

    let mut first_err: Option<CoreError> = None;
    while let Some(res) = join_set.join_next().await {
        match res {
            Ok(Ok(())) => {}
            Ok(Err(err)) => {
                if first_err.is_none() {
                    first_err = Some(err);
                }
                if !ctx.control.is_stopped() {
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

    drop(worker_ctx);
    if let Some(err) = first_err {
        drop(file);
        if ctx.control.is_cancelled() {
            let _ = tokio::fs::remove_file(&part_path).await;
            return Err(CoreError::Cancelled);
        }
        if ctx.control.is_paused() {
            let saved = transferred_total.load(Ordering::SeqCst);
            let tid_p = ctx.task_id.clone();
            let ts = now_ms();
            let _ = ctx
                .db
                .run_blocking(move |db| {
                    db.update_transfer_progress(
                        &tid_p,
                        &crate::db::repository::TransferProgressUpdate {
                            transferred_bytes: saved,
                            total_bytes,
                            status: TransferStatus::Paused,
                            error_code: None,
                            error_message: None,
                            updated_at: ts,
                        },
                    )
                })
                .await;
            return Err(CoreError::Cancelled);
        }
        return Err(err);
    }

    if ctx.control.is_cancelled() {
        drop(file);
        let _ = tokio::fs::remove_file(&part_path).await;
        return Err(CoreError::Cancelled);
    }
    if ctx.control.is_paused() {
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

    tokio::fs::rename(&part_path, &req.local_path)
        .await
        .map_err(|e| CoreError::Io(format!("failed to finalize {}: {e}", req.local_path)))?;

    let final_bytes = transferred_total.load(Ordering::SeqCst).max(total_bytes);
    Ok((final_bytes, total_bytes))
}

async fn persist_chunk_checkpoint(
    wctx: &ChunkWorkerContext,
    chunk_index: i32,
    downloaded: i64,
    completed: bool,
) -> CoreResult<()> {
    let tid = wctx.transfer.task_id.clone();
    wctx.transfer
        .db
        .run_blocking(move |db| {
            db.update_transfer_chunk_progress(&tid, chunk_index, downloaded, completed)
        })
        .await
}

async fn download_single_chunk(
    wctx: &ChunkWorkerContext,
    mut abort_rx: tokio::sync::watch::Receiver<bool>,
    chunk: TransferChunkRow,
) -> CoreResult<()> {
    let control = &wctx.transfer.control;
    let expected_len = chunk
        .end_byte
        .saturating_sub(chunk.start_byte)
        .saturating_add(1);
    let mut chunk_downloaded = chunk.downloaded_bytes.clamp(0, expected_len);
    let mut attempt = 0usize;

    while chunk_downloaded < expected_len {
        if control.is_stopped() || *abort_rx.borrow() {
            return Err(CoreError::Cancelled);
        }

        let _permit = tokio::select! {
            biased;
            () = wait_sibling_abort(&mut abort_rx) => return Err(CoreError::Cancelled),
            res = wctx.aimd.acquire(control) => res?,
        };
        let (resolved, epoch) = wctx.shared_stream.current().await;
        let range_start = chunk.start_byte.saturating_add(chunk_downloaded);
        let range_start_u64 = u64::try_from(range_start).unwrap_or(0);
        let range_end = chunk.end_byte;
        let range_hdr = format!("bytes={range_start}-{range_end}");

        let send_outcome = tokio::select! {
            biased;
            () = control.stopped() => return Err(CoreError::Cancelled),
            () = wait_sibling_abort(&mut abort_rx) => return Err(CoreError::Cancelled),
            res = tokio::time::timeout(
                wctx.config.stall_timeout,
                send_preserving_headers(
                    &wctx.http,
                    reqwest::Method::GET,
                    &resolved,
                    Some(&range_hdr),
                    MAX_REDIRECT_HOPS,
                ),
            ) => res,
        };
        let resp = match send_outcome {
            Ok(Ok(r)) => r,
            Ok(Err(err)) => {
                attempt += 1;
                if attempt > wctx.config.max_chunk_retries {
                    return Err(err);
                }
                if sleep_or_interrupt(
                    backoff_delay(wctx.config.base_backoff, attempt),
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
                if attempt > wctx.config.max_chunk_retries {
                    return Err(CoreError::Network(format!(
                        "chunk {} stalled connecting",
                        chunk.chunk_index
                    )));
                }
                if sleep_or_interrupt(
                    backoff_delay(wctx.config.base_backoff, attempt),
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
            wctx.aimd.on_rate_limited();
            let retry_after = parse_retry_after(&resp);
            attempt += 1;
            if attempt > wctx.config.max_chunk_retries {
                return Err(CoreError::RateLimited {
                    retry_after_secs: retry_after,
                });
            }
            let wait = retry_after.and_then(|s| u64::try_from(s).ok()).map_or_else(
                || backoff_delay(wctx.config.base_backoff, attempt),
                |s| Duration::from_secs(s).min(Duration::from_secs(30)),
            );
            drop(_permit);
            if sleep_or_interrupt(wait, control, &mut abort_rx).await {
                return Err(CoreError::Cancelled);
            }
            continue;
        }

        if matches!(status, 401 | 403 | 410) {
            attempt += 1;
            if attempt > wctx.config.max_chunk_retries {
                return Err(CoreError::Auth(format!(
                    "stream link expired ({status}) on chunk {}",
                    chunk.chunk_index
                )));
            }
            let _ = wctx.shared_stream.refresh_if_stale(epoch).await?;
            continue;
        }

        if status == 206 {
            if let Err(msg) = validate_content_range_start(resp.headers(), range_start_u64) {
                return Err(CoreError::Upstream {
                    status: 206,
                    message: msg,
                });
            }
        } else if !(status == 200 && range_start == 0) {
            attempt += 1;
            if attempt > wctx.config.max_chunk_retries {
                return Err(CoreError::Upstream {
                    status,
                    message: format!("unexpected status {status} for chunk {}", chunk.chunk_index),
                });
            }
            if sleep_or_interrupt(
                backoff_delay(wctx.config.base_backoff, attempt),
                control,
                &mut abort_rx,
            )
            .await
            {
                return Err(CoreError::Cancelled);
            }
            continue;
        }

        let progress_before = chunk_downloaded;
        let mut body_stream = resp.bytes_stream();
        let mut stalled = false;
        let mut write_buf = BytesMut::with_capacity(CHUNK_WRITE_BUFFER_BYTES);
        let mut last_buf_flush = Instant::now();

        loop {
            let buffered_i64 = i64::try_from(write_buf.len()).unwrap_or(i64::MAX);
            if chunk_downloaded.saturating_add(buffered_i64) >= expected_len {
                break;
            }
            if control.is_stopped() || *abort_rx.borrow() {
                if !control.is_cancelled() && !*abort_rx.borrow() {
                    let _ = flush_chunk_buffer(
                        &mut write_buf,
                        chunk.start_byte,
                        &mut chunk_downloaded,
                        &wctx.file,
                    )
                    .await;
                    let _ =
                        persist_chunk_checkpoint(wctx, chunk.chunk_index, chunk_downloaded, false)
                            .await;
                }
                return Err(CoreError::Cancelled);
            }
            let next_item = tokio::select! {
                biased;
                () = control.stopped() => {
                    if !control.is_cancelled() {
                        let _ = flush_chunk_buffer(
                            &mut write_buf,
                            chunk.start_byte,
                            &mut chunk_downloaded,
                            &wctx.file,
                        )
                        .await;
                        let _ = persist_chunk_checkpoint(
                            wctx,
                            chunk.chunk_index,
                            chunk_downloaded,
                            false,
                        )
                        .await;
                    }
                    return Err(CoreError::Cancelled);
                }
                () = wait_sibling_abort(&mut abort_rx) => {
                    let _ = flush_chunk_buffer(
                        &mut write_buf,
                        chunk.start_byte,
                        &mut chunk_downloaded,
                        &wctx.file,
                    )
                    .await;
                    let _ = persist_chunk_checkpoint(
                        wctx,
                        chunk.chunk_index,
                        chunk_downloaded,
                        false,
                    )
                    .await;
                    return Err(CoreError::Cancelled);
                }
                res = tokio::time::timeout(wctx.config.stall_timeout, body_stream.next()) => res,
            };
            let bytes = match next_item {
                Ok(Some(Ok(b))) => b,
                Ok(Some(Err(_))) | Err(_) => {
                    stalled = true;
                    break;
                }
                Ok(None) => break,
            };
            let to_write = compute_chunk_remaining(
                expected_len,
                chunk_downloaded,
                write_buf.len(),
                bytes.len(),
            );
            if to_write == 0 {
                break;
            }
            if let Some(slice) = bytes.get(..to_write) {
                write_buf.extend_from_slice(slice);
            }
            wctx.transfer.rate_limiter.acquire(to_write, control).await;
            let to_write_i64 = i64::try_from(to_write).unwrap_or(i64::MAX);
            let current_total = wctx
                .transferred_total
                .fetch_add(to_write_i64, Ordering::SeqCst)
                .saturating_add(to_write_i64);

            let new_buffered = i64::try_from(write_buf.len()).unwrap_or(i64::MAX);
            let ready_to_flush = write_buf.len() >= CHUNK_WRITE_BUFFER_BYTES
                || chunk_downloaded.saturating_add(new_buffered) >= expected_len
                || last_buf_flush.elapsed().as_millis() >= PROGRESS_INTERVAL_MS;
            if ready_to_flush {
                flush_chunk_buffer(
                    &mut write_buf,
                    chunk.start_byte,
                    &mut chunk_downloaded,
                    &wctx.file,
                )
                .await?;
                last_buf_flush = Instant::now();
                maybe_emit_progress(
                    &wctx.transfer,
                    &wctx.progress_gate,
                    current_total,
                    wctx.total_bytes,
                    chunk.chunk_index,
                    chunk_downloaded,
                )
                .await;
            }
        }

        if !write_buf.is_empty() && !control.is_cancelled() {
            flush_chunk_buffer(
                &mut write_buf,
                chunk.start_byte,
                &mut chunk_downloaded,
                &wctx.file,
            )
            .await?;
        }

        if control.is_stopped() || *abort_rx.borrow() {
            if !control.is_cancelled() {
                let _ = persist_chunk_checkpoint(
                    wctx,
                    chunk.chunk_index,
                    chunk_downloaded,
                    chunk_downloaded >= expected_len,
                )
                .await;
            }
            return Err(CoreError::Cancelled);
        }

        if chunk_downloaded >= expected_len {
            persist_chunk_checkpoint(wctx, chunk.chunk_index, expected_len, true).await?;
            wctx.aimd.on_success();
            return Ok(());
        }

        let _ = persist_chunk_checkpoint(wctx, chunk.chunk_index, chunk_downloaded, false).await;
        // Reset consecutive retry counter whenever we made forward byte progress.
        if chunk_downloaded > progress_before {
            attempt = 0;
        } else {
            attempt += 1;
            if attempt > wctx.config.max_chunk_retries {
                return Err(CoreError::Network(format!(
                    "chunk {} incomplete ({chunk_downloaded}/{expected_len}, stalled={stalled})",
                    chunk.chunk_index
                )));
            }
            if sleep_or_interrupt(
                backoff_delay(wctx.config.base_backoff, attempt),
                control,
                &mut abort_rx,
            )
            .await
            {
                return Err(CoreError::Cancelled);
            }
        }
    }

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn compute_chunk_remaining_avoids_32bit_truncation_above_4gib() {
        // Exact 4 GiB + 1 byte chunk: `rem_i64` exceeds u32::MAX, incoming is 64 KiB.
        let five_gib: i64 = 5 * (1i64 << 30);
        let incoming = 64 * 1024;
        assert_eq!(compute_chunk_remaining(five_gib, 0, 0, incoming), incoming);

        // Near tail of 5 GiB chunk: only 123 bytes left.
        assert_eq!(
            compute_chunk_remaining(five_gib, five_gib - 123, 0, incoming),
            123
        );
    }
}
