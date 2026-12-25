//! Task execution wrappers, outcome classification, and terminal persistence for `TransferManager`.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use tokio::sync::{broadcast, Semaphore};

use crate::db::Database;
use crate::error::{CoreError, CoreErrorCode, CoreResult};
use crate::models::{
    file_name_of, parent_virtual_path, DirUpdatedEvent, TransferDirection, TransferProgressEvent,
    TransferStatus, TransferTask, LOCAL_SERVER_ID,
};
use crate::storage::provider::StorageProvider;
use crate::transfer::aimd::TaskControl;
use crate::transfer::context::{DownloadRequest, RelayRequest, TransferContext};
use crate::transfer::downloader::run_download;
use crate::transfer::manager::{now_ms, part_path_for, TransferConfig};
use crate::transfer::relay::run_streaming_relay;
use crate::transfer::uploader::run_streaming_upload;

pub(crate) struct ClassifiedOutcome {
    pub(crate) status: TransferStatus,
    pub(crate) error_code: Option<CoreErrorCode>,
    pub(crate) message: Option<String>,
    pub(crate) final_counts: Option<(i64, i64)>,
}

pub(crate) struct TerminalProgress {
    pub(crate) transferred: i64,
    pub(crate) total: i64,
    pub(crate) status: TransferStatus,
    pub(crate) error_code: Option<CoreErrorCode>,
    pub(crate) message: Option<String>,
    pub(crate) updated_at: i64,
}

pub(crate) struct DownloadJob {
    pub(crate) ctx: TransferContext,
    pub(crate) http: reqwest::Client,
    pub(crate) config: TransferConfig,
    pub(crate) provider: Arc<dyn StorageProvider>,
    pub(crate) server_id: String,
    pub(crate) remote_path: String,
    pub(crate) local_path: String,
    pub(crate) max_concurrency: i32,
    pub(crate) delete_source_on_complete: bool,
    pub(crate) controls: Arc<Mutex<HashMap<String, Arc<TaskControl>>>>,
    pub(crate) task_semaphore: Arc<Semaphore>,
    pub(crate) dir_updates: Option<broadcast::Sender<DirUpdatedEvent>>,
}

pub(crate) struct UploadJob {
    pub(crate) ctx: TransferContext,
    pub(crate) provider: Arc<dyn StorageProvider>,
    pub(crate) server_id: String,
    pub(crate) local_path: String,
    pub(crate) remote_path: String,
    pub(crate) total_bytes: i64,
    pub(crate) delete_source_on_complete: bool,
    pub(crate) controls: Arc<Mutex<HashMap<String, Arc<TaskControl>>>>,
    pub(crate) task_semaphore: Arc<Semaphore>,
    pub(crate) dir_updates: Option<broadcast::Sender<DirUpdatedEvent>>,
}

pub(crate) struct RelayJob {
    pub(crate) ctx: TransferContext,
    pub(crate) http: reqwest::Client,
    pub(crate) staging_dir: PathBuf,
    pub(crate) src_server_id: String,
    pub(crate) dst_server_id: String,
    pub(crate) src_provider: Arc<dyn StorageProvider>,
    pub(crate) dst_provider: Arc<dyn StorageProvider>,
    pub(crate) src_path: String,
    pub(crate) dst_path: String,
    pub(crate) move_source: bool,
    pub(crate) controls: Arc<Mutex<HashMap<String, Arc<TaskControl>>>>,
    pub(crate) task_semaphore: Arc<Semaphore>,
    pub(crate) dir_updates: Option<broadcast::Sender<DirUpdatedEvent>>,
}

