//! Process-wide application state with clean lifecycle initialization and shutdown.
//!
//! [`AppCore::init`] captures the Tokio runtime handle driving `flutter_rust_bridge`
//! and initializes the SQLite WAL store, loopback proxy, transfer engine, and sidecar.
//! [`AppCore::shutdown`] gracefully tears down background servers, stops active
//! streams, and clears the global slot so hot-restarts and tests leave zero leaked tasks.

use std::collections::{HashMap, HashSet, VecDeque};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use tokio::sync::{broadcast, watch, Mutex, RwLock};

use crate::archive::ArchiveEntry;
use crate::db::Database;
use crate::error::{CoreError, CoreResult};
use crate::models::{
    DirUpdatedEvent, LocalRootEntry, ResolvedStream, ServerConfig, LOCAL_SERVER_ID,
};
use crate::proxy::pairing::PairingServer;
use crate::proxy::LocalProxyServer;
use crate::sidecar::SidecarManager;
use crate::storage::local::LocalStorageProvider;
use crate::storage::provider::StorageProvider;
use crate::storage::{
    build_provider_with_clients, build_provider_with_clients_and_auth, HttpClients,
};
use crate::transfer::manager::{TransferConfig, TransferManager};

static APP_CORE: std::sync::RwLock<Option<Arc<AppCore>>> = std::sync::RwLock::new(None);
static APP_CORE_INIT_LOCK: Mutex<()> = Mutex::const_new(());

/// Maximum number of remote ZIP/CBZ archives cached in RAM (central directory + proxy URL).
const MAX_CACHED_ARCHIVES: usize = 8;
/// TTL for cached remote archive central directories (prevents stale offsets after overwrite).
const ARCHIVE_CACHE_TTL: Duration = Duration::from_secs(5 * 60);
/// TTL for negative folder-cover misses (prevents repeated 10-probe `stat` storms).
const COVER_MISS_TTL: Duration = Duration::from_secs(60);
const MAX_COVER_MISS_ENTRIES: usize = 512;

/// Cached Central Directory + reusable loopback stream for one remote archive.
#[derive(Debug, Clone)]
pub struct CachedArchive {
    pub proxied_stream: ResolvedStream,
    pub entries: Vec<ArchiveEntry>,
    pub cached_at: Instant,
}

/// Everything the FFI layer needs, created once per active lifecycle.
pub struct AppCore {
    pub data_dir: PathBuf,
    pub runtime: tokio::runtime::Handle,
    pub db: Arc<Database>,
    pub http: reqwest::Client,
    pub http_clients: HttpClients,
    pub transfers: Arc<TransferManager>,
    pub proxy: Arc<LocalProxyServer>,
    pub sidecar: Arc<SidecarManager>,
    /// Cached providers keyed by `server_id` so JWT tokens and singleflight locks persist.
    providers: RwLock<HashMap<String, Arc<dyn StorageProvider>>>,
    /// Monotonic epoch incremented on any credential/config invalidation.
    provider_epoch: AtomicU64,
    /// In-memory-only server passwords hydrated from OS Keychain (never written to SQLite).
    server_secrets: RwLock<HashMap<String, String>>,
    /// In-memory-only OpenList JWT session tokens hydrated from OS Keychain.
    server_tokens: RwLock<HashMap<String, String>>,
    /// In-memory-only optional TOTP secrets hydrated from OS Keychain.
    server_totp_secrets: RwLock<HashMap<String, String>>,
    /// Bounded LRU cache of peeked ZIP/CBZ Central Directories keyed by `(server_id, path)`.
    archive_cache: Mutex<VecDeque<((String, String), CachedArchive)>>,
    /// Bounded TTL cache of folders known to have no cover artwork.
    cover_misses: Mutex<HashMap<(String, String), Instant>>,
    /// Per-directory invalidation generations so stale SWR background refreshes
    /// started before a delete/rename/move/refresh can never resurrect deleted entries.
    dir_invalidation_seq: AtomicU64,
    dir_invalidation_watermark: AtomicU64,
    dir_invalidation_marks: Mutex<HashMap<(String, String), u64>>,
    /// Pre-warmed host local filesystem roots.
    cached_local_roots: std::sync::RwLock<Option<Vec<LocalRootEntry>>>,
    /// Tracks active Stale-While-Revalidate background refreshes `(server_id, dir_path)`.
    swr_in_flight: Mutex<HashSet<(String, String)>>,
    /// Broadcast channel notifying Flutter when SWR background refreshes update SQLite.
    dir_updates: broadcast::Sender<DirUpdatedEvent>,
    /// Active Android TV LAN QR pairing server, if any.
    pairing_server: Mutex<Option<Arc<PairingServer>>>,
    /// Ephemeral RAM-only handoff slot for a newly paired TV site.
    paired_tv_server: Mutex<Option<ServerConfig>>,
    /// Cancellation watch replacing any prior transfer progress FFI forwarder.
    transfer_stream_cancel: std::sync::Mutex<Option<watch::Sender<bool>>>,
    /// Cancellation watch replacing any prior dir-update FFI forwarder.
    dir_stream_cancel: std::sync::Mutex<Option<watch::Sender<bool>>>,
    /// Cancellation watch replacing any prior sidecar status FFI forwarder.
    sidecar_stream_cancel: std::sync::Mutex<Option<watch::Sender<bool>>>,
    /// Shutdown signal terminating internal background event listeners.
    shutdown_tx: watch::Sender<bool>,
}

