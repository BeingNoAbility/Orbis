//! Zero-disk streaming cross-site relay (Remote A -> Remote B).
//!
//! Pulls bytes from the source provider stream and pipes them directly through
//! `SharedRateLimiter` into `dst_provider.upload_stream(...)` without staging
//! the whole file on local disk. Falls back to an exclusively-created temporary
//! file inside `app_data/tmp` ONLY when the source stream omits `Content-Length`.

use std::time::Instant;

use futures_util::StreamExt;
use tokio::io::AsyncWriteExt;

use crate::error::{CoreError, CoreResult};
use crate::models::{file_name_of, parent_virtual_path, TransferProgressEvent, TransferStatus};
use crate::proxy::send_preserving_headers;
use crate::transfer::context::{compute_speed_bps, RelayRequest, TransferContext};
use crate::transfer::manager::{now_ms, PROGRESS_INTERVAL_MS};
use crate::transfer::uploader::run_streaming_upload;

/// Executes a streaming cross-site relay from `src_provider:src_path` into
/// `dst_provider:dst_path`. When `move_source` is `true`, deletes the source
/// file ONLY after destination upload succeeds 100%.
pub(crate) async fn run_streaming_relay(
    ctx: &TransferContext,
    req: RelayRequest,
) -> CoreResult<(i64, i64)> {
    let tid_init = ctx.task_id.clone();
    let ts_init = now_ms();
    ctx.db
        .run_blocking(move |db| {
            db.update_transfer_status(&tid_init, TransferStatus::Running, None, None, ts_init)
        })
        .await?;
    let _ = ctx.tx.send(TransferProgressEvent {
        task_id: ctx.task_id.clone(),
        transferred_bytes: 0,
        total_bytes: 0,
        speed_bytes_per_sec: 0,
        status: TransferStatus::Running,
        error_code: None,
        error_message: None,
    });

    let sid = req.src_server_id.clone();
    let spath = req.src_path.clone();
    let folder_password = ctx
        .db
        .run_blocking(move |db| db.get_folder_password_for_path(&sid, &spath))
        .await
        .ok()
        .flatten();
    let resolved = req
        .src_provider
        .resolve_stream(&req.src_path, folder_password.as_deref())
        .await?;
    let resp = tokio::select! {
        biased;
        () = ctx.control.stopped() => return Err(CoreError::Cancelled),
        res = send_preserving_headers(&req.http, reqwest::Method::GET, &resolved, None, 5) => res?,
    };

    let status = resp.status().as_u16();
    if !(200..300).contains(&status) {
        return Err(CoreError::Upstream {
            status,
            message: format!("relay source returned HTTP {status}"),
        });
    }

    let known_len = resolved
        .content_length
        .and_then(|n| u64::try_from(n).ok())
        .or_else(|| resp.content_length());

    if let Some(total_u64) = known_len {
        let total_i64 = i64::try_from(total_u64).unwrap_or(i64::MAX);
        let tid_db = ctx.task_id.clone();
        let ts = now_ms();
        let _ = ctx
            .db
            .run_blocking(move |db| {
                db.update_transfer_progress(
                    &tid_db,
                    &crate::db::repository::TransferProgressUpdate {
                        transferred_bytes: 0,
                        total_bytes: total_i64,
                        status: TransferStatus::Running,
                        error_code: None,
                        error_message: None,
                        updated_at: ts,
                    },
                )
            })
            .await;

        let ctx_s = ctx.clone();
        let body_stream = futures_util::stream::try_unfold(
            (resp.bytes_stream(), 0i64, Instant::now(), 0i64),
            move |(mut src_stream, mut sent, mut last_flush, mut last_bytes)| {
                let ctx_c = ctx_s.clone();
                async move {
                    if ctx_c.control.is_stopped() {
                        return Err(std::io::Error::new(
                            std::io::ErrorKind::Interrupted,
                            "relay stopped",
                        ));
                    }
                    let next_chunk = tokio::select! {
                        biased;
                        () = ctx_c.control.stopped() => {
                            return Err(std::io::Error::new(
                                std::io::ErrorKind::Interrupted,
                                "relay stopped",
                            ));
                        }
                        item = src_stream.next() => item,
                    };
                    match next_chunk {
                        None => Ok(None),
                        Some(Err(err)) => Err(std::io::Error::other(err.without_url().to_string())),
                        Some(Ok(chunk)) => {
                            let n = chunk.len();
                            ctx_c.rate_limiter.acquire(n, &ctx_c.control).await;
                            let n_i64 = i64::try_from(n).unwrap_or(i64::MAX);
                            sent = sent.saturating_add(n_i64);
                            let elapsed = last_flush.elapsed();
                            if elapsed.as_millis() >= PROGRESS_INTERVAL_MS {
                                let speed =
                                    compute_speed_bps(sent.saturating_sub(last_bytes), elapsed);
                                last_flush = Instant::now();
                                last_bytes = sent;
                                let tid_u = ctx_c.task_id.clone();
                                let ts_u = now_ms();
                                let _ = ctx_c
                                    .db
                                    .run_blocking(move |db| {
                                        db.update_transfer_progress(
                                            &tid_u,
                                            &crate::db::repository::TransferProgressUpdate {
                                                transferred_bytes: sent,
                                                total_bytes: total_i64,
                                                status: TransferStatus::Running,
                                                error_code: None,
                                                error_message: None,
                                                updated_at: ts_u,
                                            },
                                        )
                                    })
                                    .await;
                                let _ = ctx_c.tx.send(TransferProgressEvent {
                                    task_id: ctx_c.task_id,
                                    transferred_bytes: sent,
                                    total_bytes: total_i64,
                                    speed_bytes_per_sec: speed,
                                    status: TransferStatus::Running,
                                    error_code: None,
                                    error_message: None,
                                });
                            }
                            Ok(Some((chunk, (src_stream, sent, last_flush, last_bytes))))
                        }
                    }
                }
            },
        );

        let body = reqwest::Body::wrap_stream(body_stream);
        match req
            .dst_provider
            .upload_stream(&req.dst_path, body, total_u64)
            .await
        {
            Ok(()) => {
                if req.move_source {
                    let src_parent = parent_virtual_path(&req.src_path);
                    let src_name = file_name_of(&req.src_path);
                    let _ = req.src_provider.delete(&src_parent, &[src_name]).await;
                }
                Ok((total_i64, total_i64))
            }
            Err(_) if ctx.control.is_stopped() => Err(CoreError::Cancelled),
            Err(err) => Err(err),
        }
    } else {
        // Fallback for chunked sources without Content-Length: stage exclusively in
        // app-private staging_dir (`create_new(true)` prevents symlink/predictable-path attacks).
        tokio::fs::create_dir_all(&req.staging_dir)
            .await
            .map_err(|e| {
                CoreError::Io(format!(
                    "failed creating relay staging dir {}: {e}",
                    req.staging_dir.display()
                ))
            })?;
        let nonce = uuid::Uuid::new_v4().simple().to_string();
        let tmp_path = req
            .staging_dir
            .join(format!("orbis_relay_{}_{nonce}.tmp", ctx.task_id));

        let staged_len: CoreResult<i64> = async {
            let mut out = tokio::fs::OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(&tmp_path)
                .await?;
            let mut src_stream = resp.bytes_stream();
            let mut written: i64 = 0;
            loop {
                if ctx.control.is_stopped() {
                    return Err(CoreError::Cancelled);
                }
                let next_chunk = tokio::select! {
                    biased;
                    () = ctx.control.stopped() => return Err(CoreError::Cancelled),
                    item = src_stream.next() => item,
                };
                let Some(chunk) = next_chunk else {
                    break;
                };
                let bytes = chunk.map_err(|e| CoreError::Network(e.without_url().to_string()))?;
                ctx.rate_limiter.acquire(bytes.len(), &ctx.control).await;
                out.write_all(&bytes).await?;
                let len_i64 = i64::try_from(bytes.len()).unwrap_or(i64::MAX);
                written = written.saturating_add(len_i64);
            }
            out.flush().await?;
            Ok(written)
        }
        .await;

        let written = match staged_len {
            Ok(n) => n,
            Err(err) => {
                let _ = tokio::fs::remove_file(&tmp_path).await;
                return Err(err);
            }
        };

        let tmp_str = tmp_path.to_string_lossy().to_string();
        let res =
            run_streaming_upload(ctx, req.dst_provider, &tmp_str, &req.dst_path, written).await;
        let _ = tokio::fs::remove_file(&tmp_path).await;
        if res.is_ok() && req.move_source {
            let src_parent = parent_virtual_path(&req.src_path);
            let src_name = file_name_of(&req.src_path);
            let _ = req.src_provider.delete(&src_parent, &[src_name]).await;
        }
        res
    }
}
