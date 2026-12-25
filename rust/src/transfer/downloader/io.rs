//! Positional disk writes, cooperative abort/backoff helpers, and throttled progress flushing.

use std::fs::File;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use bytes::BytesMut;

use crate::error::{CoreError, CoreResult};
use crate::models::{TransferProgressEvent, TransferStatus};
use crate::transfer::aimd::TaskControl;
use crate::transfer::context::{compute_speed_bps, TransferContext};
use crate::transfer::manager::{now_ms, PROGRESS_INTERVAL_MS};

pub(super) async fn flush_chunk_buffer(
    buf: &mut BytesMut,
    start_byte: i64,
    downloaded: &mut i64,
    file: &Arc<File>,
) -> CoreResult<()> {
    if buf.is_empty() {
        return Ok(());
    }
    let offset = u64::try_from(start_byte.saturating_add(*downloaded))
        .map_err(|_| CoreError::Io("negative chunk write offset".to_string()))?;
    let payload = buf.split().freeze();
    let written = i64::try_from(payload.len()).unwrap_or(i64::MAX);
    let file_clone = Arc::clone(file);
    tokio::task::spawn_blocking(move || write_at_offset(&file_clone, offset, &payload))
        .await
        .map_err(|e| CoreError::Io(format!("disk write task panicked: {e}")))??;
    *downloaded = downloaded.saturating_add(written);
    Ok(())
}

/// Atomic offset write that never touches a shared kernel file pointer.
#[cfg(unix)]
pub(crate) fn write_at_offset(file: &File, offset: u64, buf: &[u8]) -> CoreResult<()> {
    use std::os::unix::fs::FileExt;
    file.write_all_at(buf, offset)
        .map_err(|e| CoreError::Io(format!("failed positional write at {offset}: {e}")))
}

/// Atomic `OVERLAPPED` offset write on Windows — immune to shared-file-pointer corruption.
#[cfg(windows)]
pub(crate) fn write_at_offset(file: &File, mut offset: u64, mut buf: &[u8]) -> CoreResult<()> {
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
        let written_u64 = u64::try_from(written).unwrap_or(u64::MAX);
        offset = offset.saturating_add(written_u64);
        buf = buf.get(written..).unwrap_or(&[]);
    }
    Ok(())
}

pub(super) async fn maybe_emit_progress(
    ctx: &TransferContext,
    progress_gate: &Arc<Mutex<(Instant, i64)>>,
    current_total: i64,
    total_bytes: i64,
    chunk_index: i32,
    chunk_downloaded: i64,
) {
    let maybe_speed = {
        let Ok(mut gate) = progress_gate.lock() else {
            return;
        };
        let elapsed = gate.0.elapsed();
        if elapsed.as_millis() < PROGRESS_INTERVAL_MS {
            None
        } else {
            let delta = current_total.saturating_sub(gate.1).max(0);
            let speed = compute_speed_bps(delta, elapsed);
            *gate = (Instant::now(), current_total);
            Some(speed)
        }
    };
    if let Some(speed) = maybe_speed {
        let tid = ctx.task_id.clone();
        let ts = now_ms();
        let _ = ctx
            .db
            .run_blocking(move |db| {
                let _ =
                    db.update_transfer_chunk_progress(&tid, chunk_index, chunk_downloaded, false);
                db.update_transfer_progress(
                    &tid,
                    &crate::db::repository::TransferProgressUpdate {
                        transferred_bytes: current_total,
                        total_bytes,
                        status: TransferStatus::Running,
                        error_code: None,
                        error_message: None,
                        updated_at: ts,
                    },
                )
            })
            .await;
        let _ = ctx.tx.send(TransferProgressEvent {
            task_id: ctx.task_id.clone(),
            transferred_bytes: current_total,
            total_bytes,
            speed_bytes_per_sec: speed,
            status: TransferStatus::Running,
            error_code: None,
            error_message: None,
        });
    }
}

pub(super) fn backoff_delay(base: Duration, attempt: usize) -> Duration {
    let shift = u32::try_from(attempt.saturating_sub(1).min(5)).unwrap_or(5);
    base.saturating_mul(1u32 << shift)
}

pub(super) async fn wait_sibling_abort(rx: &mut tokio::sync::watch::Receiver<bool>) {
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

pub(super) async fn sleep_or_interrupt(
    duration: Duration,
    control: &TaskControl,
    abort_rx: &mut tokio::sync::watch::Receiver<bool>,
) -> bool {
    if control.is_stopped() || *abort_rx.borrow() {
        return true;
    }
    tokio::select! {
        biased;
        () = control.stopped() => true,
        () = wait_sibling_abort(abort_rx) => true,
        () = tokio::time::sleep(duration) => control.is_stopped() || *abort_rx.borrow(),
    }
}