impl std::fmt::Debug for AppCore {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AppCore")
            .field("data_dir", &self.data_dir)
            .finish_non_exhaustive()
    }
}

impl AppCore {
    /// Initializes the singleton. Calling it concurrently or twice is a no-op (`Ok(())`)
    /// and never leaks duplicate proxy listeners.
    pub async fn init(data_dir: &str) -> CoreResult<()> {
        if Self::global().is_ok() {
            return Ok(());
        }
        let _init_guard = APP_CORE_INIT_LOCK.lock().await;
        if Self::global().is_ok() {
            return Ok(());
        }
        let dir = PathBuf::from(data_dir);
        tokio::fs::create_dir_all(&dir)
            .await
            .map_err(|e| CoreError::Io(format!("failed to create {data_dir}: {e}")))?;
        let db_path = dir.join("orbis.sqlite3");
        let db = tokio::task::spawn_blocking(move || Database::open(&db_path))
            .await
            .map_err(|e| CoreError::Database(format!("database open task panicked: {e}")))??;
        let db = Arc::new(db);
        let runtime = tokio::runtime::Handle::current();
        let http_clients = HttpClients::new()?;
        let http = http_clients.standard.clone();
        let (dir_updates, _) = broadcast::channel(128);
        let transfers = Arc::new(
            TransferManager::with_clients(
                Arc::clone(&db),
                &http_clients,
                TransferConfig::default(),
            )
            .with_staging_dir(dir.join("tmp"))
            .with_dir_updates(dir_updates.clone()),
        );
        let proxy = Arc::new(LocalProxyServer::start_with_clients(&runtime, &http_clients).await?);
        let sidecar = Arc::new(SidecarManager::new(
            dir.join("sidecar").join("openlist"),
            http.clone(),
        ));
        let (shutdown_tx, mut shutdown_rx) = watch::channel(false);
        let core = Arc::new(Self {
            data_dir: dir,
            runtime,
            db,
            http,
            http_clients,
            transfers,
            proxy,
            sidecar,
            providers: RwLock::new(HashMap::new()),
            provider_epoch: AtomicU64::new(0),
            server_secrets: RwLock::new(HashMap::new()),
            server_tokens: RwLock::new(HashMap::new()),
            server_totp_secrets: RwLock::new(HashMap::new()),
            archive_cache: Mutex::new(VecDeque::new()),
            cover_misses: Mutex::new(HashMap::new()),
            dir_invalidation_seq: AtomicU64::new(0),
            dir_invalidation_watermark: AtomicU64::new(0),
            dir_invalidation_marks: Mutex::new(HashMap::new()),
            cached_local_roots: std::sync::RwLock::new(None),
            swr_in_flight: Mutex::new(HashSet::new()),
            dir_updates,
            pairing_server: Mutex::new(None),
            paired_tv_server: Mutex::new(None),
            transfer_stream_cancel: std::sync::Mutex::new(None),
            dir_stream_cancel: std::sync::Mutex::new(None),
            sidecar_stream_cancel: std::sync::Mutex::new(None),
            shutdown_tx,
        });
        {
            let mut slot = APP_CORE
                .write()
                .map_err(|_| CoreError::Database("AppCore global lock poisoned".to_string()))?;
            *slot = Some(Arc::clone(&core));
        }

        core.refresh_local_roots();
        let core_ev = Arc::clone(&core);
        let mut rx_ev = core.dir_updates.subscribe();
        core.runtime.spawn(async move {
            loop {
                tokio::select! {
                    biased;
                    _ = shutdown_rx.changed() => {
                        if *shutdown_rx.borrow() {
                            break;
                        }
                    }
                    msg = rx_ev.recv() => match msg {
                        Ok(ev) if ev.total < 0 => {
                            core_ev
                                .bump_dir_cache_generation(&ev.server_id, &ev.path)
                                .await;
                            core_ev
                                .invalidate_cover_misses_prefix(&ev.server_id, &ev.path)
                                .await;
                            core_ev
                                .invalidate_archive_cache_prefix(&ev.server_id, &ev.path)
                                .await;
                        }
                        Ok(_) => {}
                        Err(broadcast::error::RecvError::Lagged(_)) => {
                            core_ev.bump_all_dir_cache_generations().await;
                            core_ev.clear_all_cover_misses().await;
                            let _ = core_ev.clear_archive_cache().await;
                        }
                        Err(broadcast::error::RecvError::Closed) => break,
                    }
                }
            }
        });
        Ok(())
    }

