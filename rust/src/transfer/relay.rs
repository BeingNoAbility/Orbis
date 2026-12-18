//! Zero-disk streaming cross-site relay (Remote A -> Remote B).
//!
//! Pulls bytes from the source provider stream and pipes them directly through
//! `SharedRateLimiter` into `dst_provider.upload_stream(...)` without staging
//! the whole file on local disk. Falls back to an auto-cleaned temporary file
//! ONLY when the source stream omits `Content-Length`.

use std::sync::Arc;
use std::time::Instant;

use futures_util::StreamExt;
use tokio::io::AsyncWriteExt;
use tokio::sync::broadcast;

use crate::db::Database;
use crate::error::{CoreError, CoreResult};
use crate::models::{file_name_of, parent_virtual_path, TransferProgressEvent, TransferStatus};
use crate::proxy::send_preserving_headers;
use crate::storage::provider::StorageProvider;
use crate::transfer::aimd::TaskControl;
use crate::transfer::limiter::SharedRateLimiter;
use crate::transfer::manager::{now_ms, PROGRESS_INTERVAL_MS};
use crate::transfer::uploader::run_streaming_upload;

/// Executes a streaming cross-site relay from `src_provider:src_path` into
/// `dst_provider:dst_path`. When `move_source` is `true`, deletes the source
/// file ONLY after destination upload succeeds 100%.
#[allow(clippy::too_many_arguments)]
pub(crate) async fn run_streaming_relay(
    db: &Arc<Database>,
    http: &reqwest::Client,
    src_server_id: &str,
    src_provider: Arc<dyn StorageProvider>,
    dst_provider: Arc<dyn StorageProvider>,
    task_id: &str,
    src_path: &str,
    dst_path: &str,
    move_source: bool,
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
        .get_folder_password_for_path(src_server_id, src_path)
        .ok()
        .flatten();
    let resolved = src_provider
        .resolve_stream(src_path, folder_password.as_deref())
        .await?;
    let resp = tokio::select! {
        biased;
        _ = control.stopped() => return Err(CoreError::Cancelled),
        res = send_preserving_headers(http, reqwest::Method::GET, &resolved, None, 5) => {
            res.map_err(|e| CoreError::Network(format!("relay source GET failed: {}", e.without_url())))?
        }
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
        .filter(|&n| n >= 0)
        .map(|n| n as u64)
        .or_else(|| resp.content_length());

    if let Some(total_u64) = known_len {
        let total_i64 = total_u64 as i64;
        let _ = db.update_transfer_progress(
            task_id,
            0,
            total_i64,
            TransferStatus::Running,
            None,
            now_ms(),
        );
        let db_s = Arc::clone(db);
        let ctrl_s = Arc::clone(control);
        let lim_s = Arc::clone(rate_limiter);
        let tx_s = tx.clone();
        let tid = task_id.to_string();

        let body_stream = futures_util::stream::try_unfold(
            (resp.bytes_stream(), 0i64, Instant::now(), 0i64),
            move |(mut src_stream, mut sent, mut last_flush, mut last_bytes)| {
                let db_c = Arc::clone(&db_s);
                let ctrl_c = Arc::clone(&ctrl_s);
                let lim_c = Arc::clone(&lim_s);
                let tx_c = tx_s.clone();
                let tid_c = tid.clone();
                async move {
                    if ctrl_c.is_stopped() {
                        return Err(std::io::Error::new(
                            std::io::ErrorKind::Interrupted,
                            "relay stopped",
                        ));
                    }
                    let next_chunk = tokio::select! {
                        biased;
                        _ = ctrl_c.stopped() => {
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
                            lim_c.acquire(n, &ctrl_c).await;
                            sent += n as i64;
                            if last_flush.elapsed().as_millis() >= PROGRESS_INTERVAL_MS {
                                let secs = last_flush.elapsed().as_secs_f64().max(0.001);
                                let speed = ((sent - last_bytes) as f64 / secs) as i64;
                                last_flush = Instant::now();
                                last_bytes = sent;
                                let _ = db_c.update_transfer_progress(
                                    &tid_c,
                                    sent,
                                    total_i64,
                                    TransferStatus::Running,
                                    None,
                                    now_ms(),
                                );
                                let _ = tx_c.send(TransferProgressEvent {
                                    task_id: tid_c,
                                    transferred_bytes: sent,
                                    total_bytes: total_i64,
                                    speed_bytes_per_sec: speed,
                                    status: TransferStatus::Running,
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
        match dst_provider.upload_stream(dst_path, body, total_u64).await {
            Ok(()) => {
                if move_source {
                    let src_parent = parent_virtual_path(src_path);
                    let src_name = file_name_of(src_path);
                    let _ = src_provider.delete(&src_parent, &[src_name]).await;
                }
                Ok((total_i64, total_i64))
            }
            Err(_) if control.is_stopped() => Err(CoreError::Cancelled),
            Err(err) => Err(err),
        }
    } else {
        // Fallback for chunked sources without Content-Length: stage to temp file, upload, clean up.
        // Drop the file handle BEFORE removing the temp file on every exit path (Windows sharing safety).
        let tmp_path = std::env::temp_dir().join(format!("orbis_relay_{task_id}.tmp"));
        let staged_len: CoreResult<i64> = async {
            let mut out = tokio::fs::File::create(&tmp_path).await?;
            let mut src_stream = resp.bytes_stream();
            let mut written: i64 = 0;
            loop {
                if control.is_stopped() {
                    return Err(CoreError::Cancelled);
                }
                let next_chunk = tokio::select! {
                    biased;
                    _ = control.stopped() => return Err(CoreError::Cancelled),
                    item = src_stream.next() => item,
                };
                let Some(chunk) = next_chunk else {
                    break;
                };
                let bytes = chunk.map_err(|e| CoreError::Network(e.without_url().to_string()))?;
                rate_limiter.acquire(bytes.len(), control).await;
                out.write_all(&bytes).await?;
                written += bytes.len() as i64;
            }
            out.flush().await?;
            Ok(written)
        }
        .await;

        let written = match staged_len {
            Ok(n) => n,
            Err(err) => {
                // `out` has already been dropped when leaving the async block above.
                let _ = tokio::fs::remove_file(&tmp_path).await;
                return Err(err);
            }
        };

        let tmp_str = tmp_path.to_string_lossy().to_string();
        let res = run_streaming_upload(
            db,
            dst_provider,
            task_id,
            &tmp_str,
            dst_path,
            written,
            control,
            rate_limiter,
            tx,
        )
        .await;
        let _ = tokio::fs::remove_file(&tmp_path).await;
        if res.is_ok() && move_source {
            let src_parent = parent_virtual_path(src_path);
            let src_name = file_name_of(src_path);
            let _ = src_provider.delete(&src_parent, &[src_name]).await;
        }
        res
    }
}
