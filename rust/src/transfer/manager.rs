//! Transfer queue orchestrator: coordinates task persistence, pause/resume/cancel
//! controls, shared global rate limiting, and progress broadcasts.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use tokio::sync::{broadcast, Semaphore};

use crate::db::Database;
use crate::error::{CoreError, CoreResult};
use crate::models::{
    file_name_of, DirUpdatedEvent, ServerConfig, TransferDirection, TransferProgressEvent,
    TransferStatus, TransferTask,
};
use crate::proxy::build_proxy_client;
use crate::storage::provider::StorageProvider;
use crate::storage::HttpClients;
use crate::transfer::aimd::TaskControl;
use crate::transfer::context::{RelayParams, TransferContext};
use crate::transfer::limiter::SharedRateLimiter;
use crate::transfer::outcome::{
    cleanup_part_file_if_download, execute_download_job, execute_relay_job, execute_upload_job,
    DownloadJob, RelayJob, UploadJob,
};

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
    /// Maximum number of active file transfers executing concurrently (default: 3).
    pub max_concurrent_tasks: usize,
}

impl Default for TransferConfig {
    fn default() -> Self {
        Self {
            min_chunk_size: 2 * 1024 * 1024,
            stall_timeout: Duration::from_secs(15),
            max_chunk_retries: 5,
            base_backoff: Duration::from_millis(500),
            max_concurrent_tasks: 3,
        }
    }
}

/// Owns the transfer queue, pause/cancel controls, shared speed limiter, and progress broadcast.
pub struct TransferManager {
    db: Arc<Database>,
    http_no_redirect: reqwest::Client,
    insecure_http_no_redirect: reqwest::Client,
    config: TransferConfig,
    staging_dir: PathBuf,
    task_semaphore: Arc<Semaphore>,
    controls: Arc<Mutex<HashMap<String, Arc<TaskControl>>>>,
    rate_limiter: Arc<SharedRateLimiter>,
    tx: broadcast::Sender<TransferProgressEvent>,
    dir_updates: Option<broadcast::Sender<DirUpdatedEvent>>,
}

impl std::fmt::Debug for TransferManager {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("TransferManager")
            .field("staging_dir", &self.staging_dir)
            .finish_non_exhaustive()
    }
}

impl TransferManager {
    /// Builds a manager bound to a database and an HTTP client using default settings.
    pub fn new(db: Arc<Database>, http: reqwest::Client) -> Self {
        Self::with_config(db, http, TransferConfig::default())
    }

    /// Builds a manager using shared process-wide HTTP clients (zero duplicate TLS stores).
    pub fn with_clients(db: Arc<Database>, clients: &HttpClients, config: TransferConfig) -> Self {
        let _ = db.recover_interrupted_transfers(now_ms());
        let (tx, _rx) = broadcast::channel(256);
        let permits = config.max_concurrent_tasks.max(1);
        Self {
            db,
            http_no_redirect: clients.no_redirect.clone(),
            insecure_http_no_redirect: clients.insecure_no_redirect.clone(),
            config,
            staging_dir: PathBuf::from(".orbis_relay_tmp"),
            task_semaphore: Arc::new(Semaphore::new(permits)),
            controls: Arc::new(Mutex::new(HashMap::new())),
            rate_limiter: Arc::new(SharedRateLimiter::new()),
            tx,
            dir_updates: None,
        }
    }

    /// Builds a manager with custom chunking / timeout / backoff settings (used by tests).
    pub fn with_config(db: Arc<Database>, http: reqwest::Client, config: TransferConfig) -> Self {
        let _ = db.recover_interrupted_transfers(now_ms());
        let (tx, _rx) = broadcast::channel(256);
        let permits = config.max_concurrent_tasks.max(1);
        let insecure = build_proxy_client(true).unwrap_or_else(|_| http.clone());
        Self {
            db,
            http_no_redirect: http,
            insecure_http_no_redirect: insecure,
            config,
            staging_dir: PathBuf::from(".orbis_relay_tmp"),
            task_semaphore: Arc::new(Semaphore::new(permits)),
            controls: Arc::new(Mutex::new(HashMap::new())),
            rate_limiter: Arc::new(SharedRateLimiter::new()),
            tx,
            dir_updates: None,
        }
    }

