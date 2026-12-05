//! Process-wide application state.
//!
//! [`AppCore::init`] is an `async fn` on purpose: it captures the Tokio runtime
//! handle that flutter_rust_bridge is already driving, so even the *synchronous*
//! FFI entry point `subscribe_transfer_progress` can `spawn` onto a live reactor.
//! That is what prevents the classic `"no reactor running"` panic.

use std::collections::{HashMap, HashSet};
use std::path::Path;
use std::sync::{Arc, OnceLock};

use tokio::sync::{Mutex, RwLock};

use crate::db::Database;
use crate::error::{CoreError, CoreResult};
use crate::models::{ServerConfig, ServerType};
use crate::proxy::LocalProxyServer;
use crate::storage::openlist::OpenListProvider;
use crate::storage::provider::StorageProvider;
use crate::storage::webdav::WebDavProvider;
use crate::transfer::manager::TransferManager;

static APP_CORE: OnceLock<Arc<AppCore>> = OnceLock::new();

/// Everything the FFI layer needs, created once per process.
pub struct AppCore {
    pub runtime: tokio::runtime::Handle,
    pub db: Arc<Database>,
    pub transfers: Arc<TransferManager>,
    pub proxy: Arc<LocalProxyServer>,
    /// Cached providers keyed by `server_id` so JWT tokens and singleflight locks persist.
    providers: RwLock<HashMap<String, Arc<dyn StorageProvider>>>,
    /// Tracks active Stale-While-Revalidate background refreshes `(server_id, dir_path)`.
    swr_in_flight: Mutex<HashSet<(String, String)>>,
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
        let transfers = Arc::new(TransferManager::new(Arc::clone(&db), http));
        let proxy = Arc::new(LocalProxyServer::start(&runtime).await?);
        let core = Arc::new(Self {
            runtime,
            db,
            transfers,
            proxy,
            providers: RwLock::new(HashMap::new()),
            swr_in_flight: Mutex::new(HashSet::new()),
        });
        // `set` fails only if another thread won the race; both are equivalent.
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

    /// Returns a cached driver for `server_id`, building and caching it on first access.
    pub async fn provider_for(&self, server_id: &str) -> CoreResult<Arc<dyn StorageProvider>> {
        if let Some(cached) = self.providers.read().await.get(server_id).cloned() {
            return Ok(cached);
        }
        let config = self
            .db
            .get_server(server_id)?
            .ok_or_else(|| CoreError::NotFound(format!("server {server_id}")))?;
        let built = Self::build_provider(&config)?;
        let mut cache = self.providers.write().await;
        let entry = cache
            .entry(server_id.to_string())
            .or_insert_with(|| Arc::clone(&built));
        Ok(Arc::clone(entry))
    }

    /// Evicts a cached provider after its configuration or credentials change.
    pub async fn invalidate_provider(&self, server_id: &str) {
        self.providers.write().await.remove(server_id);
    }

    /// Marks `(server_id, dir_path)` as having a background SWR refresh in flight.
    /// Returns `true` if the caller acquired the slot, `false` if one is already running.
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

    /// Builds a driver for an ad-hoc configuration (used by "test connection").
    pub fn build_provider(config: &ServerConfig) -> CoreResult<Arc<dyn StorageProvider>> {
        match config.server_type {
            ServerType::OpenList => Ok(Arc::new(OpenListProvider::new(config.clone())?)),
            ServerType::WebDav => Ok(Arc::new(WebDavProvider::new(config.clone())?)),
        }
    }
}