    /// Gracefully shuts down the active singleton, stopping the loopback proxy,
    /// desktop sidecar, pairing server, and all three FFI stream forwarders.
    pub async fn shutdown() -> CoreResult<()> {
        let _init_guard = APP_CORE_INIT_LOCK.lock().await;
        let existing = {
            let mut slot = APP_CORE
                .write()
                .map_err(|_| CoreError::Database("AppCore global lock poisoned".to_string()))?;
            slot.take()
        };
        if let Some(core) = existing {
            core.cancel_all_streams();
            let _ = core.shutdown_tx.send(true);
            core.clear_pairing_server().await;
            core.proxy.shutdown();
            let _ = core.sidecar.stop().await;
        }
        Ok(())
    }

    /// Trips all three active FFI stream cancellation watches.
    pub fn cancel_all_streams(&self) {
        for slot in [
            &self.transfer_stream_cancel,
            &self.dir_stream_cancel,
            &self.sidecar_stream_cancel,
        ] {
            if let Ok(mut guard) = slot.lock() {
                if let Some(prev) = guard.take() {
                    let _ = prev.send(true);
                }
            }
        }
    }

    /// Asynchronously re-scans host drives/volumes so hot-plugged USB/SD media appear on refresh.
    pub fn refresh_local_roots(self: &Arc<Self>) {
        let core_roots = Arc::clone(self);
        self.runtime.spawn(async move {
            if let Ok(roots) =
                tokio::task::spawn_blocking(crate::storage::local::list_local_roots).await
            {
                if let Ok(mut guard) = core_roots.cached_local_roots.write() {
                    *guard = Some(roots);
                }
            }
        });
    }

    /// Returns cached local roots asynchronously (offloading first-time discovery to `spawn_blocking`).
    pub async fn local_roots_async(&self) -> Vec<LocalRootEntry> {
        if let Ok(guard) = self.cached_local_roots.read() {
            if let Some(ref roots) = *guard {
                return roots.clone();
            }
        }
        let discovered = tokio::task::spawn_blocking(crate::storage::local::list_local_roots)
            .await
            .unwrap_or_default();
        if let Ok(mut guard) = self.cached_local_roots.write() {
            *guard = Some(discovered.clone());
        }
        discovered
    }