pub(crate) async fn execute_download_job(job: DownloadJob) {
    let permit = acquire_task_permit(&job.task_semaphore, &job.ctx.control).await;
    let outcome = match permit {
        Some(_permit) => {
            run_download(
                &job.ctx,
                DownloadRequest {
                    http: job.http,
                    config: job.config,
                    provider: Arc::clone(&job.provider),
                    server_id: job.server_id.clone(),
                    remote_path: job.remote_path.clone(),
                    local_path: job.local_path.clone(),
                    max_concurrency: job.max_concurrency,
                },
            )
            .await
        }
        None => Err(CoreError::Cancelled),
    };

    let mut classified = classify_outcome(outcome, &job.ctx.control);
    if classified.status == TransferStatus::Cancelled {
        let _ = tokio::fs::remove_file(part_path_for(&job.local_path)).await;
    }
    if classified.status == TransferStatus::Completed && job.delete_source_on_complete {
        let parent = parent_virtual_path(&job.remote_path);
        let name = file_name_of(&job.remote_path);
        let _ = job.provider.delete(&parent, &[name]).await;
        let sid_c = job.server_id.clone();
        let parent_c = parent.clone();
        let _ = job
            .ctx
            .db
            .run_blocking(move |db| db.invalidate_dir_cache(&sid_c, Some(&parent_c)))
            .await;
        if let Some(ref du) = job.dir_updates {
            let _ = du.send(DirUpdatedEvent {
                server_id: job.server_id.clone(),
                path: parent,
                total: -1,
                updated_at: now_ms(),
            });
        }
    }
    if classified.status == TransferStatus::Completed {
        if let Some(ref du) = job.dir_updates {
            let local_parent =
                parent_virtual_path(&crate::storage::local::fs_path_to_local_virtual(
                    std::path::Path::new(&job.local_path),
                ));
            let _ = du.send(DirUpdatedEvent {
                server_id: LOCAL_SERVER_ID.to_string(),
                path: local_parent,
                total: -1,
                updated_at: now_ms(),
            });
        }
    }
    let (transferred, total) =
        resolve_final_counts(&job.ctx.db, &job.ctx.task_id, classified.final_counts).await;
    persist_terminal_progress(
        &job.ctx.db,
        &job.ctx.task_id,
        TerminalProgress {
            transferred,
            total,
            status: classified.status,
            error_code: classified.error_code,
            message: classified.message.clone(),
            updated_at: now_ms(),
        },
    )
    .await;
    if let Ok(mut map) = job.controls.lock() {
        map.remove(&job.ctx.task_id);
    }
    if classified.status == TransferStatus::Paused && job.ctx.control.is_cancelled() {
        classified.status = TransferStatus::Cancelled;
        let _ = tokio::fs::remove_file(part_path_for(&job.local_path)).await;
        persist_terminal_progress(
            &job.ctx.db,
            &job.ctx.task_id,
            TerminalProgress {
                transferred,
                total,
                status: TransferStatus::Cancelled,
                error_code: None,
                message: None,
                updated_at: now_ms(),
            },
        )
        .await;
    }
    let _ = job.ctx.tx.send(TransferProgressEvent {
        task_id: job.ctx.task_id,
        transferred_bytes: transferred,
        total_bytes: total,
        speed_bytes_per_sec: 0,
        status: classified.status,
        error_code: classified.error_code,
        error_message: classified.message,
    });
}

