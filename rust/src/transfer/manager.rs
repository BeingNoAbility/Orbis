//! Transfer queue orchestrator: coordinates task persistence, pause/resume/cancel
//! controls, shared global rate limiting, and progress broadcasts.

use std::collections::HashMap;
use std::sync::atomic::Ordering;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use tokio::sync::broadcast;

use crate::db::Database;
use crate::error::{CoreError, CoreResult};
use crate::models::{
    file_name_of, infer_file_type, ServerConfig, TransferDirection, TransferProgressEvent,
    TransferStatus, TransferTask,
};
use crate::proxy::build_proxy_client;
use crate::storage::provider::StorageProvider;
use crate::transfer::aimd::TaskControl;
use crate::transfer::downloader::run_download;
use crate::transfer::limiter::SharedRateLimiter;
use crate::transfer::uploader::run_streaming_upload;

/// Milliseconds between two progress flushes to SQLite / Dart.
pub(crate) const PROGRESS_INTERVAL_MS: u128 = 250;

/// Tunable parameters for the concurrent transfer engine.
#[derive(Debug, Clone)]
pub struct TransferConfig {
    /// Minimum chunk size before splitting across concurrent Range workers (default: 2 MiB).
    pub min_chunk_size: i64,
    /// Per-read stall timeout before resetting a stuck TCP stream (default: 15s).
    pub stall_timeout: Duration,
    /// Maximum retries per chunk on transient errors, stalls, 429, or 401/403/410 expiry.
    pub max_chunk_retries: usize,
    /// Base backoff duration when 429 omits `Retry-After` or a chunk stalls.
    pub base_backoff: Duration,
}

impl Default for TransferConfig {
    fn default() -> Self {
        Self {
            min_chunk_size: 2 * 1024 * 1024,
            stall_timeout: Duration::from_secs(15),
            max_chunk_retries: 5,
            base_backoff: Duration::from_millis(500),
        }
    }
}

/// Owns the transfer queue, pause/cancel controls, shared speed limiter, and progress broadcast.
pub struct TransferManager {
    db: Arc<Database>,
    http_no_redirect: reqwest::Client,
    insecure_http_no_redirect: reqwest::Client,
    config: TransferConfig,
    controls: Arc<Mutex<HashMap<String, Arc<TaskControl>>>>,
    rate_limiter: Arc<SharedRateLimiter>,
    tx: broadcast::Sender<TransferProgressEvent>,
}

impl std::fmt::Debug for TransferManager {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("TransferManager").finish_non_exhaustive()
    }
}

impl TransferManager {
    /// Builds a manager bound to a database and an HTTP client using default settings.
    pub fn new(db: Arc<Database>, http: reqwest::Client) -> Self {
        Self::with_config(db, http, TransferConfig::default())
    }

    /// Builds a manager with custom chunking / timeout / backoff settings.
    pub fn with_config(db: Arc<Database>, _http: reqwest::Client, config: TransferConfig) -> Self {
        let (tx, _rx) = broadcast::channel(256);
        Self {
            db,
            http_no_redirect: build_proxy_client(false),
            insecure_http_no_redirect: build_proxy_client(true),
            config,
            controls: Arc::new(Mutex::new(HashMap::new())),
            rate_limiter: Arc::new(SharedRateLimiter::new()),
            tx,
        }
    }

    /// Configures a global transfer speed cap in bytes/second (`<= 0` disables throttling).
    pub fn set_speed_limit_bytes_per_sec(&self, bytes_per_sec: i64) {
        self.rate_limiter.set_limit_bps(bytes_per_sec);
    }

    /// Reads the active global speed limit in bytes/second (`0` = unlimited).
    pub fn speed_limit_bytes_per_sec(&self) -> i64 {
        self.rate_limiter.limit_bps()
    }

    /// Subscribes to progress events.
    pub fn subscribe(&self) -> broadcast::Receiver<TransferProgressEvent> {
        self.tx.subscribe()
    }

    /// Lists every known transfer task, newest first.
    pub fn list_tasks(&self) -> CoreResult<Vec<TransferTask>> {
        self.db.list_transfer_tasks()
    }

    /// Removes a single transfer task record (cancelling it first if still active).
    pub fn remove_task(&self, task_id: &str) -> CoreResult<()> {
        let _ = self.cancel_task(task_id);
        self.db.delete_transfer_task(task_id)
    }

    /// Clears all completed, failed, and cancelled transfer records.
    pub fn clear_terminal_tasks(&self) -> CoreResult<()> {
        self.db.clear_terminal_transfer_tasks()
    }

