//! Desktop On-Demand OpenList Sidecar Engine (`SidecarManager`).
//!
//! Architectural boundaries:
//! - Strictly Desktop-only (`Windows` / `macOS` / `Linux`). On Android and iOS
//!   this module compiles down to a zero-dependency stub returning `Unsupported`
//!   so mobile APK/IPA footprints grow by 0 bytes.
//! - OpenList binaries are **never bundled** in Orbis installers; they are
//!   downloaded on demand from official GitHub Releases (with optional mirror
//!   prefix & manual local binary import), MD5-verified, and run as an isolated
//!   external child process speaking standard HTTP REST.
//! - Zero-orphan OS guards ensure the sidecar shuts down cleanly if Orbis exits
//!   or crashes (`JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE` on Windows,
//!   `PR_SET_PDEATHSIG` on Linux, and explicit lifecycle shutdown + PID cleanup
//!   on macOS).

use std::path::{Path, PathBuf};
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
use std::sync::Arc;

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
use serde::{Deserialize, Serialize};
use tokio::sync::broadcast;

use crate::error::{CoreError, CoreResult};
use crate::models::{
    LocalOpenListConfigPatch, LocalOpenListStartResult, LocalOpenListStatus, SidecarPhase,
};

/// Default managed listening port (deliberately avoids `5244` so we never clash
/// with an existing user-installed OpenList/AList instance).
pub const DEFAULT_SIDECAR_PORT: u16 = 15244;
/// Upper bound (inclusive) when auto-probing for an available port.
pub const MAX_SIDECAR_PORT: u16 = 15299;
/// Default GitHub Releases API base for official OpenList builds.
pub const DEFAULT_RELEASE_API_BASE: &str = "https://api.github.com/repos/OpenListTeam/OpenList";
/// Default GitHub Releases web download base (used for mirror fallback when API is blocked).
pub const DEFAULT_RELEASE_DOWNLOAD_BASE: &str =
    "https://github.com/OpenListTeam/OpenList/releases/latest/download";

/// Maps `(std::env::consts::OS, std::env::consts::ARCH)` to the exact official
/// OpenList GitHub Release archive filename.
pub fn release_asset_name(os: &str, arch: &str) -> CoreResult<&'static str> {
    match (os, arch) {
        ("linux", "x86_64") => Ok("openlist-linux-amd64.tar.gz"),
        ("linux", "aarch64") => Ok("openlist-linux-arm64.tar.gz"),
        ("macos", "x86_64") => Ok("openlist-darwin-amd64.tar.gz"),
        ("macos", "aarch64") => Ok("openlist-darwin-arm64.tar.gz"),
        ("windows", "x86_64") => Ok("openlist-windows-amd64.zip"),
        ("windows", "aarch64") => Ok("openlist-windows-arm64.zip"),
        _ => Err(CoreError::Unsupported(format!(
            "Local OpenList sidecar is unsupported on {os}/{arch}"
        ))),
    }
}

/// Applies an optional user-configured download mirror prefix to a raw GitHub URL.
///
/// Supports both template syntax (`https://mirror.example/proxy?url={url}`) and
/// standard path-prefix mirrors (`https://ghproxy.example/`).
pub fn apply_mirror_prefix(raw_url: &str, mirror_prefix: &str) -> String {
    let prefix = mirror_prefix.trim();
    if prefix.is_empty() {
        return raw_url.to_string();
    }
    if prefix.contains("{url}") {
        return prefix.replace("{url}", raw_url);
    }
    if prefix.ends_with('/') {
        format!("{prefix}{raw_url}")
    } else {
        format!("{prefix}/{raw_url}")
    }
}

/// Parses OpenList's `md5.txt` format (`<32-hex>  ./<filename>`) for `asset_name`.
pub fn parse_md5_for_asset(md5_txt: &str, asset_name: &str) -> Option<String> {
    parse_hex_checksum_for_asset(md5_txt, asset_name, 32)
}

/// Parses standard `sha256.txt` / `checksums.txt` (`<64-hex>  ./<filename>`) for `asset_name`.
pub fn parse_sha256_for_asset(sha256_txt: &str, asset_name: &str) -> Option<String> {
    parse_hex_checksum_for_asset(sha256_txt, asset_name, 64)
}

fn parse_hex_checksum_for_asset(txt: &str, asset_name: &str, hex_len: usize) -> Option<String> {
    let target = asset_name.trim().to_ascii_lowercase();
    for line in txt.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        let mut parts = trimmed.split_whitespace();
        let hash = parts.next()?;
        let raw_file = match parts.next() {
            Some(f) => f.trim_start_matches('*'),
            None => continue,
        };
        let basename = raw_file
            .rsplit(['/', '\\'])
            .next()
            .unwrap_or(raw_file)
            .to_ascii_lowercase();
        if basename == target
            && hash.len() == hex_len
            && hash.bytes().all(|b| b.is_ascii_hexdigit())
        {
            return Some(hash.to_ascii_lowercase());
        }
    }
    None
}

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
enum ExpectedChecksum {
    Sha256(String),
    Md5(String),
}

/// Generates a 20-character high-entropy alphanumeric admin password safe for
/// CLI arguments, JSON payloads, and OS Keychains.
pub fn generate_admin_password() -> String {
    const ALPHABET: &[u8] = b"ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789";
    let mut bytes = [0u8; 32];
    bytes[..16].copy_from_slice(uuid::Uuid::new_v4().as_bytes());
    bytes[16..].copy_from_slice(uuid::Uuid::new_v4().as_bytes());
    bytes
        .iter()
        .take(20)
        .map(|b| ALPHABET[(*b as usize) % ALPHABET.len()] as char)
        .collect()
}

/// Extracts a concise version string (e.g. `v4.2.10`) from `openlist version` output.
pub fn extract_version_from_output(output: &str) -> Option<String> {
    for line in output.lines() {
        let trimmed = line.trim();
        if let Some(rest) = trimmed
            .strip_prefix("Version:")
            .or_else(|| trimmed.strip_prefix("version:"))
        {
            let v = rest.trim();
            if !v.is_empty() {
                return Some(v.to_string());
            }
        }
    }
    for token in output.split_whitespace() {
        let cleaned =
            token.trim_matches(|c: char| !c.is_ascii_alphanumeric() && c != '.' && c != '-');
        if cleaned.starts_with('v')
            && cleaned.len() >= 4
            && cleaned[1..]
                .chars()
                .next()
                .is_some_and(|c| c.is_ascii_digit())
            && cleaned.contains('.')
        {
            return Some(cleaned.to_string());
        }
    }
    None
}

