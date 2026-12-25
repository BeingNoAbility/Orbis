//! Internal domain modules powering the FFI facade in `crate::api::core_api`.
//!
//! Kept outside `crate::api` so `flutter_rust_bridge` binds exclusively to the
//! thin public FFI surface in `crate::api::core_api`, while each domain module
//! stays focused, independently testable, and offloads SQLite calls via
//! [`crate::db::Database::run_blocking`].

use std::sync::Arc;

use async_trait::async_trait;

use crate::error::{CoreError, CoreResult};
use crate::models::ResolvedStream;
use crate::state::AppCore;
use crate::storage::provider::StorageProvider;

pub(crate) mod fs_api;
pub(crate) mod media_api;
pub(crate) mod server_api;
pub(crate) mod transfer_api;

pub(crate) struct ProviderStreamResolver {
    pub(crate) provider: Arc<dyn StorageProvider>,
    pub(crate) path: String,
    pub(crate) password: Option<String>,
}

#[async_trait]
impl crate::proxy::StreamResolver for ProviderStreamResolver {
    async fn resolve(&self) -> CoreResult<ResolvedStream> {
        self.provider
            .resolve_stream(&self.path, self.password.as_deref())
            .await
    }
}

pub(crate) fn core() -> CoreResult<Arc<AppCore>> {
    AppCore::global()
}

pub(crate) fn require_id(value: &str, label: &str) -> CoreResult<()> {
    if value.trim().is_empty() {
        return Err(CoreError::InvalidArgument(format!(
            "{label} must not be empty"
        )));
    }
    Ok(())
}