    /// Sets the app-private temporary staging directory for chunked relay fallback.
    pub fn with_staging_dir(mut self, staging_dir: PathBuf) -> Self {
        self.staging_dir = staging_dir;
        self
    }

    /// Attaches a directory update broadcast channel so completed uploads/relays
    /// invalidate SQLite cache and trigger live directory refreshes in Flutter.
    pub fn with_dir_updates(mut self, dir_updates: broadcast::Sender<DirUpdatedEvent>) -> Self {
        self.dir_updates = Some(dir_updates);
        self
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

    /// Removes a single transfer task record (cancelling it first if still active
    /// and cleaning up any lingering `.part` file for idle downloads).
    pub fn remove_task(&self, task_id: &str) -> CoreResult<()> {
        let task = self.db.get_transfer_task(task_id)?;
        let is_active = self
            .controls
            .lock()
            .is_ok_and(|map| map.contains_key(task_id));
        let _ = self.cancel_task(task_id);
        if !is_active {
            if let Some(ref t) = task {
                cleanup_part_file_if_download(t);
            }
        }
        self.db.delete_transfer_task(task_id)
    }

    /// Clears all completed, failed, and cancelled transfer records and removes
    /// any leftover `.part` files belonging to failed or cancelled downloads.
    pub fn clear_terminal_tasks(&self) -> CoreResult<()> {
        if let Ok(tasks) = self.db.list_transfer_tasks() {
            let active_ids: std::collections::HashSet<String> = self
                .controls
                .lock()
                .map(|map| map.keys().cloned().collect())
                .unwrap_or_default();
            for task in &tasks {
                if matches!(
                    task.status,
                    TransferStatus::Failed | TransferStatus::Cancelled
                ) && !active_ids.contains(&task.id)
                {
                    cleanup_part_file_if_download(task);
                }
            }
        }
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
        self.enqueue_download_with_options(
            runtime,
            server,
            provider,
            remote_path,
            local_path,
            false,
        )
    }

    /// Queues a download that optionally deletes the remote source file after
    /// verified completion (used by cross-storage Cut + Paste).
    pub fn enqueue_download_with_options(
        &self,
        runtime: &tokio::runtime::Handle,
        server: &ServerConfig,
        provider: Arc<dyn StorageProvider>,
        remote_path: String,
        local_path: String,
        delete_source_on_complete: bool,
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
            error_code: None,
            error_message: None,
            etag: None,
            created_at: now,
            updated_at: now,
        };
        self.db.upsert_transfer_task(&task)?;
        if delete_source_on_complete {
            let _ = self.db.set_transfer_delete_source(&task.id, true);
        }
        self.spawn_download(runtime, server, provider, task, delete_source_on_complete)
    }

    /// Queues a zero-disk streaming cross-site relay (Remote A -> Remote B).
    pub fn enqueue_relay(
        &self,
        runtime: &tokio::runtime::Handle,
        params: RelayParams,
    ) -> CoreResult<TransferTask> {
        let now = now_ms();
        let file_name = file_name_of(&params.dst_path);
        let encoded_src = format!("relay://{}|{}", params.src_server.id, params.src_path);
        let task = TransferTask {
            id: uuid::Uuid::new_v4().to_string(),
            server_id: params.dst_server.id.clone(),
            direction: TransferDirection::Relay,
            remote_path: params.dst_path.clone(),
            local_path: encoded_src,
            file_name,
            total_bytes: 0,
            transferred_bytes: 0,
            status: TransferStatus::Pending,
            error_code: None,
            error_message: None,
            etag: None,
            created_at: now,
            updated_at: now,
        };
        self.db.upsert_transfer_task(&task)?;
        self.spawn_relay(runtime, params, task)
    }