/// Surgically updates ONLY `scheme.address` and `scheme.http_port` in OpenList's
/// `data/config.json`, preserving every other user or server setting verbatim.
pub fn patch_openlist_config(config_path: &Path, address: &str, http_port: u16) -> CoreResult<()> {
    let mut root: serde_json::Value = if config_path.exists() {
        let raw = std::fs::read_to_string(config_path)
            .map_err(|e| CoreError::Io(format!("failed reading {}: {e}", config_path.display())))?;
        serde_json::from_str(&raw).unwrap_or_else(|_| serde_json::json!({}))
    } else {
        serde_json::json!({})
    };

    if !root.is_object() {
        root = serde_json::json!({});
    }
    let obj = root
        .as_object_mut()
        .ok_or_else(|| CoreError::Io("config.json root must be object".to_string()))?;
    let scheme = obj
        .entry("scheme".to_string())
        .or_insert_with(|| serde_json::json!({}));
    if !scheme.is_object() {
        *scheme = serde_json::json!({});
    }
    if let Some(scheme_obj) = scheme.as_object_mut() {
        scheme_obj.insert(
            "address".to_string(),
            serde_json::Value::String(address.to_string()),
        );
        scheme_obj.insert(
            "http_port".to_string(),
            serde_json::Value::Number(serde_json::Number::from(http_port)),
        );
    }

    if let Some(parent) = config_path.parent() {
        std::fs::create_dir_all(parent)
            .map_err(|e| CoreError::Io(format!("failed creating {}: {e}", parent.display())))?;
    }
    let serialized = serde_json::to_string_pretty(&root)
        .map_err(|e| CoreError::Io(format!("failed serializing config.json: {e}")))?;
    let tmp = config_path.with_extension("json.tmp");
    std::fs::write(&tmp, serialized)
        .map_err(|e| CoreError::Io(format!("failed writing {}: {e}", tmp.display())))?;
    std::fs::rename(&tmp, config_path)
        .map_err(|e| CoreError::Io(format!("failed replacing {}: {e}", config_path.display())))?;
    Ok(())
}

/// Finds an available TCP port on `127.0.0.1` starting with `preferred`, falling back to
/// `DEFAULT_SIDECAR_PORT..=MAX_SIDECAR_PORT`.
pub fn find_available_port(preferred: u16) -> CoreResult<u16> {
    find_available_port_on(preferred, "127.0.0.1")
}

/// Finds an available TCP port on `bind_addr` (e.g. `"0.0.0.0"` when `bind_lan = true`,
/// or `"127.0.0.1"` for loopback-only), starting with `preferred`.
pub fn find_available_port_on(preferred: u16, bind_addr: &str) -> CoreResult<u16> {
    let clamped = preferred.clamp(1024, 65000);
    if std::net::TcpListener::bind((bind_addr, clamped)).is_ok() {
        return Ok(clamped);
    }
    for candidate in DEFAULT_SIDECAR_PORT..=MAX_SIDECAR_PORT {
        if candidate == clamped {
            continue;
        }
        if std::net::TcpListener::bind((bind_addr, candidate)).is_ok() {
            return Ok(candidate);
        }
    }
    Err(CoreError::Io(format!(
        "no available port found near {clamped} on {bind_addr}"
    )))
}

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
fn detect_lan_ip() -> String {
    crate::storage::detect_lan_ip()
}

/// Persisted metadata stored in `<sidecar_root>/sidecar_meta.json` (never holds passwords).
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
#[derive(Debug, Clone, Serialize, Deserialize)]
struct SidecarMeta {
    #[serde(default = "default_port")]
    preferred_port: u16,
    #[serde(default)]
    bind_lan: bool,
    #[serde(default = "default_auto_start")]
    auto_start: bool,
    #[serde(default)]
    installed_version: String,
    #[serde(default)]
    mirror_prefix: String,
    #[serde(default)]
    initialized: bool,
}

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
fn default_port() -> u16 {
    DEFAULT_SIDECAR_PORT
}

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
fn default_auto_start() -> bool {
    true
}

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
impl Default for SidecarMeta {
    fn default() -> Self {
        Self {
            preferred_port: DEFAULT_SIDECAR_PORT,
            bind_lan: false,
            auto_start: true,
            installed_version: String::new(),
            mirror_prefix: String::new(),
            initialized: false,
        }
    }
}

// =============================================================================
// DESKTOP IMPLEMENTATION (Windows / macOS / Linux)
// =============================================================================

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
mod desktop_impl {
    use super::*;
    use std::collections::VecDeque;
    use std::io::Read;
    use std::process::Stdio;
    use std::time::{Duration, Instant};

    use futures_util::StreamExt;
    use md5::{Digest, Md5};
    use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
    use tokio::process::{Child, Command};
    use tokio::sync::Mutex;

    const MAX_LOG_LINES: usize = 200;

    #[cfg(target_os = "windows")]
    struct WinJobHandle(*mut core::ffi::c_void);
    #[cfg(target_os = "windows")]
    unsafe impl Send for WinJobHandle {}
    #[cfg(target_os = "windows")]
    unsafe impl Sync for WinJobHandle {}
    #[cfg(target_os = "windows")]
    impl Drop for WinJobHandle {
        fn drop(&mut self) {
            if !self.0.is_null() {
                unsafe {
                    windows_sys::Win32::Foundation::CloseHandle(self.0);
                }
            }
        }
    }

    struct RunningProcess {
        child: Child,
        port: u16,
        #[cfg(target_os = "windows")]
        _job: Option<WinJobHandle>,
    }

    struct SidecarRuntime {
        meta: SidecarMeta,
        phase: SidecarPhase,
        active_port: u16,
        last_error: Option<String>,
        logs: VecDeque<String>,
        download_done_bytes: i64,
        download_total_bytes: i64,
        process: Option<RunningProcess>,
    }

    /// Process-wide manager for the Desktop on-demand Local OpenList sidecar.
    pub struct SidecarManager {
        root_dir: PathBuf,
        http: reqwest::Client,
        release_api_base: String,
        release_download_base: String,
        op_lock: Mutex<()>,
        state: Arc<Mutex<SidecarRuntime>>,
        events: broadcast::Sender<LocalOpenListStatus>,
        cached_lan_ip: std::sync::Mutex<Option<(Instant, String)>>,
        probe_5244_cache: Mutex<Option<(Instant, bool)>>,
    }

