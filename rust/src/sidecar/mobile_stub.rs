//! Zero-footprint stub on Mobile / TV platforms where local OpenList sidecar is disabled.

use std::path::PathBuf;

use tokio::sync::broadcast;

use super::DEFAULT_SIDECAR_PORT;
use crate::error::{CoreError, CoreResult};
use crate::models::{
    LocalOpenListConfigPatch, LocalOpenListStartResult, LocalOpenListStatus, SidecarPhase,
};

/// Zero-footprint stub on Mobile / TV platforms where local OpenList sidecar is disabled.
#[derive(Debug)]
pub struct SidecarManager {
    events: broadcast::Sender<LocalOpenListStatus>,
}

impl SidecarManager {
    pub fn new(_root_dir: PathBuf, _http: reqwest::Client) -> Self {
        let (events, _) = broadcast::channel(4);
        Self { events }
    }

    pub fn subscribe(&self) -> broadcast::Receiver<LocalOpenListStatus> {
        self.events.subscribe()
    }

    pub async fn status(&self) -> LocalOpenListStatus {
        LocalOpenListStatus {
            supported: false,
            phase: SidecarPhase::NotInstalled,
            installed: false,
            installed_version: String::new(),
            binary_path: String::new(),
            data_dir: String::new(),
            port: i32::from(DEFAULT_SIDECAR_PORT),
            bind_lan: false,
            auto_start: false,
            local_url: String::new(),
            lan_url: String::new(),
            mirror_prefix: String::new(),
            existing_5244_detected: false,
            last_error: None,
            recent_logs: Vec::new(),
            download_done_bytes: 0,
            download_total_bytes: 0,
        }
    }

    pub async fn install(&self, _mirror: Option<String>) -> CoreResult<LocalOpenListStatus> {
        Err(CoreError::Unsupported(
            "Local OpenList sidecar is only supported on Desktop platforms".to_string(),
        ))
    }

    pub async fn import_binary(&self, _source_path: &str) -> CoreResult<LocalOpenListStatus> {
        Err(CoreError::Unsupported(
            "Local OpenList sidecar is only supported on Desktop platforms".to_string(),
        ))
    }

    pub async fn start(&self) -> CoreResult<LocalOpenListStartResult> {
        Err(CoreError::Unsupported(
            "Local OpenList sidecar is only supported on Desktop platforms".to_string(),
        ))
    }

    pub async fn stop(&self) -> CoreResult<LocalOpenListStatus> {
        Ok(self.status().await)
    }

    pub async fn update_config(
        &self,
        _patch: LocalOpenListConfigPatch,
    ) -> CoreResult<LocalOpenListStatus> {
        Err(CoreError::Unsupported(
            "Local OpenList sidecar is only supported on Desktop platforms".to_string(),
        ))
    }

    pub async fn reset_admin_password(&self) -> CoreResult<String> {
        Err(CoreError::Unsupported(
            "Local OpenList sidecar is only supported on Desktop platforms".to_string(),
        ))
    }

    pub async fn uninstall(&self, _remove_data: bool) -> CoreResult<LocalOpenListStatus> {
        Ok(self.status().await)
    }
}