    fn spawn_relay(
        &self,
        runtime: &tokio::runtime::Handle,
        params: RelayParams,
        task: TransferTask,
    ) -> CoreResult<TransferTask> {
        let control = Arc::new(TaskControl::default());
        self.register_control(&task.id, Arc::clone(&control))?;

        let ctx = TransferContext {
            db: Arc::clone(&self.db),
            control,
            rate_limiter: Arc::clone(&self.rate_limiter),
            tx: self.tx.clone(),
            task_id: task.id.clone(),
        };
        let http = if params.src_server.allow_insecure_tls {
            self.insecure_http_no_redirect.clone()
        } else {
            self.http_no_redirect.clone()
        };
        runtime.spawn(execute_relay_job(RelayJob {
            ctx,
            http,
            staging_dir: self.staging_dir.clone(),
            src_server_id: params.src_server.id,
            dst_server_id: params.dst_server.id,
            src_provider: params.src_provider,
            dst_provider: params.dst_provider,
            src_path: params.src_path,
            dst_path: params.dst_path,
            move_source: params.move_source,
            controls: Arc::clone(&self.controls),
            task_semaphore: Arc::clone(&self.task_semaphore),
            dir_updates: self.dir_updates.clone(),
        }));
        Ok(task)
    }

    /// Resumes a paused or failed transfer respecting its original direction.
    pub fn resume_task(
        &self,
        runtime: &tokio::runtime::Handle,
        server: &ServerConfig,
        provider: Arc<dyn StorageProvider>,
        task_id: &str,
    ) -> CoreResult<TransferTask> {
        {
            let map = self
                .controls
                .lock()
                .map_err(|_| CoreError::Database("control mutex poisoned".to_string()))?;
            if map.contains_key(task_id) {
                return Err(CoreError::Conflict(format!(
                    "transfer task {task_id} is already running"
                )));
            }
        }
        let mut task = self
            .db
            .get_transfer_task(task_id)?
            .ok_or_else(|| CoreError::NotFound(format!("transfer task {task_id}")))?;
        if !matches!(task.status, TransferStatus::Paused | TransferStatus::Failed) {
            return Err(CoreError::Conflict(format!(
                "transfer task {task_id} cannot be resumed from status {}",
                task.status.as_str()
            )));
        }
        let delete_source = self.db.get_transfer_delete_source(task_id).unwrap_or(false);
        match task.direction {
            TransferDirection::Download => {
                task.status = TransferStatus::Pending;
                task.error_code = None;
                task.error_message = None;
                task.updated_at = now_ms();
                if !self.db.update_transfer_task_if_exists(&task)? {
                    return Err(CoreError::NotFound(format!("transfer task {task_id}")));
                }
                self.spawn_download(runtime, server, provider, task, delete_source)
            }
            TransferDirection::Upload => {
                let meta = std::fs::metadata(&task.local_path).map_err(|e| {
                    CoreError::Io(format!(
                        "failed to stat local upload file {}: {e}",
                        task.local_path
                    ))
                })?;
                task.total_bytes = i64::try_from(meta.len()).unwrap_or(i64::MAX);
                task.transferred_bytes = 0;
                task.status = TransferStatus::Pending;
                task.error_code = None;
                task.error_message = None;
                task.updated_at = now_ms();
                if !self.db.update_transfer_task_if_exists(&task)? {
                    return Err(CoreError::NotFound(format!("transfer task {task_id}")));
                }
                self.spawn_upload(runtime, provider, task, delete_source)
            }
            TransferDirection::Relay => Err(CoreError::Unsupported(
                "re-submit cross-site relay from file browser".to_string(),
            )),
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
        self.enqueue_upload_with_options(runtime, server, provider, local_path, remote_path, false)
    }

    /// Queues a streaming upload that optionally deletes the local source file
    /// after verified remote upload completion (Local -> Remote Cut + Paste).
    pub fn enqueue_upload_with_options(
        &self,
        runtime: &tokio::runtime::Handle,
        server: &ServerConfig,
        provider: Arc<dyn StorageProvider>,
        local_path: String,
        remote_path: String,
        delete_source_on_complete: bool,
    ) -> CoreResult<TransferTask> {
        let meta = std::fs::metadata(&local_path).map_err(|e| {
            CoreError::Io(format!(
                "failed to stat local upload file {local_path}: {e}"
            ))
        })?;
        let total_bytes = i64::try_from(meta.len()).unwrap_or(i64::MAX);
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
            error_code: None,
            error_message: None,
            etag: None,
            created_at: now,
            updated_at: now,
        };
        self.db.upsert_transfer_task(&task)?;
        if delete_source_on_complete {
            let _ = self.db.set_transfer_delete_source(&task.id, true);
        }
        self.spawn_upload(runtime, provider, task, delete_source_on_complete)
    }

