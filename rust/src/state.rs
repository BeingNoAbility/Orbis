//! Process-wide application state.
//!
//! [`AppCore::init`] is an `async fn` on purpose: it captures the Tokio runtime
//! handle that flutter_rust_bridge is already driving, so even the *synchronous*
//! FFI entry points (`subscribe_transfer_progress`, `subscribe_dir_updates`) can
//! `spawn` onto a live reactor without `"no reactor running"` panics.

use std::collections::{HashMap, HashSet, VecDeque};
use std::path::Path;
use std::sync::{Arc, OnceLock};

use tokio::sync::{broadcast, watch, Mutex, RwLock};

use crate::archive::ArchiveEntry;
use crate::db::Database;
use crate::error::{CoreError, CoreResult};
use crate::models::{DirUpdatedEvent, ResolvedStream, ServerConfig, ServerType, LOCAL_SERVER_ID};
use crate::proxy::pairing::PairingServer;
use crate::proxy::LocalProxyServer;
use crate::storage::local::LocalStorageProvider;
use crate::storage::openlist::OpenListProvider;
use crate::storage::provider::StorageProvider;
use crate::storage::webdav::WebDavProvider;
use crate::transfer::manager::TransferManager;

static APP_CORE: OnceLock<Arc<AppCore>> = OnceLock::new();

/// Maximum number of remote ZIP/CBZ archives cached in RAM (central directory + proxy URL).
const MAX_CACHED_ARCHIVES: usize = 8;

/// Cached Central Directory + reusable loopback stream for one remote archive.
#[derive(Debug, Clone)]
pub struct CachedArchive {
    pub proxied_stream: ResolvedStream,
    pub entries: Vec<ArchiveEntry>,
}

/// Everything the FFI layer needs, created once per process.
pub struct AppCore {
    pub runtime: tokio::runtime::Handle,
    pub db: Arc<Database>,
    pub http: reqwest::Client,
    pub transfers: Arc<TransferManager>,
    pub proxy: Arc<LocalProxyServer>,
    /// Cached providers keyed by `server_id` so JWT tokens and singleflight locks persist.
    providers: RwLock<HashMap<String, Arc<dyn StorageProvider>>>,
    /// In-memory-only server passwords hydrated from OS Keychain (never written to SQLite).
    server_secrets: RwLock<HashMap<String, String>>,
    /// Bounded LRU cache of peeked ZIP/CBZ Central Directories keyed by `(server_id, path)`.
    archive_cache: Mutex<VecDeque<((String, String), CachedArchive)>>,
    /// Tracks active Stale-While-Revalidate background refreshes `(server_id, dir_path)`.
    swr_in_flight: Mutex<HashSet<(String, String)>>,
    /// Broadcast channel notifying Flutter when SWR background refreshes update SQLite.
    dir_updates: broadcast::Sender<DirUpdatedEvent>,
    /// Active Android TV LAN QR pairing server, if any.
    pairing_server: Mutex<Option<Arc<PairingServer>>>,
    /// Cancellation watch replacing any prior transfer progress FFI forwarder (prevents hot-restart leaks).
    transfer_stream_cancel: std::sync::Mutex<Option<watch::Sender<bool>>>,
    /// Cancellation watch replacing any prior dir-update FFI forwarder.
    dir_stream_cancel: std::sync::Mutex<Option<watch::Sender<bool>>>,
}

impl std::fmt::Debug for AppCore {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AppCore").finish_non_exhaustive()
    }
}

impl AppCore {
    /// Initializes the singleton. Calling it twice is a no-op (`Ok(())`).
    pub async fn init(data_dir: &str) -> CoreResult<()> {
        if APP_CORE.get().is_some() {
            return Ok(());
        }
        let dir = Path::new(data_dir);
        std::fs::create_dir_all(dir)
            .map_err(|e| CoreError::Io(format!("failed to create {data_dir}: {e}")))?;
        let db = Arc::new(Database::open(&dir.join("orbis.sqlite3"))?);
        let runtime = tokio::runtime::Handle::current();
        let http = crate::storage::build_http_client(false)?;
        let (dir_updates, _) = broadcast::channel(128);
        let transfers = Arc::new(
            TransferManager::new(Arc::clone(&db), http.clone())
                .with_dir_updates(dir_updates.clone()),
        );
        let proxy = Arc::new(LocalProxyServer::start(&runtime).await?);
        let core = Arc::new(Self {
            runtime,
            db,
            http,
            transfers,
            proxy,
            providers: RwLock::new(HashMap::new()),
            server_secrets: RwLock::new(HashMap::new()),
            archive_cache: Mutex::new(VecDeque::new()),
            swr_in_flight: Mutex::new(HashSet::new()),
            dir_updates,
            pairing_server: Mutex::new(None),
            transfer_stream_cancel: std::sync::Mutex::new(None),
            dir_stream_cancel: std::sync::Mutex::new(None),
        });
        let _ = APP_CORE.set(core);
        Ok(())
    }