    /// Returns the initialized singleton.
    pub fn global() -> CoreResult<Arc<AppCore>> {
        let guard = APP_CORE
            .read()
            .map_err(|_| CoreError::Database("AppCore global lock poisoned".to_string()))?;
        guard
            .clone()
            .ok_or_else(|| CoreError::InvalidArgument("AppCore is not initialized".to_string()))
    }

    /// Stores a site's password in RAM only (hydrated from OS Keychain) and evicts its provider.
    pub async fn set_server_secret(&self, server_id: &str, password: String) {
        {
            let mut secrets = self.server_secrets.write().await;
            if password.is_empty() {
                secrets.remove(server_id);
            } else {
                secrets.insert(server_id.to_string(), password);
            }
        }
        self.invalidate_provider(server_id).await;
    }

    /// Removes a site's password, cached JWT token, and TOTP secret from RAM and evicts its provider.
    pub async fn clear_server_secret(&self, server_id: &str) {
        self.server_secrets.write().await.remove(server_id);
        self.server_tokens.write().await.remove(server_id);
        self.server_totp_secrets.write().await.remove(server_id);
        self.invalidate_provider(server_id).await;
    }

    /// Hydrates a persisted OpenList JWT session token into RAM (never written to SQLite).
    pub async fn set_server_auth_token(&self, server_id: &str, token: String) {
        let trimmed = token.trim().to_string();
        {
            let mut tokens = self.server_tokens.write().await;
            if trimmed.is_empty() {
                tokens.remove(server_id);
            } else {
                tokens.insert(server_id.to_string(), trimmed);
            }
        }
        self.invalidate_provider(server_id).await;
    }

    /// Hydrates an optional TOTP secret (Base32 / `otpauth://`) into RAM (never written to SQLite).
    pub async fn set_server_totp_secret(&self, server_id: &str, totp_secret: String) {
        let trimmed = totp_secret.trim().to_string();
        {
            let mut secrets = self.server_totp_secrets.write().await;
            if trimmed.is_empty() {
                secrets.remove(server_id);
            } else {
                secrets.insert(server_id.to_string(), trimmed);
            }
        }
        self.invalidate_provider(server_id).await;
    }

    /// Submits a 6-digit OpenList 2FA OTP code on the live provider and caches the new JWT in RAM.
    pub async fn submit_server_2fa(&self, server_id: &str, otp_code: &str) -> CoreResult<String> {
        let provider = self.provider_for(server_id).await?;
        let token = provider.authenticate_with_otp(otp_code).await?;
        self.server_tokens
            .write()
            .await
            .insert(server_id.to_string(), token.clone());
        Ok(token)
    }