    fn spawn_upload(
        &self,
        runtime: &tokio::runtime::Handle,
        provider: Arc<dyn StorageProvider>,
        task: TransferTask,
        delete_source_on_complete: bool,
    ) -> CoreResult<TransferTask> {
        let control = Arc::new(TaskControl::default());
        self.register_control(&task.id, Arc::clone(&control))?;

        let ctx = TransferContext {
            db: Arc::clone(&self.db),
            control,
            rate_limiter: Arc::clone(&self.rate_limiter),
            tx: self.tx.clone(),
            task_id: task.id.clone(),
        };
        runtime.spawn(execute_upload_job(UploadJob {
            ctx,
            provider,
            server_id: task.server_id.clone(),
            local_path: task.local_path.clone(),
            remote_path: task.remote_path.clone(),
            total_bytes: task.total_bytes,
            delete_source_on_complete,
            controls: Arc::clone(&self.controls),
            task_semaphore: Arc::clone(&self.task_semaphore),
            dir_updates: self.dir_updates.clone(),
        }));
        Ok(task)
    }

    fn spawn_download(
        &self,
        runtime: &tokio::runtime::Handle,
        server: &ServerConfig,
        provider: Arc<dyn StorageProvider>,
        task: TransferTask,
        delete_source_on_complete: bool,
    ) -> CoreResult<TransferTask> {
        let control = Arc::new(TaskControl::default());
        self.register_control(&task.id, Arc::clone(&control))?;

        let ctx = TransferContext {
            db: Arc::clone(&self.db),
            control,
            rate_limiter: Arc::clone(&self.rate_limiter),
            tx: self.tx.clone(),
            task_id: task.id.clone(),
        };
        let http = if server.allow_insecure_tls {
            self.insecure_http_no_redirect.clone()
        } else {
            self.http_no_redirect.clone()
        };
        runtime.spawn(execute_download_job(DownloadJob {
            ctx,
            http,
            config: self.config.clone(),
            provider,
            server_id: server.id.clone(),
            remote_path: task.remote_path.clone(),
            local_path: task.local_path.clone(),
            max_concurrency: server.max_concurrency.max(1),
            delete_source_on_complete,
            controls: Arc::clone(&self.controls),
            task_semaphore: Arc::clone(&self.task_semaphore),
            dir_updates: self.dir_updates.clone(),
        }));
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
                ctrl.request_pause();
                Ok(())
            }
            None => {
                if let Some(task) = self.db.get_transfer_task(task_id)? {
                    if !task.status.is_terminal() {
                        self.db.update_transfer_status(
                            task_id,
                            TransferStatus::Paused,
                            None,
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
                ctrl.request_cancel();
                Ok(())
            }
            None => {
                if let Some(task) = self.db.get_transfer_task(task_id)? {
                    cleanup_part_file_if_download(&task);
                    if !task.status.is_terminal() {
                        self.db.update_transfer_status(
                            task_id,
                            TransferStatus::Cancelled,
                            None,
                            None,
                            now_ms(),
                        )?;
                        let _ = self.tx.send(TransferProgressEvent {
                            task_id: task.id,
                            transferred_bytes: task.transferred_bytes,
                            total_bytes: task.total_bytes,
                            speed_bytes_per_sec: 0,
                            status: TransferStatus::Cancelled,
                            error_code: None,
                            error_message: None,
                        });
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
        if map.contains_key(task_id) {
            return Err(CoreError::Conflict(format!(
                "transfer task {task_id} already has an active worker"
            )));
        }
        map.insert(task_id.to_string(), control);
        Ok(())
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
        .ok()
        .and_then(|d| i64::try_from(d.as_millis()).ok())
        .unwrap_or(0)
}
