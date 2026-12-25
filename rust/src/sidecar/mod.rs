//! Desktop On-Demand OpenList Sidecar Engine (`SidecarManager`).
//!
//! Architectural boundaries:
//! - Strictly Desktop-only (`Windows` / `macOS` / `Linux`). On Android and iOS
//!   this module compiles down to a zero-dependency stub returning `Unsupported`.
//! - OpenList binaries are downloaded on demand from official GitHub Releases
//!   (with optional mirror prefix & manual local binary import), checksum-verified,
//!   and run as an isolated child process speaking standard HTTP REST.
//! - Zero-orphan OS guards are delegated to [`crate::sys`].

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
mod archive_extract;
mod config;
mod process;
mod release;
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
mod status;

pub use config::{
    find_available_port, find_available_port_on, generate_admin_password, patch_openlist_config,
};
pub use process::{extract_version_from_output, parse_admin_random_password, redact_log_line};
pub use release::{
    apply_mirror_prefix, parse_md5_for_asset, parse_sha256_for_asset, release_asset_name,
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

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
mod desktop_impl {
    use std::collections::VecDeque;
    use std::path::PathBuf;
    use std::sync::Arc;
    use std::time::{Duration, Instant};

    use tokio::sync::{broadcast, Mutex};
    use zeroize::Zeroizing;

    use super::archive_extract::{copy_raw_binary, extract_tar_gz_binary, extract_zip_binary};
    use super::config::{
        binary_path_in, data_dir_in, find_available_port_on, load_meta, patch_openlist_config,
        save_meta_async,
    };
    use super::process::{
        probe_binary_version, run_admin_random, spawn_log_reader, spawn_server_process,
        stop_process, MAX_LOG_LINES,
    };
    use super::release::{
        download_release_archive, release_asset_name, validate_mirror_prefix, ReleaseDownloadTarget,
    };
    use super::status::{build_snapshot, SidecarRuntime};
    use super::{DEFAULT_RELEASE_API_BASE, DEFAULT_RELEASE_DOWNLOAD_BASE};
    use crate::error::{CoreError, CoreResult};
    use crate::models::{
        LocalOpenListConfigPatch, LocalOpenListStartResult, LocalOpenListStatus, SidecarPhase,
    };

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
            self.snapshot(&guard, existing_5244)
        }

        /// Downloads the official OpenList release for the host OS/arch, verifies
        /// SHA-256/MD5 integrity, and atomically installs the binary.
        pub async fn install(
            &self,
            mirror_override: Option<String>,
        ) -> CoreResult<LocalOpenListStatus> {
            let _op = self.op_lock.lock().await;
            let asset_name = release_asset_name(std::env::consts::OS, std::env::consts::ARCH)?;

            if let Some(ref m) = mirror_override {
                validate_mirror_prefix(m)?;
            }

            self.stop_locked().await;

            let (mirror, meta_to_save) = {
                let mut guard = self.state.lock().await;
                let mut updated_meta = None;
                if let Some(m) = mirror_override {
                    guard.meta.mirror_prefix = m.trim().to_string();
                    updated_meta = Some(guard.meta.clone());
                } else {
                    validate_mirror_prefix(&guard.meta.mirror_prefix)?;
                }
                guard.phase = SidecarPhase::Downloading;
                guard.last_error = None;
                guard.download_done_bytes = 0;
                guard.download_total_bytes = 0;
                let snap = self.snapshot(&guard, false);
                let _ = self.events.send(snap);
                (guard.meta.mirror_prefix.clone(), updated_meta)
            };
            if let Some(meta) = meta_to_save {
                save_meta_async(self.root_dir.clone(), meta).await?;
            }

            let result = self.download_and_extract_locked(asset_name, &mirror).await;
            match result {
                Ok(version) => {
                    let meta_clone = {
                        let mut guard = self.state.lock().await;
                        guard.meta.installed_version = version;
                        guard.meta.clone()
                    };
                    save_meta_async(self.root_dir.clone(), meta_clone).await?;
                    let mut guard = self.state.lock().await;
                    guard.phase = SidecarPhase::Stopped;
                    guard.last_error = None;
                    let snap = self.snapshot(&guard, false);
                    let _ = self.events.send(snap.clone());
                    Ok(snap)
                }
                Err(err) => {
                    let bin_exists = tokio::fs::metadata(binary_path_in(&self.root_dir))
                        .await
                        .is_ok_and(|m| m.is_file());
                    let mut guard = self.state.lock().await;
                    guard.phase = if bin_exists {
                        SidecarPhase::Stopped
                    } else {
                        SidecarPhase::Error
                    };
                    guard.last_error = Some(err.to_string());
                    let snap = self.snapshot(&guard, false);
                    let _ = self.events.send(snap);
                    Err(err)
                }
            }
        }

        /// Imports a user-supplied local `openlist` executable or `.tar.gz`/`.zip` archive.
        pub async fn import_binary(&self, source_path: &str) -> CoreResult<LocalOpenListStatus> {
            let _op = self.op_lock.lock().await;
            let src = PathBuf::from(source_path.trim());
            let is_file = tokio::fs::metadata(&src).await.is_ok_and(|m| m.is_file());
            if !is_file {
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
                let _ = self.events.send(self.snapshot(&guard, false));
            }

            let target_bin = binary_path_in(&self.root_dir);
            if let Some(parent) = target_bin.parent() {
                tokio::fs::create_dir_all(parent)
                    .await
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
                let _ = self.events.send(self.snapshot(&guard, false));
                return Err(err);
            }

            let version = probe_binary_version(&target_bin)
                .await
                .unwrap_or_else(|_| "custom".to_string());
            let meta_clone = {
                let mut guard = self.state.lock().await;
                guard.meta.installed_version = version;
                guard.meta.clone()
            };
            save_meta_async(self.root_dir.clone(), meta_clone).await?;
            let mut guard = self.state.lock().await;
            guard.phase = SidecarPhase::Stopped;
            guard.last_error = None;
            let snap = self.snapshot(&guard, false);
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
            Ok(self.snapshot(&guard, existing_5244))
        }

        /// Applies config updates (`preferred_port`, `bind_lan`, `auto_start`, `mirror_prefix`),
        /// smoothly restarting OpenList if it is currently running and network settings changed.
        pub async fn update_config(
            &self,
            patch: LocalOpenListConfigPatch,
        ) -> CoreResult<LocalOpenListStatus> {
            let _op = self.op_lock.lock().await;
            if let Some(ref mirror) = patch.mirror_prefix {
                validate_mirror_prefix(mirror)?;
            }
            self.refresh_process_liveness().await;

            let (needs_restart, was_running, meta_to_save) = {
                let mut guard = self.state.lock().await;
                let running = guard.process.is_some();
                let mut net_changed = false;
                if let Some(p) = patch.preferred_port {
                    let clamped = u16::try_from(p.clamp(1024, 65000)).unwrap_or(15244);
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
                (running && net_changed, running, guard.meta.clone())
            };
            save_meta_async(self.root_dir.clone(), meta_to_save).await?;

            if needs_restart && was_running {
                self.stop_locked().await;
                let started = self.start_locked().await?;
                return Ok(started.status);
            }

            let existing_5244 = self.probe_existing_5244().await;
            let guard = self.state.lock().await;
            let snap = self.snapshot(&guard, existing_5244);
            let _ = self.events.send(snap.clone());
            Ok(snap)
        }

        /// Resets the managed OpenList `admin` password via `openlist admin random`
        /// (zero secret in argv) and returns the new password for OS Keychain.
        pub async fn reset_admin_password(&self) -> CoreResult<String> {
            let _op = self.op_lock.lock().await;
            let bin = binary_path_in(&self.root_dir);
            if !tokio::fs::metadata(&bin).await.is_ok_and(|m| m.is_file()) {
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
            tokio::fs::create_dir_all(&data_dir)
                .await
                .map_err(|e| CoreError::Io(format!("failed creating data dir: {e}")))?;

            let new_pwd = run_admin_random(&bin, &data_dir).await?;
            let meta_clone = {
                let mut guard = self.state.lock().await;
                guard.meta.initialized = true;
                guard.meta.clone()
            };
            save_meta_async(self.root_dir.clone(), meta_clone).await?;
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

            let meta_clone = {
                let mut guard = self.state.lock().await;
                guard.meta.installed_version.clear();
                if remove_data {
                    guard.meta.initialized = false;
                }
                guard.meta.clone()
            };
            save_meta_async(self.root_dir.clone(), meta_clone).await?;

            let mut guard = self.state.lock().await;
            guard.phase = SidecarPhase::NotInstalled;
            guard.last_error = None;
            guard.logs.clear();
            guard.download_done_bytes = 0;
            guard.download_total_bytes = 0;
            let snap = self.snapshot(&guard, false);
            let _ = self.events.send(snap.clone());
            Ok(snap)
        }

        async fn start_locked(&self) -> CoreResult<LocalOpenListStartResult> {
            self.refresh_process_liveness().await;
            {
                let guard = self.state.lock().await;
                if guard.process.is_some() && guard.phase == SidecarPhase::Running {
                    return Ok(LocalOpenListStartResult {
                        status: self.snapshot(&guard, false),
                        initial_admin_password: None,
                    });
                }
            }

            let bin = binary_path_in(&self.root_dir);
            if !tokio::fs::metadata(&bin).await.is_ok_and(|m| m.is_file()) {
                return Err(CoreError::NotFound(
                    "OpenList binary is not installed yet".to_string(),
                ));
            }
            let data_dir = data_dir_in(&self.root_dir);
            tokio::fs::create_dir_all(&data_dir)
                .await
                .map_err(|e| CoreError::Io(format!("failed creating data dir: {e}")))?;

            let db_exists = tokio::fs::try_exists(data_dir.join("data.db"))
                .await
                .unwrap_or(false);
            let (preferred_port, bind_lan, needs_init) = {
                let mut guard = self.state.lock().await;
                guard.phase = SidecarPhase::Starting;
                guard.last_error = None;
                let _ = self.events.send(self.snapshot(&guard, false));
                let init_needed = !guard.meta.initialized || !db_exists;
                (guard.meta.preferred_port, guard.meta.bind_lan, init_needed)
            };

            let bind_addr = if bind_lan { "0.0.0.0" } else { "127.0.0.1" };
            let bind_owned = bind_addr.to_string();
            let port = tokio::task::spawn_blocking(move || {
                find_available_port_on(preferred_port, &bind_owned)
            })
            .await
            .map_err(|e| CoreError::Io(format!("port probe task panicked: {e}")))??;

            let config_path = data_dir.join("config.json");
            let bind_owned = bind_addr.to_string();
            tokio::task::spawn_blocking(move || {
                patch_openlist_config(&config_path, &bind_owned, port)
            })
            .await
            .map_err(|e| CoreError::Io(format!("config patch task panicked: {e}")))??;

            let (initial_password, server_env_password): (Option<String>, Option<String>) =
                if !db_exists {
                    // Fresh DB: `openlist server` creates the admin user directly from
                    // `OPENLIST_ADMIN_PASSWORD` env var (zero secret in CLI argv).
                    let pwd = crate::crypto::random_alphanumeric(20)?;
                    (Some(pwd.clone()), Some(pwd))
                } else if needs_init {
                    // Existing DB without saved Orbis initialization: `openlist server`
                    // ignores `OPENLIST_ADMIN_PASSWORD`, so rotate via `admin random`.
                    match run_admin_random(&bin, &data_dir).await {
                        Ok(pwd) => (Some(pwd), None),
                        Err(err) => {
                            let mut guard = self.state.lock().await;
                            guard.phase = SidecarPhase::Error;
                            guard.last_error = Some(err.to_string());
                            let _ = self.events.send(self.snapshot(&guard, false));
                            return Err(err);
                        }
                    }
                } else {
                    (None, None)
                };

            let redact_secret = initial_password
                .as_ref()
                .map(|pwd| Arc::new(Zeroizing::new(pwd.clone())));
            let mut running = spawn_server_process(
                &bin,
                &data_dir,
                &self.root_dir,
                port,
                server_env_password.as_deref(),
            )?;
            if let Some(stdout) = running.child.stdout.take() {
                spawn_log_reader(Arc::clone(&self.state), stdout, redact_secret.clone());
            }
            if let Some(stderr) = running.child.stderr.take() {
                spawn_log_reader(Arc::clone(&self.state), stderr, redact_secret);
            }

            {
                let mut guard = self.state.lock().await;
                guard.active_port = port;
                guard.process = Some(running);
            }

            let probe_url = format!("http://127.0.0.1:{port}/api/public/settings");
            let deadline = Instant::now() + Duration::from_secs(15);
            let mut ready = false;
            while Instant::now() < deadline {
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
                    let _ = self.events.send(self.snapshot(&guard, false));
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
                let _ = self.events.send(self.snapshot(&guard, false));
                return Err(CoreError::Io(msg));
            }

            let needs_version_probe = self.state.lock().await.meta.installed_version.is_empty();
            let probed_version = if needs_version_probe {
                probe_binary_version(&bin).await.ok()
            } else {
                None
            };
            let meta_clone = {
                let mut guard = self.state.lock().await;
                guard.meta.initialized = true;
                if let Some(v) = probed_version {
                    guard.meta.installed_version = v;
                }
                guard.meta.clone()
            };
            save_meta_async(self.root_dir.clone(), meta_clone).await?;

            let snap = {
                let mut guard = self.state.lock().await;
                guard.phase = SidecarPhase::Running;
                guard.last_error = None;
                let s = self.snapshot(&guard, false);
                let _ = self.events.send(s.clone());
                s
            };

            Ok(LocalOpenListStartResult {
                status: snap,
                initial_admin_password: initial_password,
            })
        }

        async fn stop_locked(&self) {
            let proc_opt = {
                let mut guard = self.state.lock().await;
                guard.process.take()
            };
            if let Some(proc) = proc_opt {
                stop_process(proc).await;
            }
            let bin_exists = tokio::fs::metadata(binary_path_in(&self.root_dir))
                .await
                .is_ok_and(|m| m.is_file());
            let mut guard = self.state.lock().await;
            guard.phase = if bin_exists {
                SidecarPhase::Stopped
            } else {
                SidecarPhase::NotInstalled
            };
            let _ = self.events.send(self.snapshot(&guard, false));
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
                        let _ = self.events.send(self.snapshot(&guard, false));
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
                    .is_ok_and(|body| body.contains("\"code\":200")),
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

        async fn download_and_extract_locked(
            &self,
            asset_name: &str,
            mirror: &str,
        ) -> CoreResult<String> {
            let (tag_opt, archive_path, done, total) = download_release_archive(
                ReleaseDownloadTarget {
                    http: &self.http,
                    root_dir: &self.root_dir,
                    release_api_base: &self.release_api_base,
                    release_download_base: &self.release_download_base,
                    asset_name,
                    mirror,
                },
                &self.state,
                &self.events,
                &self.cached_lan_ip,
            )
            .await?;

            {
                let mut guard = self.state.lock().await;
                guard.phase = SidecarPhase::Extracting;
                guard.download_done_bytes = done;
                guard.download_total_bytes = total.max(done);
                let _ = self.events.send(self.snapshot(&guard, false));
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

        fn snapshot(
            &self,
            rt: &SidecarRuntime,
            existing_5244_detected: bool,
        ) -> LocalOpenListStatus {
            build_snapshot(
                &self.root_dir,
                &self.cached_lan_ip,
                rt,
                existing_5244_detected,
            )
        }
    }
}

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
pub use desktop_impl::SidecarManager;

#[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux")))]
mod mobile_stub;
#[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux")))]
pub use mobile_stub::SidecarManager;