pub(crate) async fn execute_upload_job(job: UploadJob) {
    let permit = acquire_task_permit(&job.task_semaphore, &job.ctx.control).await;
    let outcome = match permit {
        Some(_permit) => {
            run_streaming_upload(
                &job.ctx,
                job.provider,
                &job.local_path,
                &job.remote_path,
                job.total_bytes,
            )
            .await
        }
        None => Err(CoreError::Cancelled),
    };

    let mut classified = classify_outcome(outcome, &job.ctx.control);
    let (transferred, _) =
        resolve_final_counts(&job.ctx.db, &job.ctx.task_id, classified.final_counts).await;
    let completed_at = now_ms();
    persist_terminal_progress(
        &job.ctx.db,
        &job.ctx.task_id,
        TerminalProgress {
            transferred,
            total: job.total_bytes,
            status: classified.status,
            error_code: classified.error_code,
            message: classified.message.clone(),
            updated_at: completed_at,
        },
    )
    .await;
    if let Ok(mut map) = job.controls.lock() {
        map.remove(&job.ctx.task_id);
    }
    if classified.status == TransferStatus::Paused && job.ctx.control.is_cancelled() {
        classified.status = TransferStatus::Cancelled;
        persist_terminal_progress(
            &job.ctx.db,
            &job.ctx.task_id,
            TerminalProgress {
                transferred,
                total: job.total_bytes,
                status: TransferStatus::Cancelled,
                error_code: None,
                message: None,
                updated_at: now_ms(),
            },
        )
        .await;
    }

    if classified.status == TransferStatus::Completed {
        if job.delete_source_on_complete {
            let _ = tokio::fs::remove_file(&job.local_path).await;
        }
        let parent = parent_virtual_path(&job.remote_path);
        let sid_c = job.server_id.clone();
        let parent_c = parent.clone();
        let _ = job
            .ctx
            .db
            .run_blocking(move |db| db.invalidate_dir_cache(&sid_c, Some(&parent_c)))
            .await;
        if let Some(ref du) = job.dir_updates {
            let _ = du.send(DirUpdatedEvent {
                server_id: job.server_id,
                path: parent,
                total: -1,
                updated_at: completed_at,
            });
        }
    }
    let _ = job.ctx.tx.send(TransferProgressEvent {
        task_id: job.ctx.task_id,
        transferred_bytes: transferred,
        total_bytes: job.total_bytes,
        speed_bytes_per_sec: 0,
        status: classified.status,
        error_code: classified.error_code,
        error_message: classified.message,
    });
}

pub(crate) async fn execute_relay_job(job: RelayJob) {
    let permit = acquire_task_permit(&job.task_semaphore, &job.ctx.control).await;
    let outcome = match permit {
        Some(_permit) => {
            run_streaming_relay(
                &job.ctx,
                RelayRequest {
                    http: job.http,
                    staging_dir: job.staging_dir,
                    src_server_id: job.src_server_id.clone(),
                    src_provider: job.src_provider,
                    dst_provider: job.dst_provider,
                    src_path: job.src_path.clone(),
                    dst_path: job.dst_path.clone(),
                    move_source: job.move_source,
                },
            )
            .await
        }
        None => Err(CoreError::Cancelled),
    };

    let mut classified = classify_outcome(outcome, &job.ctx.control);
    let (transferred, total) =
        resolve_final_counts(&job.ctx.db, &job.ctx.task_id, classified.final_counts).await;
    let completed_at = now_ms();
    persist_terminal_progress(
        &job.ctx.db,
        &job.ctx.task_id,
        TerminalProgress {
            transferred,
            total,
            status: classified.status,
            error_code: classified.error_code,
            message: classified.message.clone(),
            updated_at: completed_at,
        },
    )
    .await;
    if let Ok(mut map) = job.controls.lock() {
        map.remove(&job.ctx.task_id);
    }
    if classified.status == TransferStatus::Paused && job.ctx.control.is_cancelled() {
        classified.status = TransferStatus::Cancelled;
        persist_terminal_progress(
            &job.ctx.db,
            &job.ctx.task_id,
            TerminalProgress {
                transferred,
                total,
                status: TransferStatus::Cancelled,
                error_code: None,
                message: None,
                updated_at: now_ms(),
            },
        )
        .await;
    }

    if classified.status == TransferStatus::Completed {
        let dst_parent = parent_virtual_path(&job.dst_path);
        let sid_d = job.dst_server_id.clone();
        let dp_d = dst_parent.clone();
        let _ = job
            .ctx
            .db
            .run_blocking(move |db| db.invalidate_dir_cache(&sid_d, Some(&dp_d)))
            .await;
        if let Some(ref du) = job.dir_updates {
            let _ = du.send(DirUpdatedEvent {
                server_id: job.dst_server_id,
                path: dst_parent,
                total: -1,
                updated_at: completed_at,
            });
            if job.move_source {
                let src_parent = parent_virtual_path(&job.src_path);
                let sid_s = job.src_server_id.clone();
                let sp_s = src_parent.clone();
                let _ = job
                    .ctx
                    .db
                    .run_blocking(move |db| db.invalidate_dir_cache(&sid_s, Some(&sp_s)))
                    .await;
                let _ = du.send(DirUpdatedEvent {
                    server_id: job.src_server_id,
                    path: src_parent,
                    total: -1,
                    updated_at: completed_at,
                });
            }
        }
    }
    let _ = job.ctx.tx.send(TransferProgressEvent {
        task_id: job.ctx.task_id,
        transferred_bytes: transferred,
        total_bytes: total,
        speed_bytes_per_sec: 0,
        status: classified.status,
        error_code: classified.error_code,
        error_message: classified.message,
    });
}

