//! Zero-copy streaming uploader backed by the shared rate limiter.

use std::sync::Arc;
use std::time::Instant;

use bytes::BytesMut;
use tokio::io::AsyncReadExt;

use crate::error::{CoreError, CoreResult};
use crate::models::{TransferProgressEvent, TransferStatus};
use crate::storage::local::map_local_io_error;
use crate::storage::provider::StorageProvider;
use crate::transfer::context::{compute_speed_bps, TransferContext};
use crate::transfer::manager::{now_ms, PROGRESS_INTERVAL_MS};

/// Streaming upload read buffer size (64 KiB — keeps RAM flat even for 50 GiB uploads).
const UPLOAD_CHUNK_BYTES: usize = 64 * 1024;

/// Zero-copy streaming upload: reads 64 KiB chunks from disk directly into the HTTP request body.
pub(crate) async fn run_streaming_upload(
    ctx: &TransferContext,
    provider: Arc<dyn StorageProvider>,
    local_path: &str,
    remote_path: &str,
    total_bytes: i64,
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
        total_bytes,
        speed_bytes_per_sec: 0,
        status: TransferStatus::Running,
        error_code: None,
        error_message: None,
    });

    let file = tokio::fs::File::open(local_path)
        .await
        .map_err(|e| map_local_io_error(&e, format!("failed to open {local_path}")))?;
    if file.metadata().await.is_ok_and(|m| m.is_dir()) {
        return Err(CoreError::InvalidArgument(format!(
            "failed to open {local_path}: path is a directory"
        )));
    }

    let ctx_stream = ctx.clone();

    let stream = futures_util::stream::try_unfold(
        (
            file,
            BytesMut::with_capacity(UPLOAD_CHUNK_BYTES * 2),
            0i64,
            Instant::now(),
            0i64,
        ),
        move |(mut f, mut buf, mut sent, mut last_flush, mut last_bytes)| {
            let ctx_c = ctx_stream.clone();
            async move {
                if ctx_c.control.is_stopped() {
                    return Err(std::io::Error::new(
                        std::io::ErrorKind::Interrupted,
                        "upload stopped",
                    ));
                }
                if buf.capacity() < UPLOAD_CHUNK_BYTES {
                    buf.reserve(UPLOAD_CHUNK_BYTES);
                }
                let n = f.read_buf(&mut buf).await?;
                if n == 0 {
                    return Ok(None);
                }
                let chunk = buf.split().freeze();
                ctx_c.rate_limiter.acquire(n, &ctx_c.control).await;
                let n_i64 = i64::try_from(n).unwrap_or(i64::MAX);
                sent = sent.saturating_add(n_i64);
                let elapsed = last_flush.elapsed();
                if elapsed.as_millis() >= PROGRESS_INTERVAL_MS {
                    let speed = compute_speed_bps(sent.saturating_sub(last_bytes), elapsed);
                    last_flush = Instant::now();
                    last_bytes = sent;
                    let tid_db = ctx_c.task_id.clone();
                    let ts = now_ms();
                    let _ = ctx_c
                        .db
                        .run_blocking(move |db| {
                            db.update_transfer_progress(
                                &tid_db,
                                &crate::db::repository::TransferProgressUpdate {
                                    transferred_bytes: sent,
                                    total_bytes,
                                    status: TransferStatus::Running,
                                    error_code: None,
                                    error_message: None,
                                    updated_at: ts,
                                },
                            )
                        })
                        .await;
                    let _ = ctx_c.tx.send(TransferProgressEvent {
                        task_id: ctx_c.task_id,
                        transferred_bytes: sent,
                        total_bytes,
                        speed_bytes_per_sec: speed,
                        status: TransferStatus::Running,
                        error_code: None,
                        error_message: None,
                    });
                }
                Ok(Some((chunk, (f, buf, sent, last_flush, last_bytes))))
            }
        },
    );

    let body = reqwest::Body::wrap_stream(stream);
    let content_len = u64::try_from(total_bytes).unwrap_or(0);
    match provider.upload_stream(remote_path, body, content_len).await {
        Ok(()) => Ok((total_bytes, total_bytes)),
        Err(_) if ctx.control.is_stopped() => Err(CoreError::Cancelled),
        Err(err) => Err(err),
    }
}
