//! Storage protocol drivers.
//!
//! Both drivers implement [`provider::StorageProvider`] and share the same
//! `CoreError` mapping so the Flutter layer never has to know which protocol is
//! behind a site.

pub mod openlist;
pub mod provider;
pub mod smb;
pub mod webdav;

use std::sync::Arc;

use crate::error::{CoreError, CoreResult};
use crate::models::{ServerConfig, ServerType};

use self::openlist::OpenListProvider;
use self::provider::StorageProvider;
use self::smb::SmbProvider;
use self::webdav::WebDavProvider;

/// Builds the driver matching `config.server_type`.
pub fn build_provider(config: &ServerConfig) -> CoreResult<Arc<dyn StorageProvider>> {
    match config.server_type {
        ServerType::OpenList => Ok(Arc::new(OpenListProvider::new(config.clone())?)),
        ServerType::WebDav => Ok(Arc::new(WebDavProvider::new(config.clone())?)),
        ServerType::Smb => Ok(Arc::new(SmbProvider::new(config.clone())?)),
    }
}

/// Shared HTTP client used by every driver and by the transfer engine.
pub fn build_http_client(allow_insecure_tls: bool) -> CoreResult<reqwest::Client> {
    reqwest::Client::builder()
        .danger_accept_invalid_certs(allow_insecure_tls)
        .connect_timeout(std::time::Duration::from_secs(15))
        .user_agent(concat!("Orbis/", env!("CARGO_PKG_VERSION")))
        .build()
        .map_err(|e| CoreError::Network(format!("failed to build http client: {e}")))
}
