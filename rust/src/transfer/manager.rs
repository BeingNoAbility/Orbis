//! Transfer queue orchestrator: coordinates task persistence, pause/resume/cancel
//! controls, shared global rate limiting, and progress broadcasts.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use tokio::sync::{broadcast, Semaphore};

use crate::db::Database;
use crate::error::{CoreError, CoreResult};
use crate::models::{
    file_name_of, parent_virtual_path, DirUpdatedEvent, ServerConfig, TransferDirection,
    TransferProgressEvent, TransferStatus, TransferTask,
};
use crate::proxy::build_proxy_client;
use crate::storage::provider::StorageProvider;
use crate::storage::HttpClients;
use crate::transfer::aimd::TaskControl;
use crate::transfer::downloader::run_download;
use crate::transfer::limiter::SharedRateLimiter;
use crate::transfer::relay::run_streaming_relay;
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
    task_semaphore: Arc<Semaphore>,
    controls: Arc<Mutex<HashMap<String, Arc<TaskControl>>>>,
    rate_limiter: Arc<SharedRateLimiter>,
    tx: broadcast::Sender<TransferProgressEvent>,
    dir_updates: Option<broadcast::Sender<DirUpdatedEvent>>,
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
            task_semaphore: Arc::new(Semaphore::new(permits)),
            controls: Arc::new(Mutex::new(HashMap::new())),
            rate_limiter: Arc::new(SharedRateLimiter::new()),
            tx,
            dir_updates: None,
        }
    }

    /// Builds a manager with custom chunking / timeout / backoff settings (used by tests).
    pub fn with_config(db: Arc<Database>, _http: reqwest::Client, config: TransferConfig) -> Self {
        let (tx, _rx) = broadcast::channel(256);
        let permits = config.max_concurrent_tasks.max(1);
        Self {
            db,
            http_no_redirect: build_proxy_client(false),
            insecure_http_no_redirect: build_proxy_client(true),
            config,
            task_semaphore: Arc::new(Semaphore::new(permits)),
            controls: Arc::new(Mutex::new(HashMap::new())),
            rate_limiter: Arc::new(SharedRateLimiter::new()),
            tx,
            dir_updates: None,
        }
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
            .map(|map| map.contains_key(task_id))
            .unwrap_or(false);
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
    #[allow(clippy::too_many_arguments)]
    pub fn enqueue_relay(
        &self,
        runtime: &tokio::runtime::Handle,
        src_server: &ServerConfig,
        dst_server: &ServerConfig,
        src_provider: Arc<dyn StorageProvider>,
        dst_provider: Arc<dyn StorageProvider>,
        src_path: String,
        dst_path: String,
        move_source: bool,
    ) -> CoreResult<TransferTask> {
        let now = now_ms();
        let file_name = file_name_of(&dst_path);
        let encoded_src = format!("relay://{}|{}", src_server.id, src_path);
        let task = TransferTask {
            id: uuid::Uuid::new_v4().to_string(),
            server_id: dst_server.id.clone(),
            direction: TransferDirection::Relay,
            remote_path: dst_path,
            local_path: encoded_src,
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
        self.spawn_relay(
            runtime,
            src_server,
            dst_server,
            src_provider,
            dst_provider,
            src_path,
            task,
            move_source,
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn spawn_relay(
        &self,
        runtime: &tokio::runtime::Handle,
        src_server: &ServerConfig,
        dst_server: &ServerConfig,
        src_provider: Arc<dyn StorageProvider>,
        dst_provider: Arc<dyn StorageProvider>,
        src_path: String,
        task: TransferTask,
        move_source: bool,
    ) -> CoreResult<TransferTask> {
        let control = Arc::new(TaskControl::default());
        self.register_control(&task.id, Arc::clone(&control))?;

        let db = Arc::clone(&self.db);
        let http = if src_server.allow_insecure_tls {
            self.insecure_http_no_redirect.clone()
        } else {
            self.http_no_redirect.clone()
        };
        let controls = Arc::clone(&self.controls);
        let rate_limiter = Arc::clone(&self.rate_limiter);
        let task_semaphore = Arc::clone(&self.task_semaphore);
        let tx = self.tx.clone();
        let dir_updates = self.dir_updates.clone();
        let src_server_id = src_server.id.clone();
        let dst_server_id = dst_server.id.clone();
        let task_id = task.id.clone();
        let dst_path = task.remote_path.clone();

        runtime.spawn(async move {
            let permit = acquire_task_permit(&task_semaphore, &control).await;
            let outcome = match permit {
                Some(_permit) => {
                    run_streaming_relay(
                        &db,
                        &http,
                        &src_server_id,
                        src_provider,
                        dst_provider,
                        &task_id,
                        &src_path,
                        &dst_path,
                        move_source,
                        &control,
                        &rate_limiter,
                        &tx,
                    )
                    .await
                }
                None => Err(CoreError::Cancelled),
            };

            if let Ok(mut map) = controls.lock() {
                map.remove(&task_id);
            }

            let (status, message, final_counts) = match outcome {
                Ok(counts) => (TransferStatus::Completed, None, Some(counts)),
                Err(CoreError::Cancelled) if control.is_cancelled() => {
                    (TransferStatus::Cancelled, None, None)
                }
                Err(CoreError::Cancelled) if control.is_paused() => {
                    (TransferStatus::Paused, None, None)
                }
                Err(CoreError::Cancelled) => (TransferStatus::Cancelled, None, None),
                Err(err) => (TransferStatus::Failed, Some(err.to_ffi_string()), None),
            };
            let (transferred, total) = match final_counts {
                Some(pair) => pair,
                None => {
                    let snapshot = db.get_transfer_task(&task_id).ok().flatten();
                    (
                        snapshot.as_ref().map(|t| t.transferred_bytes).unwrap_or(0),
                        snapshot.as_ref().map(|t| t.total_bytes).unwrap_or(0),
                    )
                }
            };
            let completed_at = now_ms();
            let _ = db.update_transfer_progress(
                &task_id,
                transferred,
                total,
                status,
                message.as_deref(),
                completed_at,
            );
            if status == TransferStatus::Completed {
                let dst_parent = parent_virtual_path(&dst_path);
                let _ = db.invalidate_dir_cache(&dst_server_id, Some(&dst_parent));
                if let Some(ref du) = dir_updates {
                    let _ = du.send(DirUpdatedEvent {
                        server_id: dst_server_id,
                        path: dst_parent,
                        total: -1,
                        updated_at: completed_at,
                    });
                    if move_source {
                        let src_parent = parent_virtual_path(&src_path);
                        let _ = db.invalidate_dir_cache(&src_server_id, Some(&src_parent));
                        let _ = du.send(DirUpdatedEvent {
                            server_id: src_server_id,
                            path: src_parent,
                            total: -1,
                            updated_at: completed_at,
                        });
                    }
                }
            }
            let _ = tx.send(TransferProgressEvent {
                task_id: task_id.clone(),
                transferred_bytes: transferred,
                total_bytes: total,
                speed_bytes_per_sec: 0,
                status,
                error_message: message,
            });
        });

        Ok(task)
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
                task.total_bytes = meta.len() as i64;
                task.transferred_bytes = 0;
                task.status = TransferStatus::Pending;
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

        let db = Arc::clone(&self.db);
        let controls = Arc::clone(&self.controls);
        let rate_limiter = Arc::clone(&self.rate_limiter);
        let task_semaphore = Arc::clone(&self.task_semaphore);
        let tx = self.tx.clone();
        let dir_updates = self.dir_updates.clone();
        let server_id = task.server_id.clone();
        let task_id = task.id.clone();
        let local_path = task.local_path.clone();
        let remote_path = task.remote_path.clone();
        let total_bytes = task.total_bytes;

        runtime.spawn(async move {
            let permit = acquire_task_permit(&task_semaphore, &control).await;
            let outcome = match permit {
                Some(_permit) => {
                    run_streaming_upload(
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
                    .await
                }
                None => Err(CoreError::Cancelled),
            };

            if let Ok(mut map) = controls.lock() {
                map.remove(&task_id);
            }

            let (status, message, final_counts) = match outcome {
                Ok(counts) => (TransferStatus::Completed, None, Some(counts)),
                Err(CoreError::Cancelled) if control.is_cancelled() => {
                    (TransferStatus::Cancelled, None, None)
                }
                Err(CoreError::Cancelled) if control.is_paused() => {
                    (TransferStatus::Paused, None, None)
                }
                Err(CoreError::Cancelled) => (TransferStatus::Cancelled, None, None),
                Err(err) => (TransferStatus::Failed, Some(err.to_ffi_string()), None),
            };
            let transferred = match final_counts {
                Some((t, _)) => t,
                None => db
                    .get_transfer_task(&task_id)
                    .ok()
                    .flatten()
                    .map(|t| t.transferred_bytes)
                    .unwrap_or(0),
            };
            let completed_at = now_ms();
            let _ = db.update_transfer_progress(
                &task_id,
                transferred,
                total_bytes,
                status,
                message.as_deref(),
                completed_at,
            );
            if status == TransferStatus::Completed {
                if delete_source_on_complete {
                    let _ = tokio::fs::remove_file(&local_path).await;
                }
                let parent = parent_virtual_path(&remote_path);
                let _ = db.invalidate_dir_cache(&server_id, Some(&parent));
                if let Some(ref du) = dir_updates {
                    let _ = du.send(DirUpdatedEvent {
                        server_id: server_id.clone(),
                        path: parent,
                        total: -1,
                        updated_at: completed_at,
                    });
                }
            }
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
        delete_source_on_complete: bool,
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
        let dir_updates = self.dir_updates.clone();
        let controls = Arc::clone(&self.controls);
        let rate_limiter = Arc::clone(&self.rate_limiter);
        let task_semaphore = Arc::clone(&self.task_semaphore);
        let task_id = task.id.clone();
        let remote_path = task.remote_path.clone();
        let local_path = task.local_path.clone();
        let max_concurrency = server.max_concurrency.max(1);

        runtime.spawn(async move {
            let permit = acquire_task_permit(&task_semaphore, &control).await;
            let outcome = match permit {
                Some(_permit) => {
                    run_download(
                        &db,
                        &http,
                        &config,
                        Arc::clone(&provider),
                        &server_id,
                        &task_id,
                        &remote_path,
                        &local_path,
                        max_concurrency,
                        &control,
                        &rate_limiter,
                        &tx,
                    )
                    .await
                }
                None => Err(CoreError::Cancelled),
            };

            if let Ok(mut map) = controls.lock() {
                map.remove(&task_id);
            }

            let (status, message, final_counts) = match outcome {
                Ok(counts) => (TransferStatus::Completed, None, Some(counts)),
                Err(CoreError::Cancelled) if control.is_cancelled() => {
                    (TransferStatus::Cancelled, None, None)
                }
                Err(CoreError::Cancelled) if control.is_paused() => {
                    (TransferStatus::Paused, None, None)
                }
                Err(CoreError::Cancelled) => (TransferStatus::Cancelled, None, None),
                Err(err) => (TransferStatus::Failed, Some(err.to_ffi_string()), None),
            };
            if status == TransferStatus::Completed && delete_source_on_complete {
                let parent = parent_virtual_path(&remote_path);
                let name = file_name_of(&remote_path);
                let _ = provider.delete(&parent, &[name]).await;
                let _ = db.invalidate_dir_cache(&server_id, Some(&parent));
                if let Some(ref du) = dir_updates {
                    let _ = du.send(DirUpdatedEvent {
                        server_id: server_id.clone(),
                        path: parent,
                        total: -1,
                        updated_at: now_ms(),
                    });
                }
            }
            if status == TransferStatus::Completed {
                if let Some(ref du) = dir_updates {
                    let local_parent =
                        parent_virtual_path(&crate::storage::local::fs_path_to_local_virtual(
                            std::path::Path::new(&local_path),
                        ));
                    let _ = du.send(DirUpdatedEvent {
                        server_id: crate::models::LOCAL_SERVER_ID.to_string(),
                        path: local_parent,
                        total: -1,
                        updated_at: now_ms(),
                    });
                }
            }
            let (transferred, total) = match final_counts {
                Some(pair) => pair,
                None => {
                    let snapshot = db.get_transfer_task(&task_id).ok().flatten();
                    (
                        snapshot.as_ref().map(|t| t.transferred_bytes).unwrap_or(0),
                        snapshot.as_ref().map(|t| t.total_bytes).unwrap_or(0),
                    )
                }
            };
            let _ = db.update_transfer_progress(
                &task_id,
                transferred,
                total,
                status,
                message.as_deref(),
                now_ms(),
            );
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
                            now_ms(),
                        )?;
                        let _ = self.tx.send(TransferProgressEvent {
                            task_id: task.id,
                            transferred_bytes: task.transferred_bytes,
                            total_bytes: task.total_bytes,
                            speed_bytes_per_sec: 0,
                            status: TransferStatus::Cancelled,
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

fn cleanup_part_file_if_download(task: &TransferTask) {
    if task.direction == TransferDirection::Download && !task.local_path.is_empty() {
        let part = part_path_for(&task.local_path);
        let _ = std::fs::remove_file(part);
    }
}

/// Acquires one global concurrency slot while aborting immediately if paused or cancelled.
async fn acquire_task_permit(
    semaphore: &Arc<Semaphore>,
    control: &TaskControl,
) -> Option<tokio::sync::OwnedSemaphorePermit> {
    if control.is_stopped() {
        return None;
    }
    tokio::select! {
        biased;
        _ = control.stopped() => None,
        permit = Arc::clone(semaphore).acquire_owned() => permit.ok(),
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