    /// Returns a cached driver for `server_id`, building and caching it on first access
    /// while overlaying any in-memory secret hydrated from the OS Keychain.
    pub async fn provider_for(&self, server_id: &str) -> CoreResult<Arc<dyn StorageProvider>> {
        if server_id == LOCAL_SERVER_ID {
            if let Some(cached) = self.providers.read().await.get(LOCAL_SERVER_ID).cloned() {
                return Ok(cached);
            }
            let local: Arc<dyn StorageProvider> = Arc::new(LocalStorageProvider::new());
            let mut cache = self.providers.write().await;
            let entry = cache
                .entry(LOCAL_SERVER_ID.to_string())
                .or_insert_with(|| Arc::clone(&local));
            return Ok(Arc::clone(entry));
        }
        for _attempt in 0..3 {
            if let Some(cached) = self.providers.read().await.get(server_id).cloned() {
                return Ok(cached);
            }
            let epoch_before = self.provider_epoch.load(Ordering::SeqCst);
            let sid = server_id.to_string();
            let mut config = self
                .db
                .run_blocking(move |db| db.get_server(&sid))
                .await?
                .ok_or_else(|| CoreError::NotFound(format!("server {server_id}")))?;
            if let Some(secret) = self.server_secrets.read().await.get(server_id) {
                if !secret.is_empty() {
                    config.password = secret.clone();
                }
            }
            let initial_token = self.server_tokens.read().await.get(server_id).cloned();
            let totp_secret = self
                .server_totp_secrets
                .read()
                .await
                .get(server_id)
                .cloned();
            let built = self.build_provider_with_auth(&config, initial_token, totp_secret)?;
            let mut cache = self.providers.write().await;
            if self.provider_epoch.load(Ordering::SeqCst) != epoch_before {
                continue;
            }
            let entry = cache
                .entry(server_id.to_string())
                .or_insert_with(|| Arc::clone(&built));
            return Ok(Arc::clone(entry));
        }
        let sid = server_id.to_string();
        let mut config = self
            .db
            .run_blocking(move |db| db.get_server(&sid))
            .await?
            .ok_or_else(|| CoreError::NotFound(format!("server {server_id}")))?;
        if let Some(secret) = self.server_secrets.read().await.get(server_id) {
            if !secret.is_empty() {
                config.password = secret.clone();
            }
        }
        let initial_token = self.server_tokens.read().await.get(server_id).cloned();
        let totp_secret = self
            .server_totp_secrets
            .read()
            .await
            .get(server_id)
            .cloned();
        self.build_provider_with_auth(&config, initial_token, totp_secret)
    }

    /// Looks up a previously peeked archive's Central Directory + proxy stream.
    pub async fn get_cached_archive(&self, server_id: &str, path: &str) -> Option<CachedArchive> {
        let mut guard = self.archive_cache.lock().await;
        let pos = guard
            .iter()
            .position(|((sid, p), _)| sid == server_id && p == path)?;
        let item = guard.remove(pos)?;
        if item.1.cached_at.elapsed() >= ARCHIVE_CACHE_TTL {
            return None;
        }
        let cloned = item.1.clone();
        guard.push_back(item);
        Some(cloned)
    }

    /// Evicts cached remote archives on `server_id` matching `path_prefix` or inside it.
    pub async fn invalidate_archive_cache_prefix(&self, server_id: &str, path_prefix: &str) {
        let norm = crate::models::normalize_virtual_path(path_prefix);
        let mut guard = self.archive_cache.lock().await;
        guard.retain(|((sid, p), _)| {
            if sid != server_id {
                return true;
            }
            !Self::path_matches_prefix(p, &norm)
        });
    }

    /// Stores a peeked archive in the bounded LRU cache.
    pub async fn put_cached_archive(&self, server_id: &str, path: &str, archive: CachedArchive) {
        let mut guard = self.archive_cache.lock().await;
        if let Some(pos) = guard
            .iter()
            .position(|((sid, p), _)| sid == server_id && p == path)
        {
            guard.remove(pos);
        }
        guard.push_back(((server_id.to_string(), path.to_string()), archive));
        while guard.len() > MAX_CACHED_ARCHIVES {
            guard.pop_front();
        }
    }

    /// Returns the number of cached remote archive central directories in RAM.
    pub async fn archive_cache_len(&self) -> i64 {
        let len = self.archive_cache.lock().await.len();
        i64::try_from(len).unwrap_or(i64::MAX)
    }

    /// Clears every cached remote archive central directory in RAM and returns the cleared count.
    pub async fn clear_archive_cache(&self) -> i64 {
        let mut guard = self.archive_cache.lock().await;
        let len = i64::try_from(guard.len()).unwrap_or(i64::MAX);
        guard.clear();
        len
    }

    /// Evicts a cached provider after its configuration or credentials change.
    pub async fn invalidate_provider(&self, server_id: &str) {
        {
            let mut cache = self.providers.write().await;
            self.provider_epoch.fetch_add(1, Ordering::SeqCst);
            cache.remove(server_id);
        }
        let mut archives = self.archive_cache.lock().await;
        archives.retain(|((sid, _), _)| sid != server_id);
        self.cover_misses
            .lock()
            .await
            .retain(|(sid, _), _| sid != server_id);
    }

