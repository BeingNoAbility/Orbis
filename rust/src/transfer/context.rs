//! Shared context parameter objects for the transfer subsystem.

use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

use tokio::sync::broadcast;

use crate::db::Database;
use crate::models::{ServerConfig, TransferProgressEvent};
use crate::storage::provider::StorageProvider;
use crate::transfer::aimd::TaskControl;
use crate::transfer::limiter::SharedRateLimiter;
use crate::transfer::manager::TransferConfig;

/// Shared execution context passed to download, upload, and relay workers.
#[derive(Clone)]
pub(crate) struct TransferContext {
    pub(crate) db: Arc<Database>,
    pub(crate) control: Arc<TaskControl>,
    pub(crate) rate_limiter: Arc<SharedRateLimiter>,
    pub(crate) tx: broadcast::Sender<TransferProgressEvent>,
    pub(crate) task_id: String,
}

/// Parameters for executing a single download task.
pub(crate) struct DownloadRequest {
    pub(crate) http: reqwest::Client,
    pub(crate) config: TransferConfig,
    pub(crate) provider: Arc<dyn StorageProvider>,
    pub(crate) server_id: String,
    pub(crate) remote_path: String,
    pub(crate) local_path: String,
    pub(crate) max_concurrency: i32,
}

/// Parameters for executing a cross-site streaming relay task.
pub(crate) struct RelayRequest {
    pub(crate) http: reqwest::Client,
    pub(crate) staging_dir: PathBuf,
    pub(crate) src_server_id: String,
    pub(crate) src_provider: Arc<dyn StorageProvider>,
    pub(crate) dst_provider: Arc<dyn StorageProvider>,
    pub(crate) src_path: String,
    pub(crate) dst_path: String,
    pub(crate) move_source: bool,
}

/// Public parameters for enqueueing a cross-site relay on [`crate::transfer::manager::TransferManager`].
pub struct RelayParams {
    pub src_server: ServerConfig,
    pub dst_server: ServerConfig,
    pub src_provider: Arc<dyn StorageProvider>,
    pub dst_provider: Arc<dyn StorageProvider>,
    pub src_path: String,
    pub dst_path: String,
    pub move_source: bool,
}

impl std::fmt::Debug for RelayParams {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("RelayParams")
            .field("src_server", &self.src_server.id)
            .field("dst_server", &self.dst_server.id)
            .field("src_path", &self.src_path)
            .field("dst_path", &self.dst_path)
            .field("move_source", &self.move_source)
            .finish_non_exhaustive()
    }
}

/// Computes integer transfer throughput in bytes/second using overflow-safe integer math.
pub(crate) fn compute_speed_bps(delta_bytes: i64, elapsed: Duration) -> i64 {
    let millis = elapsed.as_millis().max(1);
    let delta_u128 = u128::try_from(delta_bytes.max(0)).unwrap_or(0);
    let bps = delta_u128.saturating_mul(1000) / millis;
    i64::try_from(bps).unwrap_or(i64::MAX)
}
