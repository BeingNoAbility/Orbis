//! Baseline single-stream transfer engine.
//!
//! Stage-1 scope is deliberately small: one `GET` per task, `.part` staging file,
//! atomic rename on completion, cancellation flag, and progress broadcast. The
//! concurrent Range engine belongs to Stage 2 and plugs into the same struct
//! (see the `TODO(STAGE2-ARCHITECT)` anchors below).

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use futures_util::StreamExt;
use tokio::io::AsyncWriteExt;
use tokio::sync::broadcast;

use crate::db::Database;
use crate::error::{CoreError, CoreResult};
use crate::models::{
    file_name_of, infer_file_type, TransferDirection, TransferProgressEvent, TransferStatus,
    TransferTask,
};
use crate::storage::provider::StorageProvider;

/// Milliseconds between two progress flushes to SQLite / Dart.
const PROGRESS_INTERVAL_MS: u128 = 250;

/// Owns the transfer queue, the cancellation flags and the progress broadcast.
pub struct TransferManager {
    db: Arc<Database>,
    http: reqwest::Client,
    cancel_flags: Arc<Mutex<HashMap<String, Arc<AtomicBool>>>>,
    tx: broadcast::Sender<TransferProgressEvent>,
}

impl std::fmt::Debug for TransferManager {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("TransferManager").finish_non_exhaustive()
    }
}

impl TransferManager {
    /// Builds a manager bound to a database and an HTTP client.
    pub fn new(db: Arc<Database>, http: reqwest::Client) -> Self {
        let (tx, _rx) = broadcast::channel(256);
        Self {
            db,
            http,
            cancel_flags: Arc::new(Mutex::new(HashMap::new())),
            tx,
        }
    }

    /// Subscribes to progress events.
    pub fn subscribe(&self) -> broadcast::Receiver<TransferProgressEvent> {
        self.tx.subscribe()
    }

    /// Lists every known transfer task, newest first.
    pub fn list_tasks(&self) -> CoreResult<Vec<TransferTask>> {
        self.db.list_transfer_tasks()
    }

    /// Queues a download and starts it on `runtime`.
    ///
    /// The task row is written *before* the future is spawned so Flutter can show
    /// it immediately, even if the transfer fails on the first byte.
    pub fn enqueue_download(
        &self,
        runtime: &tokio::runtime::Handle,
        server: &crate::models::ServerConfig,
        provider: Arc<dyn StorageProvider>,
        remote_path: String,
        local_path: String,
    ) -> CoreResult<TransferTask> {
        let now = now_ms();
        let file_name = file_name_of(&remote_path);
        let task = TransferTask {
            id: uuid::Uuid::new_v4().to_string(),
            server_id: server.id.clone(),
            direction: TransferDirection::Download,
            remote_path: remote_path.clone(),
            local_path: local_path.clone(),
            file_name: file_name.clone(),
            total_bytes: 0,
            transferred_bytes: 0,
            status: TransferStatus::Pending,
            error_message: None,
            etag: None,
            created_at: now,
            updated_at: now,
        };
        self.db.upsert_transfer_task(&task)?;

        let cancel_flag = Arc::new(AtomicBool::new(false));
        self.register_cancel_flag(&task.id, cancel_flag.clone())?;

        let db = Arc::clone(&self.db);
        let http = self.http.clone();
        let tx = self.tx.clone();
        let task_id = task.id.clone();
        let server_id = server.id.clone();
        let spawn_path = remote_path;
        let spawn_local = local_path;
        let _ = infer_file_type(&file_name, false); // keeps type inference wired for Stage 2

        runtime.spawn(async move {
            let outcome = download_once(
                &db,
                &http,
                provider,
                &task_id,
                &spawn_path,
                &spawn_local,
                &cancel_flag,
                &tx,
            )
            .await;
            let (status, message) = match outcome {
                Ok(()) => (TransferStatus::Completed, None),
                Err(CoreError::Cancelled) => (TransferStatus::Cancelled, None),
                Err(err) => (TransferStatus::Failed, Some(err.to_ffi_string())),
            };
            let transferred = db
                .get_transfer_task(&task_id)
                .ok()
                .flatten()
                .map(|task| task.transferred_bytes)
                .unwrap_or(0);
            let total = db
                .get_transfer_task(&task_id)
                .ok()
                .flatten()
                .map(|task| task.total_bytes)
                .unwrap_or(0);
            let _ = db.update_transfer_status(&task_id, status, message.as_deref(), now_ms());
            let _ = tx.send(TransferProgressEvent {
                task_id: task_id.clone(),
                transferred_bytes: transferred,
                total_bytes: total,
                speed_bytes_per_sec: 0,
                status,
                error_message: message,
            });
            let _ = server_id;
        });

        Ok(task)
    }

    /// Requests cancellation of a task.
    pub fn cancel_task(&self, task_id: &str) -> CoreResult<()> {
        let flag = {
            let flags = self
                .cancel_flags
                .lock()
                .map_err(|_| CoreError::Database("cancel flag mutex poisoned".to_string()))?;
            flags.get(task_id).cloned()
        };
        match flag {
            Some(flag) => {
                flag.store(true, Ordering::SeqCst);
                Ok(())
            }
            None => {
                // Nothing running: make sure the persisted state is terminal too.
                if let Some(task) = self.db.get_transfer_task(task_id)? {
                    if !task.status.is_terminal() {
                        self.db.update_transfer_status(
                            task_id,
                            TransferStatus::Cancelled,
                            None,
                            now_ms(),
                        )?;
                    }
                }
                Ok(())
            }
        }
    }

