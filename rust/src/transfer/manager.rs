//! High-throughput transfer engine with concurrent Range chunking, AIMD 429 backoff,
//! ETag-verified resumable checkpoints, non-blocking disk I/O (`spawn_blocking`),
//! pause/resume, token-bucket speed limiting, and zero-copy streaming uploads.

use std::collections::HashMap;
use std::fs::OpenOptions;
use std::sync::atomic::{AtomicBool, AtomicI64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use bytes::Bytes;
use futures_util::StreamExt;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::sync::{broadcast, Mutex as AsyncMutex, Notify, RwLock};

use crate::db::repository::TransferChunkRow;
use crate::db::Database;
use crate::error::{CoreError, CoreResult};
use crate::models::{
    file_name_of, infer_file_type, ResolvedStream, ServerConfig, TransferDirection,
    TransferProgressEvent, TransferStatus, TransferTask,
};
use crate::storage::provider::StorageProvider;
use crate::transfer::planner::plan_chunks;

/// Milliseconds between two progress flushes to SQLite / Dart.
const PROGRESS_INTERVAL_MS: u128 = 250;

/// Streaming upload read buffer size (64 KiB — keeps RAM flat even for 50 GiB uploads).
const UPLOAD_CHUNK_BYTES: usize = 64 * 1024;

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

/// Distinguishes user pause (keep `.part` + SQLite chunks) from cancel (delete `.part`).
#[derive(Debug, Default)]
struct TaskControl {
    cancel: AtomicBool,
    pause: AtomicBool,
}

impl TaskControl {
    fn is_cancelled(&self) -> bool {
        self.cancel.load(Ordering::SeqCst)
    }

    fn is_paused(&self) -> bool {
        self.pause.load(Ordering::SeqCst)
    }

    fn is_stopped(&self) -> bool {
        self.is_cancelled() || self.is_paused()
    }
}

/// Additive-Increase / Multiplicative-Decrease concurrency limiter for 429 protection.
struct AimdController {
    max_concurrency: usize,
    current_limit: AtomicUsize,
    active: AtomicUsize,
    consecutive_ok: AtomicUsize,
    notify: Notify,
}

impl AimdController {
    fn new(max_concurrency: usize) -> Self {
        let cap = max_concurrency.clamp(1, 16);
        Self {
            max_concurrency: cap,
            current_limit: AtomicUsize::new(cap),
            active: AtomicUsize::new(0),
            consecutive_ok: AtomicUsize::new(0),
            notify: Notify::new(),
        }
    }

    async fn acquire(self: &Arc<Self>, control: &TaskControl) -> CoreResult<AimdPermit> {
        loop {
            if control.is_cancelled() || control.is_paused() {
                return Err(CoreError::Cancelled);
            }
            let limit = self.current_limit.load(Ordering::SeqCst).max(1);
            let cur = self.active.load(Ordering::SeqCst);
            if cur < limit {
                if self
                    .active
                    .compare_exchange(cur, cur + 1, Ordering::SeqCst, Ordering::SeqCst)
                    .is_ok()
                {
                    return Ok(AimdPermit {
                        controller: Arc::clone(self),
                    });
                }
                continue;
            }
            tokio::select! {
                _ = self.notify.notified() => {}
                _ = tokio::time::sleep(Duration::from_millis(50)) => {}
            }
        }
    }

    fn on_rate_limited(&self) {
        self.consecutive_ok.store(0, Ordering::SeqCst);
        let mut cur = self.current_limit.load(Ordering::SeqCst);
        loop {
            let next = (cur / 2).max(1);
            match self
                .current_limit
                .compare_exchange(cur, next, Ordering::SeqCst, Ordering::SeqCst)
            {
                Ok(_) => break,
                Err(actual) => cur = actual,
            }
        }
    }

    fn on_success(&self) {
        let ok = self.consecutive_ok.fetch_add(1, Ordering::SeqCst) + 1;
        if ok >= 2 {
            self.consecutive_ok.store(0, Ordering::SeqCst);
            let mut cur = self.current_limit.load(Ordering::SeqCst);
            while cur < self.max_concurrency {
                match self.current_limit.compare_exchange(
                    cur,
                    cur + 1,
                    Ordering::SeqCst,
                    Ordering::SeqCst,
                ) {
                    Ok(_) => {
                        self.notify.notify_one();
                        break;
                    }
                    Err(actual) => cur = actual,
                }
            }
        }
    }
}

struct AimdPermit {
    controller: Arc<AimdController>,
}

impl Drop for AimdPermit {
    fn drop(&mut self) {
        self.controller.active.fetch_sub(1, Ordering::SeqCst);
        self.controller.notify.notify_one();
    }
}

/// Shared stream resolution state with singleflight refresh on 401/403/410 expiry.
struct SharedStreamState {
    provider: Arc<dyn StorageProvider>,
    remote_path: String,
    stream: RwLock<(ResolvedStream, u64)>,
    refresh_lock: AsyncMutex<()>,
}

impl SharedStreamState {
    fn new(
        provider: Arc<dyn StorageProvider>,
        remote_path: String,
        initial: ResolvedStream,
    ) -> Self {
        Self {
            provider,
            remote_path,
            stream: RwLock::new((initial, 1)),
            refresh_lock: AsyncMutex::new(()),
        }
    }

    async fn current(&self) -> (ResolvedStream, u64) {
        self.stream.read().await.clone()
    }

    async fn refresh_if_stale(&self, failed_epoch: u64) -> CoreResult<(ResolvedStream, u64)> {
        let _guard = self.refresh_lock.lock().await;
        {
            let current = self.stream.read().await;
            if current.1 != failed_epoch {
                return Ok(current.clone());
            }
        }
        let fresh = self
            .provider
            .resolve_stream(&self.remote_path, None)
            .await?;
        let mut guard = self.stream.write().await;
        let next_epoch = guard.1.wrapping_add(1);
        *guard = (fresh.clone(), next_epoch);
        Ok((fresh, next_epoch))
    }
}

/// Owns the transfer queue, pause/cancel controls, global speed limiter, and progress broadcast.
pub struct TransferManager {
    db: Arc<Database>,
    http: reqwest::Client,
    config: TransferConfig,
    controls: Arc<Mutex<HashMap<String, Arc<TaskControl>>>>,
    speed_limit_bps: Arc<AtomicI64>,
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
    pub fn with_config(db: Arc<Database>, http: reqwest::Client, config: TransferConfig) -> Self {
        let (tx, _rx) = broadcast::channel(256);
        Self {
            db,
            http,
            config,
            controls: Arc::new(Mutex::new(HashMap::new())),
            speed_limit_bps: Arc::new(AtomicI64::new(0)),
            tx,
        }
    }

    /// Configures a global transfer speed cap in bytes/second (`<= 0` disables throttling).
    pub fn set_speed_limit_bytes_per_sec(&self, bytes_per_sec: i64) {
        self.speed_limit_bps
            .store(bytes_per_sec.max(0), Ordering::SeqCst);
    }

    /// Reads the active global speed limit in bytes/second (`0` = unlimited).
    pub fn speed_limit_bytes_per_sec(&self) -> i64 {
        self.speed_limit_bps.load(Ordering::SeqCst)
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

    /// Resumes an existing download task by `task_id` using its persisted ETag and chunk checkpoints.
    pub fn resume_download(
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
        task.status = TransferStatus::Pending;
        task.error_message = None;
        task.updated_at = now_ms();
        self.db.upsert_transfer_task(&task)?;
        self.spawn_download(runtime, server, provider, task)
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
            remote_path: remote_path.clone(),
            local_path: local_path.clone(),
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

        let control = Arc::new(TaskControl::default());
        self.register_control(&task.id, Arc::clone(&control))?;

        let db = Arc::clone(&self.db);
        let controls = Arc::clone(&self.controls);
        let speed_limit_bps = Arc::clone(&self.speed_limit_bps);
        let tx = self.tx.clone();
        let task_id = task.id.clone();

        runtime.spawn(async move {
            let outcome = run_streaming_upload(
                &db,
                provider,
                &task_id,
                &local_path,
                &remote_path,
                total_bytes,
                &control,
                &speed_limit_bps,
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
            reqwest::Client::builder()
                .danger_accept_invalid_certs(true)
                .connect_timeout(Duration::from_secs(15))
                .build()
                .unwrap_or_else(|_| self.http.clone())
        } else {
            self.http.clone()
        };
        let server_id = server.id.clone();
        let config = self.config.clone();
        let tx = self.tx.clone();
        let controls = Arc::clone(&self.controls);
        let speed_limit_bps = Arc::clone(&self.speed_limit_bps);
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
                &speed_limit_bps,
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

/// Zero-copy streaming upload: reads 64 KiB chunks from disk directly into the HTTP request body.
#[allow(clippy::too_many_arguments)]
async fn run_streaming_upload(
    db: &Arc<Database>,
    provider: Arc<dyn StorageProvider>,
    task_id: &str,
    local_path: &str,
    remote_path: &str,
    total_bytes: i64,
    control: &Arc<TaskControl>,
    speed_limit_bps: &Arc<AtomicI64>,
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
    let speed_stream = Arc::clone(speed_limit_bps);
    let tx_stream = tx.clone();
    let tid = task_id.to_string();

    let stream = futures_util::stream::try_unfold(
        (file, 0i64, Instant::now(), 0i64),
        move |(mut f, mut sent, mut last_flush, mut last_bytes)| {
            let db_c = Arc::clone(&db_stream);
            let ctrl_c = Arc::clone(&control_stream);
            let spd_c = Arc::clone(&speed_stream);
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
                throttle_bytes(&spd_c, n).await;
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

async fn throttle_bytes(speed_limit_bps: &AtomicI64, chunk_len: usize) {
    let limit = speed_limit_bps.load(Ordering::Relaxed);
    if limit > 0 && chunk_len > 0 {
        let secs = (chunk_len as f64) / (limit as f64);
        if secs > 0.001 {
            tokio::time::sleep(Duration::from_secs_f64(secs.min(2.0))).await;
        }
    }
}

struct UpstreamProbe {
    content_length: Option<i64>,
    accept_ranges: bool,
    etag: Option<String>,
}

async fn probe_upstream(http: &reqwest::Client, resolved: &ResolvedStream) -> UpstreamProbe {
    let mut req = http.head(&resolved.url);
    for h in &resolved.headers {
        req = req.header(h.name.as_str(), h.value.as_str());
    }
    match req.send().await {
        Ok(resp) if resp.status().is_success() => {
            let content_length = resp
                .headers()
                .get(reqwest::header::CONTENT_LENGTH)
                .and_then(|v| v.to_str().ok())
                .and_then(|v| v.trim().parse::<i64>().ok())
                .or(resolved.content_length);
            let accept_ranges = resp
                .headers()
                .get(reqwest::header::ACCEPT_RANGES)
                .and_then(|v| v.to_str().ok())
                .map(|v| v.to_ascii_lowercase().contains("bytes"))
                .unwrap_or(false);
            let etag = resp
                .headers()
                .get(reqwest::header::ETAG)
                .or_else(|| resp.headers().get(reqwest::header::LAST_MODIFIED))
                .and_then(|v| v.to_str().ok())
                .map(|v| v.to_string());
            UpstreamProbe {
                content_length,
                accept_ranges,
                etag,
            }
        }
        _ => UpstreamProbe {
            content_length: resolved.content_length,
            accept_ranges: false,
            etag: None,
        },
    }
}

#[allow(clippy::too_many_arguments)]
async fn run_download(
    db: &Arc<Database>,
    http: &reqwest::Client,
    config: &TransferConfig,
    provider: Arc<dyn StorageProvider>,
    server_id: &str,
    task_id: &str,
    remote_path: &str,
    local_path: &str,
    max_concurrency: i32,
    control: &Arc<TaskControl>,
    speed_limit_bps: &Arc<AtomicI64>,
    tx: &broadcast::Sender<TransferProgressEvent>,
) -> CoreResult<()> {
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
        .get_folder_password_for_path(server_id, remote_path)
        .ok()
        .flatten();
    let resolved = provider
        .resolve_stream(remote_path, folder_password.as_deref())
        .await?;
    let local = std::path::Path::new(local_path);
    if let Some(parent) = local.parent() {
        if !parent.as_os_str().is_empty() {
            tokio::fs::create_dir_all(parent).await.map_err(|e| {
                CoreError::Io(format!("failed to create {}: {e}", parent.display()))
            })?;
        }
    }

    if !(resolved.url.starts_with("http://") || resolved.url.starts_with("https://")) {
        return download_direct_range_stream(
            db,
            provider,
            resolved.content_length.unwrap_or(0),
            task_id,
            remote_path,
            local_path,
            control,
            speed_limit_bps,
            tx,
        )
        .await;
    }

    let probe = probe_upstream(http, &resolved).await;
    let total_bytes = probe.content_length.unwrap_or(0);
    let can_chunk =
        probe.accept_ranges && total_bytes > config.min_chunk_size && max_concurrency > 1;

    if can_chunk {
        download_chunked(
            db,
            http,
            config,
            provider,
            resolved,
            total_bytes,
            probe.etag,
            task_id,
            remote_path,
            local_path,
            max_concurrency,
            control,
            speed_limit_bps,
            tx,
        )
        .await
    } else {
        download_single_stream(
            db,
            http,
            config,
            resolved,
            task_id,
            remote_path,
            local_path,
            control,
            speed_limit_bps,
            tx,
        )
        .await
    }
}

#[allow(clippy::too_many_arguments)]
async fn download_chunked(
    db: &Arc<Database>,
    http: &reqwest::Client,
    config: &TransferConfig,
    provider: Arc<dyn StorageProvider>,
    initial_stream: ResolvedStream,
    total_bytes: i64,
    upstream_etag: Option<String>,
    task_id: &str,
    remote_path: &str,
    local_path: &str,
    max_concurrency: i32,
    control: &Arc<TaskControl>,
    speed_limit_bps: &Arc<AtomicI64>,
    tx: &broadcast::Sender<TransferProgressEvent>,
) -> CoreResult<()> {
    let part_path = part_path_for(local_path);
    let existing_task = db.get_transfer_task(task_id)?;
    let existing_chunks = db.list_transfer_chunks_with_progress(task_id)?;

    let part_exists_with_size = tokio::fs::metadata(&part_path)
        .await
        .map(|m| m.len() == total_bytes as u64)
        .unwrap_or(false);
    let etag_matches = match (
        &existing_task.as_ref().and_then(|t| t.etag.clone()),
        &upstream_etag,
    ) {
        (Some(old), Some(cur)) => old == cur,
        (None, None) => true,
        _ => false,
    };
    let size_matches = existing_task
        .as_ref()
        .map(|t| t.total_bytes == total_bytes)
        .unwrap_or(false);

    let chunks: Vec<TransferChunkRow> =
        if part_exists_with_size && etag_matches && size_matches && !existing_chunks.is_empty() {
            existing_chunks
        } else {
            let part_clone = part_path.clone();
            tokio::task::spawn_blocking(move || -> CoreResult<()> {
                let file = OpenOptions::new()
                    .create(true)
                    .write(true)
                    .truncate(true)
                    .open(&part_clone)
                    .map_err(|e| CoreError::Io(format!("failed to create {part_clone}: {e}")))?;
                file.set_len(total_bytes as u64).map_err(|e| {
                    CoreError::Io(format!("failed to preallocate {part_clone}: {e}"))
                })?;
                Ok(())
            })
            .await
            .map_err(|e| CoreError::Io(format!("preallocate task panicked: {e}")))??;

            let planned = plan_chunks(total_bytes, config.min_chunk_size, max_concurrency);
            let tuples: Vec<(i32, i64, i64)> =
                planned.iter().map(|c| (c.index, c.start, c.end)).collect();
            db.save_transfer_chunks(task_id, &tuples)?;
            planned
                .into_iter()
                .map(|c| TransferChunkRow {
                    chunk_index: c.index,
                    start_byte: c.start,
                    end_byte: c.end,
                    downloaded_bytes: 0,
                    completed: false,
                })
                .collect()
        };

    let already_downloaded: i64 = chunks
        .iter()
        .map(|c| {
            if c.completed {
                c.end_byte - c.start_byte + 1
            } else {
                c.downloaded_bytes
            }
        })
        .sum();

    if let Some(mut task) = existing_task {
        task.total_bytes = total_bytes;
        task.transferred_bytes = already_downloaded;
        task.status = TransferStatus::Running;
        task.etag = upstream_etag;
        task.updated_at = now_ms();
        db.upsert_transfer_task(&task)?;
    }

    let file = Arc::new(
        OpenOptions::new()
            .read(true)
            .write(true)
            .open(&part_path)
            .map_err(|e| CoreError::Io(format!("failed to open {part_path}: {e}")))?,
    );

    let shared_stream = Arc::new(SharedStreamState::new(
        provider,
        remote_path.to_string(),
        initial_stream,
    ));
    let aimd = Arc::new(AimdController::new(max_concurrency as usize));
    let transferred_total = Arc::new(AtomicI64::new(already_downloaded));
    let progress_gate = Arc::new(Mutex::new((Instant::now(), already_downloaded)));

    let mut handles = Vec::new();
    for chunk in chunks {
        if chunk.completed {
            continue;
        }
        let db = Arc::clone(db);
        let http = http.clone();
        let config = config.clone();
        let file = Arc::clone(&file);
        let shared_stream = Arc::clone(&shared_stream);
        let aimd = Arc::clone(&aimd);
        let transferred_total = Arc::clone(&transferred_total);
        let progress_gate = Arc::clone(&progress_gate);
        let control = Arc::clone(control);
        let speed_limit_bps = Arc::clone(speed_limit_bps);
        let tx = tx.clone();
        let task_id = task_id.to_string();

        handles.push(tokio::spawn(async move {
            download_single_chunk(
                &db,
                &http,
                &config,
                &file,
                &shared_stream,
                &aimd,
                &transferred_total,
                &progress_gate,
                &control,
                &speed_limit_bps,
                &tx,
                &task_id,
                total_bytes,
                chunk,
            )
            .await
        }));
    }

    let mut first_err: Option<CoreError> = None;
    for handle in handles {
        match handle.await {
            Ok(Ok(())) => {}
            Ok(Err(err)) => {
                if first_err.is_none() {
                    first_err = Some(err);
                }
            }
            Err(join_err) => {
                if first_err.is_none() {
                    first_err = Some(CoreError::Io(format!("chunk worker panicked: {join_err}")));
                }
            }
        }
    }

    if let Some(err) = first_err {
        drop(file);
        if control.is_cancelled() {
            let _ = tokio::fs::remove_file(&part_path).await;
            return Err(CoreError::Cancelled);
        }
        if control.is_paused() {
            // Keep `.part` and SQLite chunk checkpoints intact for seamless resume!
            return Err(CoreError::Cancelled);
        }
        return Err(err);
    }

    if control.is_cancelled() {
        drop(file);
        let _ = tokio::fs::remove_file(&part_path).await;
        return Err(CoreError::Cancelled);
    }
    if control.is_paused() {
        drop(file);
        return Err(CoreError::Cancelled);
    }

    let file_to_sync = Arc::clone(&file);
    let part_label = part_path.clone();
    tokio::task::spawn_blocking(move || {
        file_to_sync
            .sync_data()
            .map_err(|e| CoreError::Io(format!("failed to sync {part_label}: {e}")))
    })
    .await
    .map_err(|e| CoreError::Io(format!("sync task panicked: {e}")))??;
    drop(file);

    tokio::fs::rename(&part_path, local_path)
        .await
        .map_err(|e| CoreError::Io(format!("failed to finalize {local_path}: {e}")))?;

    let final_bytes = transferred_total.load(Ordering::SeqCst).max(total_bytes);
    db.update_transfer_progress(
        task_id,
        final_bytes,
        total_bytes,
        TransferStatus::Completed,
        None,
        now_ms(),
    )?;
    let _ = tx.send(TransferProgressEvent {
        task_id: task_id.to_string(),
        transferred_bytes: final_bytes,
        total_bytes,
        speed_bytes_per_sec: 0,
        status: TransferStatus::Completed,
        error_message: None,
    });
    Ok(())
}

#[allow(clippy::too_many_arguments)]
async fn download_single_chunk(
    db: &Arc<Database>,
    http: &reqwest::Client,
    config: &TransferConfig,
    file: &Arc<std::fs::File>,
    shared_stream: &Arc<SharedStreamState>,
    aimd: &Arc<AimdController>,
    transferred_total: &Arc<AtomicI64>,
    progress_gate: &Arc<Mutex<(Instant, i64)>>,
    control: &Arc<TaskControl>,
    speed_limit_bps: &Arc<AtomicI64>,
    tx: &broadcast::Sender<TransferProgressEvent>,
    task_id: &str,
    total_bytes: i64,
    chunk: TransferChunkRow,
) -> CoreResult<()> {
    let expected_len = chunk.end_byte - chunk.start_byte + 1;
    let mut chunk_downloaded = chunk.downloaded_bytes.clamp(0, expected_len);
    let mut attempt = 0usize;

    while chunk_downloaded < expected_len {
        if control.is_stopped() {
            return Err(CoreError::Cancelled);
        }

        let _permit = aimd.acquire(control).await?;
        let (resolved, epoch) = shared_stream.current().await;
        let range_start = chunk.start_byte + chunk_downloaded;
        let range_end = chunk.end_byte;

        let mut req = http.get(&resolved.url).header(
            reqwest::header::RANGE,
            format!("bytes={range_start}-{range_end}"),
        );
        for h in &resolved.headers {
            req = req.header(h.name.as_str(), h.value.as_str());
        }

        let resp = match tokio::time::timeout(config.stall_timeout, req.send()).await {
            Ok(Ok(r)) => r,
            Ok(Err(e)) => {
                attempt += 1;
                if attempt > config.max_chunk_retries {
                    return Err(CoreError::Network(e.to_string()));
                }
                tokio::time::sleep(backoff_delay(config.base_backoff, attempt)).await;
                continue;
            }
            Err(_) => {
                attempt += 1;
                if attempt > config.max_chunk_retries {
                    return Err(CoreError::Network(format!(
                        "chunk {} stalled connecting",
                        chunk.chunk_index
                    )));
                }
                tokio::time::sleep(backoff_delay(config.base_backoff, attempt)).await;
                continue;
            }
        };

        let status = resp.status().as_u16();
        if status == 429 {
            aimd.on_rate_limited();
            let retry_after = resp
                .headers()
                .get(reqwest::header::RETRY_AFTER)
                .and_then(|v| v.to_str().ok())
                .and_then(|v| v.trim().parse::<u64>().ok());
            attempt += 1;
            if attempt > config.max_chunk_retries {
                return Err(CoreError::RateLimited {
                    retry_after_secs: retry_after.map(|s| s as i64),
                });
            }
            let wait = retry_after
                .map(|s| Duration::from_secs(s).min(Duration::from_secs(30)))
                .unwrap_or_else(|| backoff_delay(config.base_backoff, attempt));
            drop(_permit);
            tokio::time::sleep(wait).await;
            continue;
        }

        if matches!(status, 401 | 403 | 410) {
            attempt += 1;
            if attempt > config.max_chunk_retries {
                return Err(CoreError::Auth(format!(
                    "stream link expired ({status}) on chunk {}",
                    chunk.chunk_index
                )));
            }
            let _ = shared_stream.refresh_if_stale(epoch).await?;
            continue;
        }

        if status != 206 && !(status == 200 && range_start == 0) {
            attempt += 1;
            if attempt > config.max_chunk_retries {
                return Err(CoreError::Upstream {
                    status,
                    message: format!("unexpected status {status} for chunk {}", chunk.chunk_index),
                });
            }
            tokio::time::sleep(backoff_delay(config.base_backoff, attempt)).await;
            continue;
        }

        let mut body_stream = resp.bytes_stream();
        let mut stalled = false;
        while chunk_downloaded < expected_len {
            if control.is_stopped() {
                let _ = db.update_transfer_chunk_progress(
                    task_id,
                    chunk.chunk_index,
                    chunk_downloaded,
                    false,
                );
                return Err(CoreError::Cancelled);
            }
            let next_item = tokio::time::timeout(config.stall_timeout, body_stream.next()).await;
            let bytes = match next_item {
                Ok(Some(Ok(b))) => b,
                Ok(Some(Err(_))) | Err(_) => {
                    stalled = true;
                    break;
                }
                Ok(None) => break,
            };
            let remaining = (expected_len - chunk_downloaded) as usize;
            let to_write = bytes.len().min(remaining);
            if to_write == 0 {
                break;
            }
            let offset = (chunk.start_byte + chunk_downloaded) as u64;
            let slice = bytes.slice(0..to_write);
            let file_clone = Arc::clone(file);
            // Offload positional disk write onto Tokio's blocking thread pool so async workers stay responsive.
            tokio::task::spawn_blocking(move || write_at_offset(&file_clone, offset, &slice))
                .await
                .map_err(|e| CoreError::Io(format!("disk write task panicked: {e}")))??;

            throttle_bytes(speed_limit_bps, to_write).await;
            chunk_downloaded += to_write as i64;
            let current_total =
                transferred_total.fetch_add(to_write as i64, Ordering::SeqCst) + to_write as i64;

            maybe_emit_progress(
                db,
                progress_gate,
                tx,
                task_id,
                current_total,
                total_bytes,
                chunk.chunk_index,
                chunk_downloaded,
            );
        }

        if chunk_downloaded >= expected_len {
            db.update_transfer_chunk_progress(task_id, chunk.chunk_index, expected_len, true)?;
            aimd.on_success();
            return Ok(());
        }

        let _ =
            db.update_transfer_chunk_progress(task_id, chunk.chunk_index, chunk_downloaded, false);
        attempt += 1;
        if attempt > config.max_chunk_retries {
            return Err(CoreError::Network(format!(
                "chunk {} incomplete ({chunk_downloaded}/{expected_len}, stalled={stalled})",
                chunk.chunk_index
            )));
        }
        tokio::time::sleep(backoff_delay(config.base_backoff, attempt)).await;
    }

    Ok(())
}

#[cfg(unix)]
fn write_at_offset(file: &std::fs::File, offset: u64, buf: &[u8]) -> CoreResult<()> {
    use std::os::unix::fs::FileExt;
    file.write_all_at(buf, offset)
        .map_err(|e| CoreError::Io(format!("failed positional write at {offset}: {e}")))
}

#[cfg(not(unix))]
fn write_at_offset(file: &std::fs::File, offset: u64, buf: &[u8]) -> CoreResult<()> {
    use std::io::{Seek, SeekFrom, Write};
    let mut handle = file
        .try_clone()
        .map_err(|e| CoreError::Io(format!("failed to clone file handle: {e}")))?;
    handle
        .seek(SeekFrom::Start(offset))
        .map_err(|e| CoreError::Io(format!("failed to seek to {offset}: {e}")))?;
    handle
        .write_all(buf)
        .map_err(|e| CoreError::Io(format!("failed to write at {offset}: {e}")))
}

#[allow(clippy::too_many_arguments)]
fn maybe_emit_progress(
    db: &Arc<Database>,
    progress_gate: &Arc<Mutex<(Instant, i64)>>,
    tx: &broadcast::Sender<TransferProgressEvent>,
    task_id: &str,
    current_total: i64,
    total_bytes: i64,
    chunk_index: i32,
    chunk_downloaded: i64,
) {
    let maybe_speed = {
        let Ok(mut gate) = progress_gate.lock() else {
            return;
        };
        if gate.0.elapsed().as_millis() < PROGRESS_INTERVAL_MS {
            None
        } else {
            let elapsed_secs = gate.0.elapsed().as_secs_f64().max(0.001);
            let delta = (current_total - gate.1).max(0);
            let speed = (delta as f64 / elapsed_secs) as i64;
            *gate = (Instant::now(), current_total);
            Some(speed)
        }
    };
    if let Some(speed) = maybe_speed {
        let _ = db.update_transfer_chunk_progress(task_id, chunk_index, chunk_downloaded, false);
        let _ = db.update_transfer_progress(
            task_id,
            current_total,
            total_bytes,
            TransferStatus::Running,
            None,
            now_ms(),
        );
        let _ = tx.send(TransferProgressEvent {
            task_id: task_id.to_string(),
            transferred_bytes: current_total,
            total_bytes,
            speed_bytes_per_sec: speed,
            status: TransferStatus::Running,
            error_message: None,
        });
    }
}

fn backoff_delay(base: Duration, attempt: usize) -> Duration {
    let shift = attempt.saturating_sub(1).min(5) as u32;
    base.saturating_mul(1u32 << shift)
}

#[allow(clippy::too_many_arguments)]
async fn download_single_stream(
    db: &Arc<Database>,
    http: &reqwest::Client,
    config: &TransferConfig,
    resolved: ResolvedStream,
    task_id: &str,
    remote_path: &str,
    local_path: &str,
    control: &Arc<TaskControl>,
    speed_limit_bps: &Arc<AtomicI64>,
    tx: &broadcast::Sender<TransferProgressEvent>,
) -> CoreResult<()> {
    let part_path = part_path_for(local_path);

    let mut request = http.get(&resolved.url);
    for header in &resolved.headers {
        request = request.header(header.name.as_str(), header.value.as_str());
    }

    let response = tokio::time::timeout(config.stall_timeout, request.send())
        .await
        .map_err(|_| CoreError::Network(format!("connect/response stalled for {remote_path}")))??;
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
    let mut last_flush = Instant::now();
    let mut last_bytes = 0i64;

    loop {
        if control.is_cancelled() {
            drop(file);
            let _ = tokio::fs::remove_file(&part_path).await;
            return Err(CoreError::Cancelled);
        }
        if control.is_paused() {
            drop(file);
            return Err(CoreError::Cancelled);
        }
        let next = tokio::time::timeout(config.stall_timeout, stream.next())
            .await
            .map_err(|_| CoreError::Network(format!("stream stalled for {remote_path}")))?;
        let Some(chunk) = next else {
            break;
        };
        let bytes = chunk?;
        file.write_all(&bytes)
            .await
            .map_err(|e| CoreError::Io(format!("failed to write {part_path:?}: {e}")))?;
        throttle_bytes(speed_limit_bps, bytes.len()).await;
        transferred += bytes.len() as i64;

        if last_flush.elapsed().as_millis() >= PROGRESS_INTERVAL_MS {
            let elapsed_secs = last_flush.elapsed().as_secs_f64().max(0.001);
            let speed = (((transferred - last_bytes) as f64) / elapsed_secs) as i64;
            last_flush = Instant::now();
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

    if control.is_cancelled() {
        let _ = tokio::fs::remove_file(&part_path).await;
        return Err(CoreError::Cancelled);
    }
    if control.is_paused() {
        return Err(CoreError::Cancelled);
    }

    tokio::fs::rename(&part_path, local_path)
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

#[allow(clippy::too_many_arguments)]
async fn download_direct_range_stream(
    db: &Arc<Database>,
    provider: Arc<dyn StorageProvider>,
    total_bytes: i64,
    task_id: &str,
    remote_path: &str,
    local_path: &str,
    control: &Arc<TaskControl>,
    speed_limit_bps: &Arc<AtomicI64>,
    tx: &broadcast::Sender<TransferProgressEvent>,
) -> CoreResult<()> {
    let part_path = part_path_for(local_path);
    let mut file = tokio::fs::File::create(&part_path)
        .await
        .map_err(|e| CoreError::Io(format!("failed to create {}: {e}", part_path)))?;
    let mut offset: u64 = 0;
    let total_u64 = total_bytes.max(0) as u64;
    let chunk_size: usize = 512 * 1024;
    let mut last_emit = Instant::now();
    let mut bytes_since_emit: i64 = 0;

    while total_u64 == 0 || offset < total_u64 {
        if control.is_cancelled() {
            return Err(CoreError::Cancelled);
        }
        if control.is_paused() {
            return Err(CoreError::Cancelled);
        }
        let want = if total_u64 == 0 {
            chunk_size
        } else {
            ((total_u64 - offset) as usize).min(chunk_size)
        };
        let data = provider.read_range(remote_path, offset, want).await?;
        if data.is_empty() {
            break;
        }
        file.write_all(&data)
            .await
            .map_err(|e| CoreError::Io(format!("write failed: {e}")))?;
        let n = data.len() as i64;
        offset += data.len() as u64;
        bytes_since_emit += n;

        let limit = speed_limit_bps.load(Ordering::Relaxed);
        if limit > 0 {
            let sleep_ms = ((n as f64 / limit as f64) * 1000.0) as u64;
            if sleep_ms > 0 {
                tokio::time::sleep(Duration::from_millis(sleep_ms.min(500))).await;
            }
        }

        if last_emit.elapsed() >= Duration::from_millis(120) {
            let secs = last_emit.elapsed().as_secs_f64().max(0.001);
            let speed = (bytes_since_emit as f64 / secs) as i64;
            let _ = db.update_transfer_progress(
                task_id,
                offset as i64,
                total_bytes,
                TransferStatus::Running,
                None,
                now_ms(),
            );
            let _ = tx.send(TransferProgressEvent {
                task_id: task_id.to_string(),
                transferred_bytes: offset as i64,
                total_bytes,
                speed_bytes_per_sec: speed,
                status: TransferStatus::Running,
                error_message: None,
            });
            last_emit = Instant::now();
            bytes_since_emit = 0;
        }
    }

    file.flush()
        .await
        .map_err(|e| CoreError::Io(format!("flush failed: {e}")))?;
    drop(file);
    tokio::fs::rename(&part_path, local_path)
        .await
        .map_err(|e| {
            CoreError::Io(format!(
                "failed to rename {} -> {}: {e}",
                part_path, local_path
            ))
        })?;
    let final_total = if total_bytes > 0 {
        total_bytes
    } else {
        offset as i64
    };
    let _ = db.update_transfer_progress(
        task_id,
        final_total,
        final_total,
        TransferStatus::Running,
        None,
        now_ms(),
    );
    Ok(())
}
