//! High-throughput transfer engine with concurrent Range chunking, AIMD 429 backoff,
//! ETag-verified resumable checkpoints, and per-chunk read-stall timeouts.
//!
//! When the upstream supports `Accept-Ranges: bytes` and the file exceeds
//! [`TransferConfig::min_chunk_size`], downloads run across concurrent Range workers
//! writing positionally into `<local_path>.part` with chunk checkpoints in SQLite.
//! Otherwise, the engine falls back seamlessly to a reliable single-stream download.

use std::collections::HashMap;
use std::fs::OpenOptions;
use std::sync::atomic::{AtomicBool, AtomicI64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use futures_util::StreamExt;
use tokio::io::AsyncWriteExt;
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

    async fn acquire(self: &Arc<Self>, cancel: &AtomicBool) -> CoreResult<AimdPermit> {
        loop {
            if cancel.load(Ordering::SeqCst) {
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

/// Owns the transfer queue, the cancellation flags and the progress broadcast.
pub struct TransferManager {
    db: Arc<Database>,
    http: reqwest::Client,
    config: TransferConfig,
    cancel_flags: Arc<Mutex<HashMap<String, Arc<AtomicBool>>>>,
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

    /// Queues a new download and starts it on `runtime`.
    ///
    /// The task row is written *before* the future is spawned so Flutter can show
    /// it immediately, even if the transfer fails on the first byte.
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

    fn spawn_download(
        &self,
        runtime: &tokio::runtime::Handle,
        server: &ServerConfig,
        provider: Arc<dyn StorageProvider>,
        task: TransferTask,
    ) -> CoreResult<TransferTask> {
        let cancel_flag = Arc::new(AtomicBool::new(false));
        self.register_cancel_flag(&task.id, cancel_flag.clone())?;

        let db = Arc::clone(&self.db);
        let http = self.http.clone();
        let config = self.config.clone();
        let tx = self.tx.clone();
        let cancel_flags = Arc::clone(&self.cancel_flags);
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
                &task_id,
                &remote_path,
                &local_path,
                max_concurrency,
                &cancel_flag,
                &tx,
            )
            .await;

            if let Ok(mut flags) = cancel_flags.lock() {
                flags.remove(&task_id);
            }

            let (status, message) = match outcome {
                Ok(()) => (TransferStatus::Completed, None),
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

/// Orchestrates probing, ETag-verified chunked resume, concurrent Range workers,
/// or single-stream fallback.
#[allow(clippy::too_many_arguments)]
async fn run_download(
    db: &Arc<Database>,
    http: &reqwest::Client,
    config: &TransferConfig,
    provider: Arc<dyn StorageProvider>,
    task_id: &str,
    remote_path: &str,
    local_path: &str,
    max_concurrency: i32,
    cancel_flag: &Arc<AtomicBool>,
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

    let resolved = provider.resolve_stream(remote_path, None).await?;
    let local = std::path::Path::new(local_path);
    if let Some(parent) = local.parent() {
        if !parent.as_os_str().is_empty() {
            tokio::fs::create_dir_all(parent).await.map_err(|e| {
                CoreError::Io(format!("failed to create {}: {e}", parent.display()))
            })?;
        }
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
            cancel_flag,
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
            cancel_flag,
            tx,
        )
        .await
    }
}

/// Concurrent multi-Range chunked download with AIMD 429 backoff and SQLite checkpoint resume.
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
    cancel_flag: &Arc<AtomicBool>,
    tx: &broadcast::Sender<TransferProgressEvent>,
) -> CoreResult<()> {
    let part_path = part_path_for(local_path);
    let existing_task = db.get_transfer_task(task_id)?;
    let existing_chunks = db.list_transfer_chunks_with_progress(task_id)?;

    // Verify whether existing `.part` and SQLite checkpoints match the remote ETag & size.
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
            // Fresh start or invalidated resume (remote ETag / size changed).
            let file = OpenOptions::new()
                .create(true)
                .write(true)
                .truncate(true)
                .open(&part_path)
                .map_err(|e| CoreError::Io(format!("failed to create {part_path}: {e}")))?;
            file.set_len(total_bytes as u64)
                .map_err(|e| CoreError::Io(format!("failed to preallocate {part_path}: {e}")))?;
            drop(file);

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
        let cancel_flag = Arc::clone(cancel_flag);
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
                &cancel_flag,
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
        if matches!(err, CoreError::Cancelled) || cancel_flag.load(Ordering::SeqCst) {
            let _ = tokio::fs::remove_file(&part_path).await;
            return Err(CoreError::Cancelled);
        }
        return Err(err);
    }

    if cancel_flag.load(Ordering::SeqCst) {
        drop(file);
        let _ = tokio::fs::remove_file(&part_path).await;
        return Err(CoreError::Cancelled);
    }

    file.sync_data()
        .map_err(|e| CoreError::Io(format!("failed to sync {part_path}: {e}")))?;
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
    cancel_flag: &Arc<AtomicBool>,
    tx: &broadcast::Sender<TransferProgressEvent>,
    task_id: &str,
    total_bytes: i64,
    chunk: TransferChunkRow,
) -> CoreResult<()> {
    let expected_len = chunk.end_byte - chunk.start_byte + 1;
    let mut chunk_downloaded = chunk.downloaded_bytes.clamp(0, expected_len);
    let mut attempt = 0usize;

    while chunk_downloaded < expected_len {
        if cancel_flag.load(Ordering::SeqCst) {
            return Err(CoreError::Cancelled);
        }

        let _permit = aimd.acquire(cancel_flag).await?;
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
            if cancel_flag.load(Ordering::SeqCst) {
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
            write_at_offset(file, offset, &bytes[..to_write])?;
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

        // Persist partial progress before retrying.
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

/// Reliable single-stream fallback (for small files or servers without `Accept-Ranges`).
#[allow(clippy::too_many_arguments)]
async fn download_single_stream(
    db: &Arc<Database>,
    http: &reqwest::Client,
    config: &TransferConfig,
    resolved: ResolvedStream,
    task_id: &str,
    remote_path: &str,
    local_path: &str,
    cancel_flag: &Arc<AtomicBool>,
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
        if cancel_flag.load(Ordering::SeqCst) {
            drop(file);
            let _ = tokio::fs::remove_file(&part_path).await;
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

    if cancel_flag.load(Ordering::SeqCst) {
        let _ = tokio::fs::remove_file(&part_path).await;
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