    /// Advances the invalidation generation for `(server_id, dir_prefix)`.
    pub async fn bump_dir_cache_generation(&self, server_id: &str, dir_prefix: &str) {
        let norm = crate::models::normalize_virtual_path(dir_prefix);
        let seq = self.dir_invalidation_seq.fetch_add(1, Ordering::SeqCst) + 1;
        let mut marks = self.dir_invalidation_marks.lock().await;
        if marks.len() >= 512 {
            self.dir_invalidation_watermark.store(seq, Ordering::SeqCst);
            marks.clear();
        }
        marks.insert((server_id.to_string(), norm), seq);
    }

    /// Advances the global directory invalidation watermark.
    pub async fn bump_all_dir_cache_generations(&self) {
        let seq = self.dir_invalidation_seq.fetch_add(1, Ordering::SeqCst) + 1;
        self.dir_invalidation_watermark.store(seq, Ordering::SeqCst);
        self.dir_invalidation_marks.lock().await.clear();
    }

    /// Reads the effective invalidation generation for `(server_id, dir_path)`.
    pub async fn current_dir_cache_generation(&self, server_id: &str, dir_path: &str) -> u64 {
        let norm = crate::models::normalize_virtual_path(dir_path);
        let mut gen = self.dir_invalidation_watermark.load(Ordering::SeqCst);
        let marks = self.dir_invalidation_marks.lock().await;
        for ((sid, prefix), &seq) in marks.iter() {
            if sid == server_id && Self::path_matches_prefix(&norm, prefix) && seq > gen {
                gen = seq;
            }
        }
        gen
    }

    /// Returns `true` if `(server_id, dir_path)` recently failed cover discovery.
    pub async fn has_recent_cover_miss(&self, server_id: &str, dir_path: &str) -> bool {
        let mut guard = self.cover_misses.lock().await;
        let key = (server_id.to_string(), dir_path.to_string());
        if let Some(&ts) = guard.get(&key) {
            if ts.elapsed() < COVER_MISS_TTL {
                return true;
            }
            guard.remove(&key);
        }
        false
    }

    fn path_matches_prefix(path: &str, prefix: &str) -> bool {
        if prefix == "/" {
            return true;
        }
        path == prefix
            || path
                .strip_prefix(prefix)
                .is_some_and(|rest| rest.starts_with('/'))
    }

    /// Clears negative cover misses for `(server_id, dir_prefix)` and any descendant directories.
    pub async fn invalidate_cover_misses_prefix(&self, server_id: &str, dir_prefix: &str) {
        let norm = crate::models::normalize_virtual_path(dir_prefix);
        self.cover_misses.lock().await.retain(|(sid, p), _| {
            if sid != server_id {
                return true;
            }
            !Self::path_matches_prefix(p, &norm)
        });
    }

    /// Clears all negative cover misses across every server.
    pub async fn clear_all_cover_misses(&self) {
        self.cover_misses.lock().await.clear();
    }

    /// Records a negative cover miss for `(server_id, dir_path)` with bounded capacity.
    pub async fn record_cover_miss(&self, server_id: &str, dir_path: &str) {
        let mut guard = self.cover_misses.lock().await;
        if guard.len() >= MAX_COVER_MISS_ENTRIES {
            let now = Instant::now();
            guard.retain(|_, ts| now.saturating_duration_since(*ts) < COVER_MISS_TTL);
            if guard.len() >= MAX_COVER_MISS_ENTRIES {
                guard.clear();
            }
        }
        guard.insert(
            (server_id.to_string(), dir_path.to_string()),
            Instant::now(),
        );
    }

    /// Marks `(server_id, dir_path)` as having a background SWR refresh in flight.
    pub async fn try_start_swr(&self, server_id: &str, dir_path: &str) -> bool {
        self.swr_in_flight
            .lock()
            .await
            .insert((server_id.to_string(), dir_path.to_string()))
    }