    /// Returns the initialized singleton.
    pub fn global() -> CoreResult<Arc<AppCore>> {
        APP_CORE
            .get()
            .cloned()
            .ok_or_else(|| CoreError::InvalidArgument("AppCore is not initialized".to_string()))
    }

    /// Stores a site's password in RAM only (hydrated from OS Keychain) and
    /// evicts any cached provider so subsequent requests use the fresh secret.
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

    /// Removes a site's password from RAM and evicts its cached provider.
    pub async fn clear_server_secret(&self, server_id: &str) {
        self.server_secrets.write().await.remove(server_id);
        self.invalidate_provider(server_id).await;
    }

    /// Returns a cached driver for `server_id`, building and caching it on first access
    /// while overlaying any in-memory secret hydrated from the OS Keychain.
    /// Virtual `LOCAL_SERVER_ID` resolves directly to [`LocalStorageProvider`].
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
        if let Some(cached) = self.providers.read().await.get(server_id).cloned() {
            return Ok(cached);
        }
        let mut config = self
            .db
            .get_server(server_id)?
            .ok_or_else(|| CoreError::NotFound(format!("server {server_id}")))?;
        if let Some(secret) = self.server_secrets.read().await.get(server_id) {
            if !secret.is_empty() {
                config.password = secret.clone();
            }
        }
        let built = Self::build_provider(&config)?;
        let mut cache = self.providers.write().await;
        let entry = cache
            .entry(server_id.to_string())
            .or_insert_with(|| Arc::clone(&built));
        Ok(Arc::clone(entry))
    }

    /// Looks up a previously peeked archive's Central Directory + proxy stream.
    pub async fn get_cached_archive(&self, server_id: &str, path: &str) -> Option<CachedArchive> {
        let mut guard = self.archive_cache.lock().await;
        let pos = guard
            .iter()
            .position(|((sid, p), _)| sid == server_id && p == path)?;
        let item = guard.remove(pos)?;
        let cloned = item.1.clone();
        guard.push_back(item);
        Some(cloned)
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
        self.archive_cache.lock().await.len() as i64
    }

    /// Clears every cached remote archive central directory in RAM and returns the cleared count.
    pub async fn clear_archive_cache(&self) -> i64 {
        let mut guard = self.archive_cache.lock().await;
        let len = guard.len() as i64;
        guard.clear();
        len
    }

    /// Evicts a cached provider after its configuration or credentials change.
    pub async fn invalidate_provider(&self, server_id: &str) {
        self.providers.write().await.remove(server_id);
        let mut archives = self.archive_cache.lock().await;
        archives.retain(|((sid, _), _)| sid != server_id);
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

    /// Replaces the active TV LAN pairing server (dropping any previous one).
    pub async fn set_pairing_server(&self, server: Arc<PairingServer>) {
        *self.pairing_server.lock().await = Some(server);
    }

    /// Cancels any previous transfer progress FFI stream task and returns a fresh cancellation receiver.
    pub fn reset_transfer_stream_cancel(&self) -> watch::Receiver<bool> {
        let (tx, rx) = watch::channel(false);
        if let Ok(mut guard) = self.transfer_stream_cancel.lock() {
            if let Some(prev) = guard.replace(tx) {
                let _ = prev.send(true);
            }
        }
        rx
    }

    /// Cancels any previous dir-update FFI stream task and returns a fresh cancellation receiver.
    pub fn reset_dir_stream_cancel(&self) -> watch::Receiver<bool> {
        let (tx, rx) = watch::channel(false);
        if let Ok(mut guard) = self.dir_stream_cancel.lock() {
            if let Some(prev) = guard.replace(tx) {
                let _ = prev.send(true);
            }
        }
        rx
    }

    /// Builds a driver for an ad-hoc configuration (used by "test connection").
    pub fn build_provider(config: &ServerConfig) -> CoreResult<Arc<dyn StorageProvider>> {
        match config.server_type {
            ServerType::OpenList => Ok(Arc::new(OpenListProvider::new(config.clone())?)),
            ServerType::WebDav => Ok(Arc::new(WebDavProvider::new(config.clone())?)),
        }
    }
}