    /// Queues a new download and starts it on `runtime`.
    pub fn enqueue_download(
        &self,
        runtime: &tokio::runtime::Handle,
        server: &ServerConfig,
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
            remote_path,
            local_path,
            file_name,
            total_bytes: 0,
            transferred_bytes: 0,
            status: TransferStatus::Pending,
            error_message: None,
            etag: None,
            created_at: now,
            updated_at: now,
        };
        self.db.upsert_transfer_task(&task)?;
        self.spawn_download(runtime, server, provider, task)
    }

    /// Resumes a paused or failed transfer respecting its original direction
    /// (`Download` resumes chunked/single-stream; `Upload` restarts streaming upload).
    pub fn resume_task(
        &self,
        runtime: &tokio::runtime::Handle,
        server: &ServerConfig,
        provider: Arc<dyn StorageProvider>,
        task_id: &str,
    ) -> CoreResult<TransferTask> {
        let mut task = self
            .db
            .get_transfer_task(task_id)?
            .ok_or_else(|| CoreError::NotFound(format!("transfer task {task_id}")))?;
        match task.direction {
            TransferDirection::Download => {
                task.status = TransferStatus::Pending;
                task.error_message = None;
                task.updated_at = now_ms();
                self.db.upsert_transfer_task(&task)?;
                self.spawn_download(runtime, server, provider, task)
            }
            TransferDirection::Upload => {
                let meta = std::fs::metadata(&task.local_path).map_err(|e| {
                    CoreError::Io(format!(
                        "failed to stat local upload file {}: {e}",
                        task.local_path
                    ))
                })?;
                task.total_bytes = meta.len() as i64;
                task.transferred_bytes = 0;
                task.status = TransferStatus::Pending;
                task.error_message = None;
                task.updated_at = now_ms();
                self.db.upsert_transfer_task(&task)?;
                self.spawn_upload(runtime, provider, task)
            }
        }
    }

    /// Resumes an existing download task by `task_id` using its persisted ETag and chunk checkpoints.
    pub fn resume_download(
        &self,
        runtime: &tokio::runtime::Handle,
        server: &ServerConfig,
        provider: Arc<dyn StorageProvider>,
        task_id: &str,
    ) -> CoreResult<TransferTask> {
        self.resume_task(runtime, server, provider, task_id)
    }

    /// Queues a zero-copy streaming upload from `local_path` to `remote_path`.
    pub fn enqueue_upload(
        &self,
        runtime: &tokio::runtime::Handle,
        server: &ServerConfig,
        provider: Arc<dyn StorageProvider>,
        local_path: String,
        remote_path: String,
    ) -> CoreResult<TransferTask> {
        let meta = std::fs::metadata(&local_path).map_err(|e| {
            CoreError::Io(format!(
                "failed to stat local upload file {local_path}: {e}"
            ))
        })?;
        let total_bytes = meta.len() as i64;
        let now = now_ms();
        let file_name = file_name_of(&remote_path);
        let task = TransferTask {
            id: uuid::Uuid::new_v4().to_string(),
            server_id: server.id.clone(),
            direction: TransferDirection::Upload,
            remote_path,
            local_path,
            file_name,
            total_bytes,
            transferred_bytes: 0,
            status: TransferStatus::Pending,
            error_message: None,
            etag: None,
            created_at: now,
            updated_at: now,
        };
        self.db.upsert_transfer_task(&task)?;
        self.spawn_upload(runtime, provider, task)
    }

    fn spawn_upload(
        &self,
        runtime: &tokio::runtime::Handle,
        provider: Arc<dyn StorageProvider>,
        task: TransferTask,
    ) -> CoreResult<TransferTask> {
        let control = Arc::new(TaskControl::default());
        self.register_control(&task.id, Arc::clone(&control))?;

        let db = Arc::clone(&self.db);
        let controls = Arc::clone(&self.controls);
        let rate_limiter = Arc::clone(&self.rate_limiter);
        let tx = self.tx.clone();
        let task_id = task.id.clone();
        let local_path = task.local_path.clone();
        let remote_path = task.remote_path.clone();
        let total_bytes = task.total_bytes;

        runtime.spawn(async move {
            let outcome = run_streaming_upload(
                &db,
                provider,
                &task_id,
                &local_path,
                &remote_path,
                total_bytes,
                &control,
                &rate_limiter,
                &tx,
            )
            .await;

            if let Ok(mut map) = controls.lock() {
                map.remove(&task_id);
            }

            let (status, message) = match outcome {
                Ok(()) => (TransferStatus::Completed, None),
                Err(CoreError::Cancelled) if control.is_paused() => (TransferStatus::Paused, None),
                Err(CoreError::Cancelled) => (TransferStatus::Cancelled, None),
                Err(err) => (TransferStatus::Failed, Some(err.to_ffi_string())),
            };
            let snapshot = db.get_transfer_task(&task_id).ok().flatten();
            let transferred = snapshot.as_ref().map(|t| t.transferred_bytes).unwrap_or(0);
            let _ = db.update_transfer_status(&task_id, status, message.as_deref(), now_ms());
            let _ = tx.send(TransferProgressEvent {
                task_id: task_id.clone(),
                transferred_bytes: transferred,
                total_bytes,
                speed_bytes_per_sec: 0,
                status,
                error_message: message,
            });
        });

        Ok(task)
    }

    fn spawn_download(
        &self,
        runtime: &tokio::runtime::Handle,
        server: &ServerConfig,
        provider: Arc<dyn StorageProvider>,
        task: TransferTask,
    ) -> CoreResult<TransferTask> {
        let control = Arc::new(TaskControl::default());
        self.register_control(&task.id, Arc::clone(&control))?;

        let db = Arc::clone(&self.db);
        let http = if server.allow_insecure_tls {
            self.insecure_http_no_redirect.clone()
        } else {
            self.http_no_redirect.clone()
        };
        let server_id = server.id.clone();
        let config = self.config.clone();
        let tx = self.tx.clone();
        let controls = Arc::clone(&self.controls);
        let rate_limiter = Arc::clone(&self.rate_limiter);
        let task_id = task.id.clone();
        let remote_path = task.remote_path.clone();
        let local_path = task.local_path.clone();
        let max_concurrency = server.max_concurrency.max(1);
        let _ = infer_file_type(&task.file_name, false);

        runtime.spawn(async move {
            let outcome = run_download(
                &db,
                &http,
                &config,
                provider,
                &server_id,
                &task_id,
                &remote_path,
                &local_path,
                max_concurrency,
                &control,
                &rate_limiter,
                &tx,
            )
            .await;

            if let Ok(mut map) = controls.lock() {
                map.remove(&task_id);
            }

            let (status, message) = match outcome {
                Ok(()) => (TransferStatus::Completed, None),
                Err(CoreError::Cancelled) if control.is_paused() => (TransferStatus::Paused, None),
                Err(CoreError::Cancelled) => (TransferStatus::Cancelled, None),
                Err(err) => (TransferStatus::Failed, Some(err.to_ffi_string())),
            };
            let snapshot = db.get_transfer_task(&task_id).ok().flatten();
            let transferred = snapshot.as_ref().map(|t| t.transferred_bytes).unwrap_or(0);
            let total = snapshot.as_ref().map(|t| t.total_bytes).unwrap_or(0);
            let _ = db.update_transfer_status(&task_id, status, message.as_deref(), now_ms());
            let _ = tx.send(TransferProgressEvent {
                task_id: task_id.to_string(),
                transferred_bytes: transferred,
                total_bytes: total,
                speed_bytes_per_sec: 0,
                status,
                error_message: message,
            });
        });

        Ok(task)
    }

    /// Pauses a running task while preserving `.part` and SQLite chunk checkpoints for later resume.
    pub fn pause_task(&self, task_id: &str) -> CoreResult<()> {
        let control = {
            let map = self
                .controls
                .lock()
                .map_err(|_| CoreError::Database("control mutex poisoned".to_string()))?;
            map.get(task_id).cloned()
        };
        match control {
            Some(ctrl) => {
                ctrl.pause.store(true, Ordering::SeqCst);
                Ok(())
            }
            None => {
                if let Some(task) = self.db.get_transfer_task(task_id)? {
                    if !task.status.is_terminal() {
                        self.db.update_transfer_status(
                            task_id,
                            TransferStatus::Paused,
                            None,
                            now_ms(),
                        )?;
                    }
                }
                Ok(())
            }
        }
    }

    /// Requests cancellation of a task (deletes staging `.part` file).
    pub fn cancel_task(&self, task_id: &str) -> CoreResult<()> {
        let control = {
            let map = self
                .controls
                .lock()
                .map_err(|_| CoreError::Database("control mutex poisoned".to_string()))?;
            map.get(task_id).cloned()
        };
        match control {
            Some(ctrl) => {
                ctrl.cancel.store(true, Ordering::SeqCst);
                Ok(())
            }
            None => {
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

    fn register_control(&self, task_id: &str, control: Arc<TaskControl>) -> CoreResult<()> {
        let mut map = self
            .controls
            .lock()
            .map_err(|_| CoreError::Database("control mutex poisoned".to_string()))?;
        map.insert(task_id.to_string(), control);
        Ok(())
    }

    /// Drops the control entry of a finished task (keeps the map bounded).
    pub fn forget_task(&self, task_id: &str) {
        if let Ok(mut map) = self.controls.lock() {
            map.remove(task_id);
        }
    }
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