    impl std::fmt::Debug for SidecarManager {
        fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            f.debug_struct("SidecarManager")
                .field("root_dir", &self.root_dir)
                .finish_non_exhaustive()
        }
    }

    impl Drop for SidecarManager {
        fn drop(&mut self) {
            if let Ok(mut guard) = self.state.try_lock() {
                if let Some(mut proc) = guard.process.take() {
                    let _ = proc.child.start_kill();
                }
            }
        }
    }

    impl SidecarManager {
        /// Creates a new manager rooted at `<app_data>/sidecar/openlist`.
        pub fn new(root_dir: PathBuf, http: reqwest::Client) -> Self {
            Self::with_release_endpoints(
                root_dir,
                http,
                DEFAULT_RELEASE_API_BASE.to_string(),
                DEFAULT_RELEASE_DOWNLOAD_BASE.to_string(),
            )
        }

        /// Creates a manager with custom release endpoints (used by offline integration tests).
        pub fn with_release_endpoints(
            root_dir: PathBuf,
            http: reqwest::Client,
            release_api_base: String,
            release_download_base: String,
        ) -> Self {
            let meta = load_meta(&root_dir);
            let bin_path = binary_path_in(&root_dir);
            let installed = bin_path.is_file();
            let phase = if installed {
                SidecarPhase::Stopped
            } else {
                SidecarPhase::NotInstalled
            };
            let active_port = meta.preferred_port;
            let (events, _) = broadcast::channel(64);
            Self {
                root_dir,
                http,
                release_api_base,
                release_download_base,
                op_lock: Mutex::new(()),
                state: Arc::new(Mutex::new(SidecarRuntime {
                    meta,
                    phase,
                    active_port,
                    last_error: None,
                    logs: VecDeque::with_capacity(MAX_LOG_LINES),
                    download_done_bytes: 0,
                    download_total_bytes: 0,
                    process: None,
                })),
                events,
                cached_lan_ip: std::sync::Mutex::new(None),
                probe_5244_cache: Mutex::new(None),
            }
        }

        /// Subscribes to live status snapshots (downloads, starts, logs, stops).
        pub fn subscribe(&self) -> broadcast::Receiver<LocalOpenListStatus> {
            self.events.subscribe()
        }

        /// Returns the current live status (also refreshing child liveness & `5244` detection).
        pub async fn status(&self) -> LocalOpenListStatus {
            self.refresh_process_liveness().await;
            let existing_5244 = self.probe_existing_5244().await;
            let guard = self.state.lock().await;
            self.build_snapshot(&guard, existing_5244)
        }

        /// Downloads the official OpenList release for the host OS/arch, verifies
        /// MD5 integrity, and atomically installs the binary.
        pub async fn install(
            &self,
            mirror_override: Option<String>,
        ) -> CoreResult<LocalOpenListStatus> {
            let _op = self.op_lock.lock().await;
            let asset_name = release_asset_name(std::env::consts::OS, std::env::consts::ARCH)?;

            // Stop running instance before replacing the binary on disk (mandatory on Windows).
            self.stop_locked().await;

            let mirror = {
                let mut guard = self.state.lock().await;
                if let Some(m) = mirror_override {
                    guard.meta.mirror_prefix = m.trim().to_string();
                    let _ = save_meta(&self.root_dir, &guard.meta);
                }
                guard.phase = SidecarPhase::Downloading;
                guard.last_error = None;
                guard.download_done_bytes = 0;
                guard.download_total_bytes = 0;
                let snap = self.build_snapshot(&guard, false);
                let _ = self.events.send(snap);
                guard.meta.mirror_prefix.clone()
            };

            let result = self.download_and_extract_locked(asset_name, &mirror).await;
            match result {
                Ok(version) => {
                    let mut guard = self.state.lock().await;
                    guard.meta.installed_version = version;
                    let _ = save_meta(&self.root_dir, &guard.meta);
                    guard.phase = SidecarPhase::Stopped;
                    guard.last_error = None;
                    let snap = self.build_snapshot(&guard, false);
                    let _ = self.events.send(snap.clone());
                    Ok(snap)
                }
                Err(err) => {
                    let mut guard = self.state.lock().await;
                    guard.phase = if binary_path_in(&self.root_dir).is_file() {
                        SidecarPhase::Stopped
                    } else {
                        SidecarPhase::Error
                    };
                    guard.last_error = Some(err.to_string());
                    let snap = self.build_snapshot(&guard, false);
                    let _ = self.events.send(snap);
                    Err(err)
                }
            }
        }

        /// Imports a user-supplied local `openlist` executable or `.tar.gz`/`.zip` archive.
        pub async fn import_binary(&self, source_path: &str) -> CoreResult<LocalOpenListStatus> {
            let _op = self.op_lock.lock().await;
            let src = PathBuf::from(source_path.trim());
            if !src.is_file() {
                return Err(CoreError::InvalidArgument(format!(
                    "file does not exist: {}",
                    src.display()
                )));
            }

            self.stop_locked().await;
            {
                let mut guard = self.state.lock().await;
                guard.phase = SidecarPhase::Extracting;
                guard.last_error = None;
                let _ = self.events.send(self.build_snapshot(&guard, false));
            }

            let target_bin = binary_path_in(&self.root_dir);
            if let Some(parent) = target_bin.parent() {
                std::fs::create_dir_all(parent)
                    .map_err(|e| CoreError::Io(format!("failed creating bin dir: {e}")))?;
            }

            let lower = src
                .file_name()
                .and_then(|s| s.to_str())
                .unwrap_or("")
                .to_ascii_lowercase();
            let src_bg = src.clone();
            let target_bg = target_bin.clone();
            let install_res = tokio::task::spawn_blocking(move || {
                if lower.ends_with(".tar.gz") || lower.ends_with(".tgz") {
                    extract_tar_gz_binary(&src_bg, &target_bg)
                } else if lower.ends_with(".zip") {
                    extract_zip_binary(&src_bg, &target_bg)
                } else {
                    copy_raw_binary(&src_bg, &target_bg)
                }
            })
            .await
            .map_err(|e| CoreError::Io(format!("sidecar import task panicked: {e}")))?;

            if let Err(err) = install_res {
                let mut guard = self.state.lock().await;
                guard.phase = SidecarPhase::Error;
                guard.last_error = Some(err.to_string());
                let _ = self.events.send(self.build_snapshot(&guard, false));
                return Err(err);
            }

            let version = probe_binary_version(&target_bin)
                .await
                .unwrap_or_else(|_| "custom".to_string());
            let mut guard = self.state.lock().await;
            guard.meta.installed_version = version;
            let _ = save_meta(&self.root_dir, &guard.meta);
            guard.phase = SidecarPhase::Stopped;
            guard.last_error = None;
            let snap = self.build_snapshot(&guard, false);
            let _ = self.events.send(snap.clone());
            Ok(snap)
        }

        /// Starts the managed OpenList child process, performing first-time password
        /// initialization when needed, patching `config.json`, and waiting for HTTP readiness.
        pub async fn start(&self) -> CoreResult<LocalOpenListStartResult> {
            let _op = self.op_lock.lock().await;
            self.start_locked().await
        }

        /// Gracefully stops the running OpenList child process.
        pub async fn stop(&self) -> CoreResult<LocalOpenListStatus> {
            let _op = self.op_lock.lock().await;
            self.stop_locked().await;
            let existing_5244 = self.probe_existing_5244().await;
            let guard = self.state.lock().await;
            Ok(self.build_snapshot(&guard, existing_5244))
        }

        /// Applies config updates (`preferred_port`, `bind_lan`, `auto_start`, `mirror_prefix`),
        /// smoothly restarting OpenList if it is currently running and network settings changed.
        pub async fn update_config(
            &self,
            patch: LocalOpenListConfigPatch,
        ) -> CoreResult<LocalOpenListStatus> {
            let _op = self.op_lock.lock().await;
            self.refresh_process_liveness().await;

            let (needs_restart, was_running) = {
                let mut guard = self.state.lock().await;
                let running = guard.process.is_some();
                let mut net_changed = false;
                if let Some(p) = patch.preferred_port {
                    let clamped = (p.clamp(1024, 65000)) as u16;
                    if guard.meta.preferred_port != clamped {
                        guard.meta.preferred_port = clamped;
                        if !running {
                            guard.active_port = clamped;
                        }
                        net_changed = true;
                    }
                }
                if let Some(lan) = patch.bind_lan {
                    if guard.meta.bind_lan != lan {
                        guard.meta.bind_lan = lan;
                        net_changed = true;
                    }
                }
                if let Some(auto) = patch.auto_start {
                    guard.meta.auto_start = auto;
                }
                if let Some(mirror) = patch.mirror_prefix {
                    guard.meta.mirror_prefix = mirror.trim().to_string();
                }
                save_meta(&self.root_dir, &guard.meta)?;
                (running && net_changed, running)
            };

            if needs_restart && was_running {
                self.stop_locked().await;
                let started = self.start_locked().await?;
                return Ok(started.status);
            }

            let existing_5244 = self.probe_existing_5244().await;
            let guard = self.state.lock().await;
            let snap = self.build_snapshot(&guard, existing_5244);
            let _ = self.events.send(snap.clone());
            Ok(snap)
        }

        /// Resets the managed OpenList `admin` password to a fresh random 20-char
        /// alphanumeric secret (stopping briefly to avoid SQLite locks, then
        /// restarting if it was running) and returns the new password for OS Keychain.
        pub async fn reset_admin_password(&self) -> CoreResult<String> {
            let _op = self.op_lock.lock().await;
            let bin = binary_path_in(&self.root_dir);
            if !bin.is_file() {
                return Err(CoreError::NotFound(
                    "OpenList binary is not installed".to_string(),
                ));
            }
            self.refresh_process_liveness().await;
            let was_running = self.state.lock().await.process.is_some();
            if was_running {
                self.stop_locked().await;
            }
            let data_dir = data_dir_in(&self.root_dir);
            std::fs::create_dir_all(&data_dir)
                .map_err(|e| CoreError::Io(format!("failed creating data dir: {e}")))?;

            let new_pwd = generate_admin_password();
            run_admin_set(&bin, &data_dir, &new_pwd).await?;
            {
                let mut guard = self.state.lock().await;
                guard.meta.initialized = true;
                let _ = save_meta(&self.root_dir, &guard.meta);
            }
            if was_running {
                let _ = self.start_locked().await?;
            }
            Ok(new_pwd)
        }

        /// Stops and removes the managed OpenList binary (and optionally `data/`).
        pub async fn uninstall(&self, remove_data: bool) -> CoreResult<LocalOpenListStatus> {
            let _op = self.op_lock.lock().await;
            self.stop_locked().await;

            let bin = binary_path_in(&self.root_dir);
            let data_dir = data_dir_in(&self.root_dir);
            tokio::task::spawn_blocking(move || -> CoreResult<()> {
                if bin.exists() {
                    std::fs::remove_file(&bin)
                        .map_err(|e| CoreError::Io(format!("failed removing binary: {e}")))?;
                }
                if remove_data && data_dir.exists() {
                    std::fs::remove_dir_all(&data_dir)
                        .map_err(|e| CoreError::Io(format!("failed removing data dir: {e}")))?;
                }
                Ok(())
            })
            .await
            .map_err(|e| CoreError::Io(format!("sidecar uninstall task panicked: {e}")))??;

            let mut guard = self.state.lock().await;
            guard.meta.installed_version.clear();
            if remove_data {
                guard.meta.initialized = false;
            }
            let _ = save_meta(&self.root_dir, &guard.meta);
            guard.phase = SidecarPhase::NotInstalled;
            guard.last_error = None;
            guard.logs.clear();
            guard.download_done_bytes = 0;
            guard.download_total_bytes = 0;
            let snap = self.build_snapshot(&guard, false);
            let _ = self.events.send(snap.clone());
            Ok(snap)
        }

        async fn start_locked(&self) -> CoreResult<LocalOpenListStartResult> {
            self.refresh_process_liveness().await;
            {
                let guard = self.state.lock().await;
                if guard.process.is_some() && guard.phase == SidecarPhase::Running {
                    return Ok(LocalOpenListStartResult {
                        status: self.build_snapshot(&guard, false),
                        initial_admin_password: None,
                    });
                }
            }

            let bin = binary_path_in(&self.root_dir);
            if !bin.is_file() {
                return Err(CoreError::NotFound(
                    "OpenList binary is not installed yet".to_string(),
                ));
            }
            let data_dir = data_dir_in(&self.root_dir);
            std::fs::create_dir_all(&data_dir)
                .map_err(|e| CoreError::Io(format!("failed creating data dir: {e}")))?;

            let (preferred_port, bind_lan, needs_init) = {
                let mut guard = self.state.lock().await;
                guard.phase = SidecarPhase::Starting;
                guard.last_error = None;
                let _ = self.events.send(self.build_snapshot(&guard, false));
                let init_needed = !guard.meta.initialized || !data_dir.join("data.db").exists();
                (guard.meta.preferred_port, guard.meta.bind_lan, init_needed)
            };

            let bind_addr = if bind_lan { "0.0.0.0" } else { "127.0.0.1" };
            let port = find_available_port_on(preferred_port, bind_addr)?;

            let mut initial_password: Option<String> = None;
            if needs_init {
                let pwd = generate_admin_password();
                if let Err(err) = run_admin_set(&bin, &data_dir, &pwd).await {
                    let mut guard = self.state.lock().await;
                    guard.phase = SidecarPhase::Error;
                    guard.last_error = Some(err.to_string());
                    let _ = self.events.send(self.build_snapshot(&guard, false));
                    return Err(err);
                }
                initial_password = Some(pwd);
            }

            patch_openlist_config(&data_dir.join("config.json"), bind_addr, port)?;

            let mut cmd = Command::new(&bin);
            cmd.arg("server")
                .arg("--data")
                .arg(&data_dir)
                .arg("--log-std")
                .current_dir(&self.root_dir)
                .stdin(Stdio::null())
                .stdout(Stdio::piped())
                .stderr(Stdio::piped())
                .kill_on_drop(true);

            #[cfg(target_os = "windows")]
            {
                const CREATE_NO_WINDOW: u32 = 0x0800_0000;
                cmd.creation_flags(CREATE_NO_WINDOW);
            }

            #[cfg(target_os = "linux")]
            {
                let parent_pid = unsafe { libc::getpid() };
                // SAFETY: `prctl` and `getppid` are async-signal-safe syscalls.
                unsafe {
                    cmd.pre_exec(move || {
                        libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGTERM);
                        if libc::getppid() != parent_pid {
                            libc::_exit(1);
                        }
                        Ok(())
                    });
                }
            }

            let mut child = cmd
                .spawn()
                .map_err(|e| CoreError::Io(format!("failed spawning OpenList sidecar: {e}")))?;

            #[cfg(target_os = "windows")]
            let job = attach_win_job_object(&child);

            if let Some(stdout) = child.stdout.take() {
                spawn_log_reader(Arc::clone(&self.state), stdout);
            }
            if let Some(stderr) = child.stderr.take() {
                spawn_log_reader(Arc::clone(&self.state), stderr);
            }

            {
                let mut guard = self.state.lock().await;
                guard.active_port = port;
                guard.process = Some(RunningProcess {
                    child,
                    port,
                    #[cfg(target_os = "windows")]
                    _job: job,
                });
            }

            // Wait for OpenList HTTP readiness (15s timeout, aborting immediately on early crash).
            let probe_url = format!("http://127.0.0.1:{port}/api/public/settings");
            let deadline = Instant::now() + Duration::from_secs(15);
            let mut ready = false;
            while Instant::now() < deadline {
                // Check if process exited prematurely.
                let exited = {
                    let mut guard = self.state.lock().await;
                    if let Some(proc) = guard.process.as_mut() {
                        match proc.child.try_wait() {
                            Ok(Some(status)) => {
                                guard.process = None;
                                Some(status)
                            }
                            _ => None,
                        }
                    } else {
                        None
                    }
                };
                if let Some(exit_status) = exited {
                    let tail = self.recent_log_tail(6).await;
                    let msg = if tail.is_empty() {
                        format!("OpenList exited prematurely ({exit_status})")
                    } else {
                        format!("OpenList exited prematurely ({exit_status}): {tail}")
                    };
                    let mut guard = self.state.lock().await;
                    guard.phase = SidecarPhase::Error;
                    guard.last_error = Some(msg.clone());
                    let _ = self.events.send(self.build_snapshot(&guard, false));
                    return Err(CoreError::Io(msg));
                }

                if let Ok(resp) = self
                    .http
                    .get(&probe_url)
                    .timeout(Duration::from_millis(600))
                    .send()
                    .await
                {
                    if resp.status().is_success() {
                        ready = true;
                        break;
                    }
                }
                tokio::time::sleep(Duration::from_millis(150)).await;
            }

            if !ready {
                self.stop_locked().await;
                let tail = self.recent_log_tail(6).await;
                let msg = if tail.is_empty() {
                    format!("OpenList did not become ready on port {port} within 15s")
                } else {
                    format!("OpenList startup timed out on port {port}: {tail}")
                };
                let mut guard = self.state.lock().await;
                guard.phase = SidecarPhase::Error;
                guard.last_error = Some(msg.clone());
                let _ = self.events.send(self.build_snapshot(&guard, false));
                return Err(CoreError::Io(msg));
            }

            let needs_version_probe = self.state.lock().await.meta.installed_version.is_empty();
            let probed_version = if needs_version_probe {
                probe_binary_version(&bin).await.ok()
            } else {
                None
            };
            let snap = {
                let mut guard = self.state.lock().await;
                guard.meta.initialized = true;
                if let Some(v) = probed_version {
                    guard.meta.installed_version = v;
                }
                let _ = save_meta(&self.root_dir, &guard.meta);
                guard.phase = SidecarPhase::Running;
                guard.last_error = None;
                let s = self.build_snapshot(&guard, false);
                let _ = self.events.send(s.clone());
                s
            };

            Ok(LocalOpenListStartResult {
                status: snap,
                initial_admin_password: initial_password,
            })
        }

        async fn stop_locked(&self) {
            let mut proc_opt = {
                let mut guard = self.state.lock().await;
                guard.process.take()
            };
            if let Some(ref mut proc) = proc_opt {
                #[cfg(target_os = "linux")]
                if let Some(pid) = proc.child.id() {
                    // Attempt graceful SIGTERM directly via libc (no subprocess spawn).
                    unsafe {
                        libc::kill(pid as libc::pid_t, libc::SIGTERM);
                    }
                    let _ =
                        tokio::time::timeout(Duration::from_millis(2200), proc.child.wait()).await;
                }
                #[cfg(all(unix, not(target_os = "linux")))]
                if let Some(pid) = proc.child.id() {
                    // Attempt graceful SIGTERM first so OpenList flushes SQLite cleanly.
                    let _ = Command::new("kill")
                        .arg("-TERM")
                        .arg(pid.to_string())
                        .stdin(Stdio::null())
                        .stdout(Stdio::null())
                        .stderr(Stdio::null())
                        .status()
                        .await;
                    let _ =
                        tokio::time::timeout(Duration::from_millis(2200), proc.child.wait()).await;
                }
                if matches!(proc.child.try_wait(), Ok(None)) {
                    let _ = proc.child.kill().await;
                    let _ = proc.child.wait().await;
                }
            }
            let mut guard = self.state.lock().await;
            guard.phase = if binary_path_in(&self.root_dir).is_file() {
                SidecarPhase::Stopped
            } else {
                SidecarPhase::NotInstalled
            };
            let _ = self.events.send(self.build_snapshot(&guard, false));
        }

        async fn refresh_process_liveness(&self) {
            let mut guard = self.state.lock().await;
            if let Some(proc) = guard.process.as_mut() {
                if let Ok(Some(exit_status)) = proc.child.try_wait() {
                    guard.process = None;
                    if guard.phase == SidecarPhase::Running {
                        guard.phase = SidecarPhase::Stopped;
                        if !exit_status.success() {
                            guard.last_error =
                                Some(format!("OpenList process exited ({exit_status})"));
                        }
                        let _ = self.events.send(self.build_snapshot(&guard, false));
                    }
                }
            }
        }

        async fn probe_existing_5244(&self) -> bool {
            let active_port = self.state.lock().await.active_port;
            if active_port == 5244 {
                return false;
            }
            {
                let cache = self.probe_5244_cache.lock().await;
                if let Some((ts, cached)) = *cache {
                    if ts.elapsed() < Duration::from_secs(2) {
                        return cached;
                    }
                }
            }
            let detected = match self
                .http
                .get("http://127.0.0.1:5244/api/public/settings")
                .timeout(Duration::from_millis(350))
                .send()
                .await
            {
                Ok(resp) if resp.status().is_success() => resp
                    .text()
                    .await
                    .map(|body| body.contains("\"code\":200"))
                    .unwrap_or(false),
                _ => false,
            };
            *self.probe_5244_cache.lock().await = Some((Instant::now(), detected));
            detected
        }

        async fn recent_log_tail(&self, count: usize) -> String {
            let guard = self.state.lock().await;
            guard
                .logs
                .iter()
                .rev()
                .take(count)
                .cloned()
                .collect::<Vec<_>>()
                .into_iter()
                .rev()
                .collect::<Vec<_>>()
                .join(" | ")
        }

        async fn fetch_checksum_from_url(
            &self,
            url: &str,
            asset_name: &str,
            is_sha256: bool,
        ) -> Option<ExpectedChecksum> {
            let resp = self
                .http
                .get(url)
                .timeout(Duration::from_secs(15))
                .send()
                .await
                .ok()?;
            if !resp.status().is_success() {
                return None;
            }
            let txt = resp.text().await.ok()?;
            if is_sha256 {
                parse_sha256_for_asset(&txt, asset_name).map(ExpectedChecksum::Sha256)
            } else {
                parse_md5_for_asset(&txt, asset_name).map(ExpectedChecksum::Md5)
            }
        }

        async fn download_and_extract_locked(
            &self,
            asset_name: &str,
            mirror: &str,
        ) -> CoreResult<String> {
            let (tag_opt, raw_asset_url, raw_sha256_url, raw_md5_url) =
                self.resolve_release_urls(asset_name).await;
            let download_url = apply_mirror_prefix(&raw_asset_url, mirror);

            std::fs::create_dir_all(&self.root_dir)
                .map_err(|e| CoreError::Io(format!("failed creating sidecar dir: {e}")))?;

            // Fail-closed integrity check:
            // 1. Prefer SHA-256 when published by the release, otherwise MD5 (OpenList's
            //    standard `md5.txt`).
            // 2. Always attempt the direct official checksum URL first so a third-party
            //    download mirror cannot forge both archive and checksum; only fall back
            //    to the mirrored checksum URL when direct access fails and a mirror is
            //    explicitly configured.
            // 3. Refuse to download or execute any binary if no verified checksum exists.
            let mut expected_checksum: Option<ExpectedChecksum> = None;
            if let Some(ref raw_sha) = raw_sha256_url {
                expected_checksum = self
                    .fetch_checksum_from_url(raw_sha, asset_name, true)
                    .await;
                if expected_checksum.is_none() && !mirror.trim().is_empty() {
                    let mirrored_sha = apply_mirror_prefix(raw_sha, mirror);
                    expected_checksum = self
                        .fetch_checksum_from_url(&mirrored_sha, asset_name, true)
                        .await;
                }
            }
            if expected_checksum.is_none() {
                expected_checksum = self
                    .fetch_checksum_from_url(&raw_md5_url, asset_name, false)
                    .await;
                if expected_checksum.is_none() && !mirror.trim().is_empty() {
                    let mirrored_md5 = apply_mirror_prefix(&raw_md5_url, mirror);
                    expected_checksum = self
                        .fetch_checksum_from_url(&mirrored_md5, asset_name, false)
                        .await;
                }
            }
            let expected_checksum = expected_checksum.ok_or_else(|| {
                CoreError::Io(format!(
                    "refusing to install OpenList ({asset_name}): failed to fetch verified release checksum"
                ))
            })?;

            let resp = self
                .http
                .get(&download_url)
                .timeout(Duration::from_secs(600))
                .send()
                .await
                .map_err(|e| {
                    CoreError::Network(format!("failed downloading OpenList ({download_url}): {e}"))
                })?;
            if !resp.status().is_success() {
                return Err(CoreError::Upstream {
                    status: resp.status().as_u16(),
                    message: format!("failed downloading OpenList asset {asset_name}"),
                });
            }

            let total = resp.content_length().unwrap_or(0) as i64;
            let archive_path = self.root_dir.join(format!("{asset_name}.download"));
            let mut md5_hasher = Md5::new();
            let mut sha256_hasher = crate::crypto::Sha256::new();
            let download_res: CoreResult<i64> = async {
                let mut file = tokio::fs::File::create(&archive_path).await.map_err(|e| {
                    CoreError::Io(format!("failed creating archive temp file: {e}"))
                })?;
                let mut done: i64 = 0;
                let mut last_emit = Instant::now();
                let mut stream = resp.bytes_stream();
                while let Some(chunk_res) = stream.next().await {
                    let chunk = chunk_res.map_err(|e| {
                        CoreError::Network(format!(
                            "stream error downloading OpenList: {}",
                            e.without_url()
                        ))
                    })?;
                    match expected_checksum {
                        ExpectedChecksum::Sha256(_) => sha256_hasher.update(&chunk),
                        ExpectedChecksum::Md5(_) => md5_hasher.update(&chunk),
                    }
                    file.write_all(&chunk)
                        .await
                        .map_err(|e| CoreError::Io(format!("failed writing archive chunk: {e}")))?;
                    done += chunk.len() as i64;
                    if last_emit.elapsed() >= Duration::from_millis(120)
                        || (total > 0 && done >= total)
                    {
                        last_emit = Instant::now();
                        let mut guard = self.state.lock().await;
                        guard.download_done_bytes = done;
                        guard.download_total_bytes = total;
                        let _ = self.events.send(self.build_snapshot(&guard, false));
                    }
                }
                file.flush()
                    .await
                    .map_err(|e| CoreError::Io(format!("failed flushing archive: {e}")))?;
                Ok(done)
            }
            .await;
            let done = match download_res {
                Ok(n) => n,
                Err(err) => {
                    let _ = std::fs::remove_file(&archive_path);
                    return Err(err);
                }
            };

            match expected_checksum {
                ExpectedChecksum::Sha256(expected) => {
                    let actual = sha256_hasher.finalize_hex();
                    if actual != expected {
                        let _ = std::fs::remove_file(&archive_path);
                        return Err(CoreError::Io(format!(
                            "OpenList SHA-256 checksum mismatch (expected {expected}, got {actual})"
                        )));
                    }
                }
                ExpectedChecksum::Md5(expected) => {
                    let actual = format!("{:x}", md5_hasher.finalize());
                    if actual != expected {
                        let _ = std::fs::remove_file(&archive_path);
                        return Err(CoreError::Io(format!(
                            "OpenList checksum mismatch (expected {expected}, got {actual})"
                        )));
                    }
                }
            }

            {
                let mut guard = self.state.lock().await;
                guard.phase = SidecarPhase::Extracting;
                guard.download_done_bytes = done;
                guard.download_total_bytes = total.max(done);
                let _ = self.events.send(self.build_snapshot(&guard, false));
            }

            let target_bin = binary_path_in(&self.root_dir);
            let archive_bg = archive_path.clone();
            let target_bg = target_bin.clone();
            let is_zip = asset_name.ends_with(".zip");
            let extract_res = tokio::task::spawn_blocking(move || {
                let res = if is_zip {
                    extract_zip_binary(&archive_bg, &target_bg)
                } else {
                    extract_tar_gz_binary(&archive_bg, &target_bg)
                };
                let _ = std::fs::remove_file(&archive_bg);
                res
            })
            .await
            .map_err(|e| CoreError::Io(format!("sidecar extract task panicked: {e}")))?;
            extract_res?;

            let version = match tag_opt {
                Some(t) if !t.is_empty() => t,
                _ => probe_binary_version(&target_bin)
                    .await
                    .unwrap_or_else(|_| "latest".to_string()),
            };
            Ok(version)
        }

        async fn resolve_release_urls(
            &self,
            asset_name: &str,
        ) -> (Option<String>, String, Option<String>, String) {
            let api_url = format!(
                "{}/releases/latest",
                self.release_api_base.trim_end_matches('/')
            );
            if let Ok(resp) = self
                .http
                .get(&api_url)
                .header("Accept", "application/vnd.github+json")
                .timeout(Duration::from_secs(10))
                .send()
                .await
            {
                if resp.status().is_success() {
                    if let Ok(json) = resp.json::<serde_json::Value>().await {
                        let tag = json
                            .get("tag_name")
                            .and_then(|v| v.as_str())
                            .map(|s| s.to_string());
                        let mut asset_url: Option<String> = None;
                        let mut sha256_url: Option<String> = None;
                        let mut md5_url: Option<String> = None;
                        if let Some(assets) = json.get("assets").and_then(|v| v.as_array()) {
                            for a in assets {
                                let name = a.get("name").and_then(|v| v.as_str()).unwrap_or("");
                                let dl = a
                                    .get("browser_download_url")
                                    .and_then(|v| v.as_str())
                                    .unwrap_or("");
                                if name == asset_name && !dl.is_empty() {
                                    asset_url = Some(dl.to_string());
                                } else if matches!(
                                    name.to_ascii_lowercase().as_str(),
                                    "sha256.txt" | "sha256sums.txt" | "checksums.txt"
                                ) && !dl.is_empty()
                                {
                                    sha256_url = Some(dl.to_string());
                                } else if name == "md5.txt" && !dl.is_empty() {
                                    md5_url = Some(dl.to_string());
                                }
                            }
                        }
                        if let Some(a_url) = asset_url {
                            let base = self.release_download_base.trim_end_matches('/');
                            return (
                                tag,
                                a_url,
                                sha256_url,
                                md5_url.unwrap_or_else(|| format!("{base}/md5.txt")),
                            );
                        }
                    }
                }
            }

            let base = self.release_download_base.trim_end_matches('/');
            (
                None,
                format!("{base}/{asset_name}"),
                None,
                format!("{base}/md5.txt"),
            )
        }

        fn build_snapshot(
            &self,
            rt: &SidecarRuntime,
            existing_5244_detected: bool,
        ) -> LocalOpenListStatus {
            let bin = binary_path_in(&self.root_dir);
            let data = data_dir_in(&self.root_dir);
            let port = rt
                .process
                .as_ref()
                .map(|p| p.port)
                .unwrap_or(rt.active_port);
            let local_url = format!("http://127.0.0.1:{port}");
            let lan_url = if rt.meta.bind_lan && rt.phase != SidecarPhase::Downloading {
                let ip = self.fresh_lan_ip();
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

        fn fresh_lan_ip(&self) -> String {
            const LAN_IP_TTL: Duration = Duration::from_secs(10);
            if let Ok(mut guard) = self.cached_lan_ip.lock() {
                if let Some((ts, ref ip)) = *guard {
                    if ts.elapsed() < LAN_IP_TTL {
                        return ip.clone();
                    }
                }
                let ip = detect_lan_ip();
                *guard = Some((Instant::now(), ip.clone()));
                return ip;
            }
            detect_lan_ip()
        }
    }

    fn binary_path_in(root_dir: &Path) -> PathBuf {
        let name = if cfg!(target_os = "windows") {
            "openlist.exe"
        } else {
            "openlist"
        };
        root_dir.join("bin").join(name)
    }

    fn data_dir_in(root_dir: &Path) -> PathBuf {
        root_dir.join("data")
    }

    fn meta_path_in(root_dir: &Path) -> PathBuf {
        root_dir.join("sidecar_meta.json")
    }

    fn load_meta(root_dir: &Path) -> SidecarMeta {
        let path = meta_path_in(root_dir);
        std::fs::read_to_string(path)
            .ok()
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or_default()
    }

    fn save_meta(root_dir: &Path, meta: &SidecarMeta) -> CoreResult<()> {
        std::fs::create_dir_all(root_dir)
            .map_err(|e| CoreError::Io(format!("failed creating sidecar root: {e}")))?;
        let path = meta_path_in(root_dir);
        let tmp = path.with_extension("json.tmp");
        let serialized = serde_json::to_string_pretty(meta)
            .map_err(|e| CoreError::Io(format!("failed serializing sidecar meta: {e}")))?;
        std::fs::write(&tmp, serialized)
            .map_err(|e| CoreError::Io(format!("failed writing sidecar meta: {e}")))?;
        std::fs::rename(&tmp, &path)
            .map_err(|e| CoreError::Io(format!("failed saving sidecar meta: {e}")))?;
        Ok(())
    }

    fn finalize_binary(tmp_path: &Path, target_bin: &Path) -> CoreResult<()> {
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mut perms = std::fs::metadata(tmp_path)
                .map_err(|e| CoreError::Io(format!("failed reading binary metadata: {e}")))?
                .permissions();
            perms.set_mode(0o755);
            std::fs::set_permissions(tmp_path, perms)
                .map_err(|e| CoreError::Io(format!("failed chmod +x on OpenList binary: {e}")))?;
        }
        if target_bin.exists() {
            let _ = std::fs::remove_file(target_bin);
        }
        std::fs::rename(tmp_path, target_bin)
            .map_err(|e| CoreError::Io(format!("failed installing OpenList binary: {e}")))?;
        Ok(())
    }

    fn copy_raw_binary(src: &Path, target_bin: &Path) -> CoreResult<()> {
        if let Some(parent) = target_bin.parent() {
            std::fs::create_dir_all(parent)
                .map_err(|e| CoreError::Io(format!("failed creating bin dir: {e}")))?;
        }
        let tmp = target_bin.with_extension("tmp");
        std::fs::copy(src, &tmp)
            .map_err(|e| CoreError::Io(format!("failed copying binary: {e}")))?;
        finalize_binary(&tmp, target_bin)
    }

    fn is_openlist_binary_entry(entry_name: &str) -> bool {
        let base = entry_name
            .rsplit(['/', '\\'])
            .next()
            .unwrap_or(entry_name)
            .to_ascii_lowercase();
        base == "openlist" || base == "openlist.exe"
    }

    fn extract_tar_gz_binary(archive_path: &Path, target_bin: &Path) -> CoreResult<()> {
        if let Some(parent) = target_bin.parent() {
            std::fs::create_dir_all(parent)
                .map_err(|e| CoreError::Io(format!("failed creating bin dir: {e}")))?;
        }
        let file = std::fs::File::open(archive_path)
            .map_err(|e| CoreError::Io(format!("failed opening tar.gz: {e}")))?;
        let gz = flate2::read::GzDecoder::new(file);
        let mut archive = tar::Archive::new(gz);
        let entries = archive
            .entries()
            .map_err(|e| CoreError::Io(format!("failed reading tar.gz entries: {e}")))?;

        let tmp = target_bin.with_extension("tmp");
        for entry_res in entries {
            let mut entry =
                entry_res.map_err(|e| CoreError::Io(format!("corrupt tar entry: {e}")))?;
            if !entry.header().entry_type().is_file() {
                continue;
            }
            let path_str = entry
                .path()
                .map(|p| p.to_string_lossy().to_string())
                .unwrap_or_default();
            if is_openlist_binary_entry(&path_str) {
                let mut out = std::fs::File::create(&tmp)
                    .map_err(|e| CoreError::Io(format!("failed creating tmp binary: {e}")))?;
                std::io::copy(&mut entry, &mut out).map_err(|e| {
                    CoreError::Io(format!("failed extracting OpenList binary: {e}"))
                })?;
                drop(out);
                return finalize_binary(&tmp, target_bin);
            }
        }
        Err(CoreError::InvalidArgument(
            "archive did not contain an `openlist` executable".to_string(),
        ))
    }

    fn extract_zip_binary(archive_path: &Path, target_bin: &Path) -> CoreResult<()> {
        if let Some(parent) = target_bin.parent() {
            std::fs::create_dir_all(parent)
                .map_err(|e| CoreError::Io(format!("failed creating bin dir: {e}")))?;
        }
        let file = std::fs::File::open(archive_path)
            .map_err(|e| CoreError::Io(format!("failed opening zip: {e}")))?;
        let mut zip = zip::ZipArchive::new(file)
            .map_err(|e| CoreError::Io(format!("invalid zip archive: {e}")))?;

        let tmp = target_bin.with_extension("tmp");
        for i in 0..zip.len() {
            let mut entry = zip
                .by_index(i)
                .map_err(|e| CoreError::Io(format!("corrupt zip entry: {e}")))?;
            if entry.is_dir() {
                continue;
            }
            if is_openlist_binary_entry(entry.name()) {
                let mut out = std::fs::File::create(&tmp)
                    .map_err(|e| CoreError::Io(format!("failed creating tmp binary: {e}")))?;
                let mut buf = [0u8; 64 * 1024];
                loop {
                    let n = entry
                        .read(&mut buf)
                        .map_err(|e| CoreError::Io(format!("failed reading zip binary: {e}")))?;
                    if n == 0 {
                        break;
                    }
                    use std::io::Write;
                    out.write_all(&buf[..n])
                        .map_err(|e| CoreError::Io(format!("failed writing binary: {e}")))?;
                }
                drop(out);
                return finalize_binary(&tmp, target_bin);
            }
        }
        Err(CoreError::InvalidArgument(
            "zip archive did not contain an `openlist` executable".to_string(),
        ))
    }

    async fn probe_binary_version(bin: &Path) -> CoreResult<String> {
        let mut cmd = Command::new(bin);
        cmd.arg("version")
            .kill_on_drop(true)
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        #[cfg(target_os = "windows")]
        {
            const CREATE_NO_WINDOW: u32 = 0x0800_0000;
            cmd.creation_flags(CREATE_NO_WINDOW);
        }
        let out = tokio::time::timeout(Duration::from_secs(6), cmd.output())
            .await
            .map_err(|_| CoreError::Io("timed out running `openlist version`".to_string()))?
            .map_err(|e| CoreError::Io(format!("failed executing binary: {e}")))?;
        let combined = format!(
            "{}\n{}",
            String::from_utf8_lossy(&out.stdout),
            String::from_utf8_lossy(&out.stderr)
        );
        if !out.status.success() {
            return Err(CoreError::Io(format!(
                "binary version check failed ({}): {}",
                out.status,
                combined.trim()
            )));
        }
        Ok(extract_version_from_output(&combined).unwrap_or_else(|| "installed".to_string()))
    }

    async fn run_admin_set(bin: &Path, data_dir: &Path, password: &str) -> CoreResult<()> {
        let mut cmd = Command::new(bin);
        // OpenList v4+ only seeds the initial `admin` row in a non-interactive
        // subprocess when `OPENLIST_ADMIN_PASSWORD` is present in the environment;
        // passing both the env var and `admin set <password>` handles both fresh
        // bootstrap and subsequent password resets reliably.
        cmd.arg("admin")
            .arg("set")
            .arg(password)
            .arg("--data")
            .arg(data_dir)
            .arg("--log-std")
            .env("OPENLIST_ADMIN_PASSWORD", password)
            .kill_on_drop(true)
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        if let Some(parent) = data_dir.parent() {
            cmd.current_dir(parent);
        }
        #[cfg(target_os = "windows")]
        {
            const CREATE_NO_WINDOW: u32 = 0x0800_0000;
            cmd.creation_flags(CREATE_NO_WINDOW);
        }
        let out = tokio::time::timeout(Duration::from_secs(20), cmd.output())
            .await
            .map_err(|_| {
                CoreError::Io("timed out initializing OpenList admin password".to_string())
            })?
            .map_err(|e| CoreError::Io(format!("failed running `openlist admin set`: {e}")))?;
        let err_txt = String::from_utf8_lossy(&out.stderr);
        let out_txt = String::from_utf8_lossy(&out.stdout);
        let combined = format!("{err_txt} {out_txt}");
        if !out.status.success() || combined.contains("failed get admin user") {
            let sanitized = if password.is_empty() {
                combined.trim().to_string()
            } else {
                combined.replace(password, "***").trim().to_string()
            };
            return Err(CoreError::Io(format!(
                "openlist admin set failed ({}): {sanitized}",
                out.status,
            )));
        }
        Ok(())
    }

    fn spawn_log_reader<R>(state: Arc<Mutex<SidecarRuntime>>, reader: R)
    where
        R: tokio::io::AsyncRead + Unpin + Send + 'static,
    {
        tokio::spawn(async move {
            let mut lines = BufReader::new(reader).lines();
            while let Ok(Some(line)) = lines.next_line().await {
                let cleaned = line.trim();
                if cleaned.is_empty() {
                    continue;
                }
                let mut guard = state.lock().await;
                guard.logs.push_back(cleaned.to_string());
                while guard.logs.len() > MAX_LOG_LINES {
                    guard.logs.pop_front();
                }
            }
        });
    }

    #[cfg(target_os = "windows")]
    fn attach_win_job_object(child: &Child) -> Option<WinJobHandle> {
        use std::ptr::null_mut;
        use windows_sys::Win32::Foundation::CloseHandle;
        use windows_sys::Win32::System::JobObjects::{
            AssignProcessToJobObject, CreateJobObjectW, JobObjectExtendedLimitInformation,
            SetInformationJobObject, JOBOBJECT_EXTENDED_LIMIT_INFORMATION,
            JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE,
        };
        let raw_handle = child.raw_handle()?;
        unsafe {
            let job = CreateJobObjectW(null_mut(), null_mut());
            if job.is_null() {
                return None;
            }
            let mut info: JOBOBJECT_EXTENDED_LIMIT_INFORMATION = std::mem::zeroed();
            info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
            let ok_info = SetInformationJobObject(
                job,
                JobObjectExtendedLimitInformation,
                (&info as *const JOBOBJECT_EXTENDED_LIMIT_INFORMATION).cast(),
                std::mem::size_of::<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>() as u32,
            );
            let ok_assign = if ok_info != 0 {
                AssignProcessToJobObject(job, raw_handle)
            } else {
                0
            };
            if ok_assign == 0 {
                CloseHandle(job);
                return None;
            }
            Some(WinJobHandle(job))
        }
    }
}

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
pub use desktop_impl::SidecarManager;

// =============================================================================
// MOBILE / TV ZERO-DEPENDENCY STUB (Android / iOS)
// =============================================================================

#[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux")))]
mod mobile_stub {
    use super::*;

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
}

#[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux")))]
pub use mobile_stub::SidecarManager;
