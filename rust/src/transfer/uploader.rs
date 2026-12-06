//! Zero-copy streaming uploader backed by the shared rate limiter.

use std::sync::Arc;
use std::time::Instant;

use bytes::Bytes;
use tokio::io::AsyncReadExt;
use tokio::sync::broadcast;

use crate::db::Database;
use crate::error::{CoreError, CoreResult};
use crate::models::{TransferProgressEvent, TransferStatus};
use crate::storage::provider::StorageProvider;
use crate::transfer::aimd::TaskControl;
use crate::transfer::limiter::SharedRateLimiter;
use crate::transfer::manager::{now_ms, PROGRESS_INTERVAL_MS};

/// Streaming upload read buffer size (64 KiB — keeps RAM flat even for 50 GiB uploads).
const UPLOAD_CHUNK_BYTES: usize = 64 * 1024;

/// Zero-copy streaming upload: reads 64 KiB chunks from disk directly into the HTTP request body.
#[allow(clippy::too_many_arguments)]
pub(crate) async fn run_streaming_upload(
    db: &Arc<Database>,
    provider: Arc<dyn StorageProvider>,
    task_id: &str,
    local_path: &str,
    remote_path: &str,
    total_bytes: i64,
    control: &Arc<TaskControl>,
    rate_limiter: &Arc<SharedRateLimiter>,
    tx: &broadcast::Sender<TransferProgressEvent>,
) -> CoreResult<()> {
    db.update_transfer_status(task_id, TransferStatus::Running, None, now_ms())?;
    let _ = tx.send(TransferProgressEvent {
        task_id: task_id.to_string(),
        transferred_bytes: 0,
        total_bytes,
        speed_bytes_per_sec: 0,
        status: TransferStatus::Running,
        error_message: None,
    });

    let file = tokio::fs::File::open(local_path)
        .await
        .map_err(|e| CoreError::Io(format!("failed to open {local_path}: {e}")))?;

    let db_stream = Arc::clone(db);
    let control_stream = Arc::clone(control);
    let limiter_stream = Arc::clone(rate_limiter);
    let tx_stream = tx.clone();
    let tid = task_id.to_string();

    let stream = futures_util::stream::try_unfold(
        (file, 0i64, Instant::now(), 0i64),
        move |(mut f, mut sent, mut last_flush, mut last_bytes)| {
            let db_c = Arc::clone(&db_stream);
            let ctrl_c = Arc::clone(&control_stream);
            let lim_c = Arc::clone(&limiter_stream);
            let tx_c = tx_stream.clone();
            let tid_c = tid.clone();
            async move {
                if ctrl_c.is_stopped() {
                    return Err(std::io::Error::new(
                        std::io::ErrorKind::Interrupted,
                        "upload stopped",
                    ));
                }
                let mut buf = vec![0u8; UPLOAD_CHUNK_BYTES];
                let n = f.read(&mut buf).await?;
                if n == 0 {
                    return Ok(None);
                }
                buf.truncate(n);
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
                        total_bytes,
                        TransferStatus::Running,
                        None,
                        now_ms(),
                    );
                    let _ = tx_c.send(TransferProgressEvent {
                        task_id: tid_c,
                        transferred_bytes: sent,
                        total_bytes,
                        speed_bytes_per_sec: speed,
                        status: TransferStatus::Running,
                        error_message: None,
                    });
                }
                Ok(Some((Bytes::from(buf), (f, sent, last_flush, last_bytes))))
            }
        },
    );

    let body = reqwest::Body::wrap_stream(stream);
    match provider
        .upload_stream(remote_path, body, total_bytes.max(0) as u64)
        .await
    {
        Ok(()) => {
            db.update_transfer_progress(
                task_id,
                total_bytes,
                total_bytes,
                TransferStatus::Completed,
                None,
                now_ms(),
            )?;
            let _ = tx.send(TransferProgressEvent {
                task_id: task_id.to_string(),
                transferred_bytes: total_bytes,
                total_bytes,
                speed_bytes_per_sec: 0,
                status: TransferStatus::Completed,
                error_message: None,
            });
            Ok(())
        }
        Err(_) if control.is_stopped() => Err(CoreError::Cancelled),
        Err(err) => Err(err),
    }
}