    /// Releases the SWR in-flight marker for `(server_id, dir_path)`.
    pub async fn finish_swr(&self, server_id: &str, dir_path: &str) {
        self.swr_in_flight
            .lock()
            .await
            .remove(&(server_id.to_string(), dir_path.to_string()));
    }

    /// Subscribes to SWR directory update notifications.
    pub fn subscribe_dir_updates(&self) -> broadcast::Receiver<DirUpdatedEvent> {
        self.dir_updates.subscribe()
    }

    /// Broadcasts a directory update notification after SWR writes fresh rows to SQLite.
    pub fn notify_dir_updated(&self, event: DirUpdatedEvent) {
        let _ = self.dir_updates.send(event);
    }

    /// Replaces the active TV LAN pairing server, shutting down any previous listener immediately.
    pub async fn set_pairing_server(&self, server: Arc<PairingServer>) {
        let prev = self.pairing_server.lock().await.replace(server);
        if let Some(old) = prev {
            old.shutdown();
        }
    }

    /// Explicitly stops and clears any active TV LAN pairing server immediately.
    pub async fn clear_pairing_server(&self) {
        if let Some(old) = self.pairing_server.lock().await.take() {
            old.shutdown();
        }
    }

    /// Stops and clears the active pairing server ONLY if it is the exact `target` instance.
    pub async fn clear_pairing_server_if_same(&self, target: &Arc<PairingServer>) {
        let mut guard = self.pairing_server.lock().await;
        if guard.as_ref().is_some_and(|cur| Arc::ptr_eq(cur, target)) {
            if let Some(old) = guard.take() {
                old.shutdown();
            }
        }
    }

    /// Stores a newly paired TV site in RAM awaiting OS Keychain persistence on Flutter side.
    pub async fn store_paired_tv_server(&self, server: ServerConfig) {
        *self.paired_tv_server.lock().await = Some(server);
    }

    /// Takes the pending paired TV site from RAM (one-shot handoff).
    pub async fn take_paired_tv_server(&self) -> Option<ServerConfig> {
        self.paired_tv_server.lock().await.take()
    }

    fn reset_cancel_slot(
        slot: &std::sync::Mutex<Option<watch::Sender<bool>>>,
    ) -> watch::Receiver<bool> {
        let (tx, rx) = watch::channel(false);
        if let Ok(mut guard) = slot.lock() {
            if let Some(prev) = guard.replace(tx) {
                let _ = prev.send(true);
            }
        }
        rx
    }

    /// Cancels any previous transfer progress FFI stream task and returns a fresh receiver.
    pub fn reset_transfer_stream_cancel(&self) -> watch::Receiver<bool> {
        Self::reset_cancel_slot(&self.transfer_stream_cancel)
    }

    /// Cancels any previous dir-update FFI stream task and returns a fresh receiver.
    pub fn reset_dir_stream_cancel(&self) -> watch::Receiver<bool> {
        Self::reset_cancel_slot(&self.dir_stream_cancel)
    }

    /// Cancels any previous sidecar status FFI stream task and returns a fresh receiver.
    pub fn reset_sidecar_stream_cancel(&self) -> watch::Receiver<bool> {
        Self::reset_cancel_slot(&self.sidecar_stream_cancel)
    }

    /// Builds a driver for an ad-hoc configuration using the shared HTTP client pool.
    pub fn build_provider(&self, config: &ServerConfig) -> CoreResult<Arc<dyn StorageProvider>> {
        build_provider_with_clients(config, &self.http_clients)
    }

    /// Builds a driver for a configuration with optional hydrated JWT & TOTP secret.
    pub fn build_provider_with_auth(
        &self,
        config: &ServerConfig,
        initial_token: Option<String>,
        totp_secret: Option<String>,
    ) -> CoreResult<Arc<dyn StorageProvider>> {
        build_provider_with_clients_and_auth(config, &self.http_clients, initial_token, totp_secret)
    }
}