    fn register_cancel_flag(&self, task_id: &str, flag: Arc<AtomicBool>) -> CoreResult<()> {
        let mut flags = self
            .cancel_flags
            .lock()
            .map_err(|_| CoreError::Database("cancel flag mutex poisoned".to_string()))?;
        flags.insert(task_id.to_string(), flag);
        Ok(())
    }

    /// Drops the cancellation flag of a finished task (keeps the map bounded).
    pub fn forget_task(&self, task_id: &str) {
        if let Ok(mut flags) = self.cancel_flags.lock() {
            flags.remove(task_id);
        }
    }
}

/// Streams one file to `<local_path>.part`, then renames it atomically.
#[allow(clippy::too_many_arguments)]
async fn download_once(
    db: &Arc<Database>,
    http: &reqwest::Client,
    provider: Arc<dyn StorageProvider>,
    task_id: &str,
    remote_path: &str,
    local_path: &str,
    cancel_flag: &Arc<AtomicBool>,
    tx: &broadcast::Sender<TransferProgressEvent>,
) -> CoreResult<()> {
    // TODO(STAGE2-ARCHITECT): Upgrade single-stream download to concurrent Range chunked downloader
    // using plan_chunks(), AIMD 429 backoff, and SQLite transfer_chunks ETag-verified resume.

    db.update_transfer_status(task_id, TransferStatus::Running, None, now_ms())?;
    let _ = tx.send(TransferProgressEvent {
        task_id: task_id.to_string(),
        transferred_bytes: 0,
        total_bytes: 0,
        speed_bytes_per_sec: 0,
        status: TransferStatus::Running,
        error_message: None,
    });

    let resolved = provider.resolve_stream(remote_path, None).await?;

    let local = std::path::Path::new(local_path);
    if let Some(parent) = local.parent() {
        if !parent.as_os_str().is_empty() {
            tokio::fs::create_dir_all(parent).await.map_err(|e| {
                CoreError::Io(format!("failed to create {}: {e}", parent.display()))
            })?;
        }
    }
    let part_path = part_path_for(local_path);

    let mut request = http.get(&resolved.url);
    for header in &resolved.headers {
        request = request.header(header.name.as_str(), header.value.as_str());
    }

    let response = request.send().await?;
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

    let total = response
        .headers()
        .get(reqwest::header::CONTENT_LENGTH)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.trim().parse::<i64>().ok())
        .or(resolved.content_length)
        .unwrap_or(0);

    let etag = response
        .headers()
        .get(reqwest::header::ETAG)
        .and_then(|v| v.to_str().ok())
        .map(|v| v.to_string());

    if let Some(task) = db.get_transfer_task(task_id)? {
        let mut updated = task;
        updated.total_bytes = total;
        updated.status = TransferStatus::Running;
        updated.etag = etag;
        updated.updated_at = now_ms();
        db.upsert_transfer_task(&updated)?;
    }

    let mut file = tokio::fs::File::create(&part_path)
        .await
        .map_err(|e| CoreError::Io(format!("failed to create {part_path}: {e}")))?;

    let mut stream = response.bytes_stream();
    let mut transferred: i64 = 0;
    let mut last_flush = std::time::Instant::now();
    let mut last_bytes = 0i64;

    while let Some(chunk) = stream.next().await {
        if cancel_flag.load(Ordering::SeqCst) {
            drop(file);
            let _ = tokio::fs::remove_file(&part_path).await;
            return Err(CoreError::Cancelled);
        }
        let bytes = chunk?;
        file.write_all(&bytes)
            .await
            .map_err(|e| CoreError::Io(format!("failed to write {part_path:?}: {e}")))?;
        transferred += bytes.len() as i64;

        if last_flush.elapsed().as_millis() >= PROGRESS_INTERVAL_MS {
            let elapsed_secs = last_flush.elapsed().as_secs_f64().max(0.001);
            let speed = (((transferred - last_bytes) as f64) / elapsed_secs) as i64;
            last_flush = std::time::Instant::now();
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

    if cancel_flag.load(Ordering::SeqCst) {
        let _ = tokio::fs::remove_file(&part_path).await;
        return Err(CoreError::Cancelled);
    }

    tokio::fs::rename(&part_path, local)
        .await
        .map_err(|e| CoreError::Io(format!("failed to finalize {local_path}: {e}")))?;

    db.update_transfer_progress(
        task_id,
        transferred,
        if total > 0 { total } else { transferred },
        TransferStatus::Completed,
        None,
        now_ms(),
    )?;
    let _ = tx.send(TransferProgressEvent {
        task_id: task_id.to_string(),
        transferred_bytes: transferred,
        total_bytes: if total > 0 { total } else { transferred },
        speed_bytes_per_sec: 0,
        status: TransferStatus::Completed,
        error_message: None,
    });
    Ok(())
}

/// `<path>.part` staging name used for atomic completion.
pub fn part_path_for(local_path: &str) -> String {
    format!("{local_path}.part")
}

/// Milliseconds since the Unix epoch.
pub fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}
