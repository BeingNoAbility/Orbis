//! Resumable single-stream HTTP downloader with premature-EOF truncation guard,
//! symmetric ETag validation, and `206 Content-Range` verification.

use std::time::Instant;

use futures_util::StreamExt;
use tokio::io::{AsyncWriteExt, BufWriter};

use super::{UpstreamProbe, CHUNK_WRITE_BUFFER_BYTES, MAX_REDIRECT_HOPS};
use crate::error::{CoreError, CoreResult};
use crate::models::{ResolvedStream, TransferProgressEvent, TransferStatus};
use crate::proxy::http_client::validate_content_range_start;
use crate::proxy::send_preserving_headers;
use crate::storage::parse_retry_after;
use crate::transfer::context::{compute_speed_bps, DownloadRequest, TransferContext};
use crate::transfer::manager::{now_ms, part_path_for, PROGRESS_INTERVAL_MS};

pub(super) async fn download_single_stream(
    ctx: &TransferContext,
    req: DownloadRequest,
    resolved: ResolvedStream,
    probe: UpstreamProbe,
) -> CoreResult<(i64, i64)> {
    let part_path = part_path_for(&req.local_path);
    let tid = ctx.task_id.clone();
    let (existing_task, had_chunked_rows) = ctx
        .db
        .run_blocking(move |db| {
            let task = db.get_transfer_task(&tid)?;
            let chunks = db.list_transfer_chunks(&tid)?;
            Ok((task, !chunks.is_empty()))
        })
        .await?;

    if had_chunked_rows {
        let tid_clear = ctx.task_id.clone();
        let _ = ctx
            .db
            .run_blocking(move |db| db.save_transfer_chunks(&tid_clear, &[]))
            .await;
        let _ = tokio::fs::remove_file(&part_path).await;
    }

    let existing_part_len = if had_chunked_rows {
        0
    } else {
        tokio::fs::metadata(&part_path)
            .await
            .ok()
            .and_then(|m| i64::try_from(m.len()).ok())
            .unwrap_or(0)
    };

    let stored_etag = existing_task.as_ref().and_then(|t| t.etag.clone());
    // Symmetric ETag check: only resume when both sides match or both omit ETag.
    let etag_ok = match (&stored_etag, &probe.etag) {
        (Some(old), Some(cur)) => old == cur,
        (None, None) => true,
        (Some(_), None) | (None, Some(_)) => false,
    };

    let expected_total = probe
        .content_length
        .filter(|&n| n > 0)
        .or_else(|| resolved.content_length.filter(|&n| n > 0))
        .or_else(|| {
            existing_task
                .as_ref()
                .map(|t| t.total_bytes)
                .filter(|&n| n > 0)
        });
    let effective_accept_ranges = probe.accept_ranges && resolved.accept_ranges;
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
            () = ctx.control.stopped() => return Err(CoreError::Cancelled),
            res = tokio::time::timeout(
                req.config.stall_timeout,
                send_preserving_headers(
                    &req.http,
                    reqwest::Method::GET,
                    &resolved,
                    range_hdr.as_deref(),
                    MAX_REDIRECT_HOPS,
                ),
            ) => res.map_err(|_| CoreError::Network(format!("connect/response stalled for {}", req.remote_path)))??,
        };
        let code = resp.status().as_u16();
        if code == 416 && resume_offset > 0 {
            resume_offset = 0;
            let _ = tokio::fs::remove_file(&part_path).await;
            continue;
        }
        if code == 206 && resume_offset > 0 {
            let expected_u64 = u64::try_from(resume_offset).unwrap_or(0);
            if validate_content_range_start(resp.headers(), expected_u64).is_err() {
                // Server returned a mismatched 206 Content-Range offset; restart cleanly from 0.
                resume_offset = 0;
                let _ = tokio::fs::remove_file(&part_path).await;
                continue;
            }
        }
        break resp;
    };

    let status = response.status();
    if status.as_u16() == 429 {
        return Err(CoreError::RateLimited {
            retry_after_secs: parse_retry_after(&response),
        });
    }
    if !status.is_success() {
        return Err(CoreError::Upstream {
            status: status.as_u16(),
            message: format!("download failed for {}", req.remote_path),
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
            .map(|rem| rem.saturating_add(resume_offset))
            .or(resolved.content_length)
            .unwrap_or(0)
    } else {
        body_len.or(resolved.content_length).unwrap_or(0)
    };

    let etag = response
        .headers()
        .get(reqwest::header::ETAG)
        .and_then(|v| v.to_str().ok())
        .map(ToOwned::to_owned)
        .or(probe.etag);

    let mut transferred: i64 = if resumed { resume_offset } else { 0 };
    if let Some(mut updated) = existing_task {
        updated.total_bytes = total;
        updated.transferred_bytes = transferred;
        updated.status = TransferStatus::Running;
        updated.etag = etag;
        updated.updated_at = now_ms();
        let _ = ctx
            .db
            .run_blocking(move |db| db.update_transfer_task_if_exists(&updated))
            .await?;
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
        if ctx.control.is_cancelled() {
            drop(file);
            let _ = tokio::fs::remove_file(&part_path).await;
            return Err(CoreError::Cancelled);
        }
        if ctx.control.is_paused() {
            let _ = file.flush().await;
            drop(file);
            let tid_p = ctx.task_id.clone();
            let ts = now_ms();
            let _ = ctx
                .db
                .run_blocking(move |db| {
                    db.update_transfer_progress(
                        &tid_p,
                        &crate::db::repository::TransferProgressUpdate {
                            transferred_bytes: transferred,
                            total_bytes: total,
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
        let next = tokio::select! {
            biased;
            () = ctx.control.stopped() => {
                if ctx.control.is_cancelled() {
                    drop(file);
                    let _ = tokio::fs::remove_file(&part_path).await;
                } else {
                    let _ = file.flush().await;
                    drop(file);
                    let tid_p = ctx.task_id.clone();
                    let ts = now_ms();
                    let _ = ctx
                        .db
                        .run_blocking(move |db| {
                            db.update_transfer_progress(
                                &tid_p,
                                &crate::db::repository::TransferProgressUpdate {
                                    transferred_bytes: transferred,
                                    total_bytes: total,
                                    status: TransferStatus::Paused,
                                    error_code: None,
                                    error_message: None,
                                    updated_at: ts,
                                },
                            )
                        })
                        .await;
                }
                return Err(CoreError::Cancelled);
            }
            res = tokio::time::timeout(req.config.stall_timeout, stream.next()) => {
                res.map_err(|_| CoreError::Network(format!("stream stalled for {}", req.remote_path)))?
            }
        };
        let Some(chunk) = next else {
            break;
        };
        let bytes = chunk?;
        file.write_all(&bytes)
            .await
            .map_err(|e| CoreError::Io(format!("failed to write {part_path:?}: {e}")))?;
        ctx.rate_limiter.acquire(bytes.len(), &ctx.control).await;
        let len_i64 = i64::try_from(bytes.len()).unwrap_or(i64::MAX);
        transferred = transferred.saturating_add(len_i64);

        let elapsed = last_flush.elapsed();
        if elapsed.as_millis() >= PROGRESS_INTERVAL_MS {
            let speed = compute_speed_bps(transferred.saturating_sub(last_bytes), elapsed);
            last_flush = Instant::now();
            last_bytes = transferred;
            let tid_u = ctx.task_id.clone();
            let ts = now_ms();
            ctx.db
                .run_blocking(move |db| {
                    db.update_transfer_progress(
                        &tid_u,
                        &crate::db::repository::TransferProgressUpdate {
                            transferred_bytes: transferred,
                            total_bytes: total,
                            status: TransferStatus::Running,
                            error_code: None,
                            error_message: None,
                            updated_at: ts,
                        },
                    )
                })
                .await?;
            let _ = ctx.tx.send(TransferProgressEvent {
                task_id: ctx.task_id.clone(),
                transferred_bytes: transferred,
                total_bytes: total,
                speed_bytes_per_sec: speed,
                status: TransferStatus::Running,
                error_code: None,
                error_message: None,
            });
        }
    }

    file.flush()
        .await
        .map_err(|e| CoreError::Io(format!("failed to flush {part_path:?}: {e}")))?;
    drop(file);

    if ctx.control.is_cancelled() {
        let _ = tokio::fs::remove_file(&part_path).await;
        return Err(CoreError::Cancelled);
    }
    if ctx.control.is_paused() {
        return Err(CoreError::Cancelled);
    }

    // Never finalize a truncated file on premature upstream EOF (especially critical
    // when Cut+Paste would subsequently delete the remote source file).
    if total > 0 && transferred < total {
        return Err(CoreError::Io(format!(
            "premature EOF downloading {}: received {transferred} of {total} bytes",
            req.remote_path
        )));
    }

    tokio::fs::rename(&part_path, &req.local_path)
        .await
        .map_err(|e| CoreError::Io(format!("failed to finalize {}: {e}", req.local_path)))?;

    let final_total = if total > 0 { total } else { transferred };
    Ok((transferred, final_total))
}
