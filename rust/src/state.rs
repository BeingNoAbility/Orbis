//! Process-wide application state.
//!
//! [`AppCore::init`] is an `async fn` on purpose: it captures the Tokio runtime
//! handle that flutter_rust_bridge is already driving, so even the *synchronous*
//! FFI entry point `subscribe_transfer_progress` can `spawn` onto a live reactor.
//! That is what prevents the classic `"no reactor running"` panic.

use std::path::Path;
use std::sync::{Arc, OnceLock};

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

    /// Builds the driver for a stored server id.
    pub async fn provider_for(&self, server_id: &str) -> CoreResult<Arc<dyn StorageProvider>> {
        let config = self
            .db
            .get_server(server_id)?
            .ok_or_else(|| CoreError::NotFound(format!("server {server_id}")))?;
        Self::build_provider(&config)
    }

    /// Builds a driver for an ad-hoc configuration (used by "test connection").
    pub fn build_provider(config: &ServerConfig) -> CoreResult<Arc<dyn StorageProvider>> {
        match config.server_type {
            ServerType::OpenList => Ok(Arc::new(OpenListProvider::new(config.clone())?)),
            ServerType::WebDav => Ok(Arc::new(WebDavProvider::new(config.clone())?)),
        }
    }
}