pub(crate) fn classify_outcome(
    outcome: CoreResult<(i64, i64)>,
    control: &TaskControl,
) -> ClassifiedOutcome {
    match outcome {
        Ok(counts) => ClassifiedOutcome {
            status: TransferStatus::Completed,
            error_code: None,
            message: None,
            final_counts: Some(counts),
        },
        Err(CoreError::Cancelled) if control.is_cancelled() => ClassifiedOutcome {
            status: TransferStatus::Cancelled,
            error_code: None,
            message: None,
            final_counts: None,
        },
        Err(CoreError::Cancelled) if control.is_paused() => ClassifiedOutcome {
            status: TransferStatus::Paused,
            error_code: None,
            message: None,
            final_counts: None,
        },
        Err(CoreError::Cancelled) => ClassifiedOutcome {
            status: TransferStatus::Cancelled,
            error_code: None,
            message: None,
            final_counts: None,
        },
        Err(err) => {
            let code = err.code();
            let message = err.to_ffi_error().message;
            ClassifiedOutcome {
                status: TransferStatus::Failed,
                error_code: Some(code),
                message: Some(message),
                final_counts: None,
            }
        }
    }
}

pub(crate) async fn resolve_final_counts(
    db: &Arc<Database>,
    task_id: &str,
    final_counts: Option<(i64, i64)>,
) -> (i64, i64) {
    if let Some(pair) = final_counts {
        return pair;
    }
    let tid = task_id.to_string();
    let snapshot = db
        .run_blocking(move |db| db.get_transfer_task(&tid))
        .await
        .ok()
        .flatten();
    (
        snapshot.as_ref().map_or(0, |t| t.transferred_bytes),
        snapshot.as_ref().map_or(0, |t| t.total_bytes),
    )
}

pub(crate) async fn persist_terminal_progress(
    db: &Arc<Database>,
    task_id: &str,
    progress: TerminalProgress,
) {
    let tid = task_id.to_string();
    let _ = db
        .run_blocking(move |db| {
            // Never let a non-terminal status (e.g. Paused) overwrite an already-terminal
            // status (e.g. Cancelled) persisted concurrently by cancel_task().
            if !progress.status.is_terminal()
                && db
                    .get_transfer_task(&tid)?
                    .is_some_and(|existing| existing.status.is_terminal())
            {
                return Ok(());
            }
            db.update_transfer_progress(
                &tid,
                &crate::db::repository::TransferProgressUpdate {
                    transferred_bytes: progress.transferred,
                    total_bytes: progress.total,
                    status: progress.status,
                    error_code: progress.error_code,
                    error_message: progress.message.as_deref(),
                    updated_at: progress.updated_at,
                },
            )
        })
        .await;
}

pub(crate) fn cleanup_part_file_if_download(task: &TransferTask) {
    if task.direction == TransferDirection::Download && !task.local_path.is_empty() {
        let part = part_path_for(&task.local_path);
        let _ = std::fs::remove_file(part);
    }
}

async fn acquire_task_permit(
    semaphore: &Arc<Semaphore>,
    control: &TaskControl,
) -> Option<tokio::sync::OwnedSemaphorePermit> {
    if control.is_stopped() {
        return None;
    }
    tokio::select! {
        biased;
        () = control.stopped() => None,
        permit = Arc::clone(semaphore).acquire_owned() => permit.ok(),
    }
}
