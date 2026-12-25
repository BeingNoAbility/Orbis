//! Sidecar runtime state and status snapshot builder.

use std::collections::VecDeque;
use std::path::Path;
use std::time::{Duration, Instant};

use super::config::{binary_path_in, data_dir_in, SidecarMeta};
use super::process::RunningProcess;
use crate::models::{LocalOpenListStatus, SidecarPhase};

pub(super) struct SidecarRuntime {
    pub(super) meta: SidecarMeta,
    pub(super) phase: SidecarPhase,
    pub(super) active_port: u16,
    pub(super) last_error: Option<String>,
    pub(super) logs: VecDeque<String>,
    pub(super) download_done_bytes: i64,
    pub(super) download_total_bytes: i64,
    pub(super) process: Option<RunningProcess>,
}

fn fresh_lan_ip(cache: &std::sync::Mutex<Option<(Instant, String)>>) -> String {
    const LAN_IP_TTL: Duration = Duration::from_secs(10);
    if let Ok(mut guard) = cache.lock() {
        if let Some((ts, ref ip)) = *guard {
            if ts.elapsed() < LAN_IP_TTL {
                return ip.clone();
            }
        }
        let ip = crate::storage::detect_lan_ip();
        *guard = Some((Instant::now(), ip.clone()));
        return ip;
    }
    crate::storage::detect_lan_ip()
}

pub(super) fn build_snapshot(
    root_dir: &Path,
    lan_ip_cache: &std::sync::Mutex<Option<(Instant, String)>>,
    rt: &SidecarRuntime,
    existing_5244_detected: bool,
) -> LocalOpenListStatus {
    let bin = binary_path_in(root_dir);
    let data = data_dir_in(root_dir);
    let port = rt.process.as_ref().map_or(rt.active_port, |p| p.port);
    let local_url = format!("http://127.0.0.1:{port}");
    let lan_url = if rt.meta.bind_lan && rt.phase != SidecarPhase::Downloading {
        let ip = fresh_lan_ip(lan_ip_cache);
        format!("http://{ip}:{port}")
    } else {
        String::new()
    };
    let installed = if rt.phase == SidecarPhase::Downloading {
        false
    } else {
        bin.is_file()
    };
    LocalOpenListStatus {
        supported: true,
        phase: rt.phase,
        installed,
        installed_version: rt.meta.installed_version.clone(),
        binary_path: bin.to_string_lossy().to_string(),
        data_dir: data.to_string_lossy().to_string(),
        port: i32::from(port),
        bind_lan: rt.meta.bind_lan,
        auto_start: rt.meta.auto_start,
        local_url,
        lan_url,
        mirror_prefix: rt.meta.mirror_prefix.clone(),
        existing_5244_detected,
        last_error: rt.last_error.clone(),
        recent_logs: rt.logs.iter().cloned().collect(),
        download_done_bytes: rt.download_done_bytes,
        download_total_bytes: rt.download_total_bytes,
    }
}
