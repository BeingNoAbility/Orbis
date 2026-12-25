//! Sidecar metadata persistence, `config.json` patching, password generation,
//! and local TCP port probing.

use std::path::Path;
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
use std::path::PathBuf;

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
use serde::{Deserialize, Serialize};

use super::{DEFAULT_SIDECAR_PORT, MAX_SIDECAR_PORT};
use crate::error::{CoreError, CoreResult};

/// Persisted metadata stored in `<sidecar_root>/sidecar_meta.json` (never holds passwords).
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub(super) struct SidecarMeta {
    #[serde(default = "default_port")]
    pub(super) preferred_port: u16,
    #[serde(default)]
    pub(super) bind_lan: bool,
    #[serde(default = "default_auto_start")]
    pub(super) auto_start: bool,
    #[serde(default)]
    pub(super) installed_version: String,
    #[serde(default)]
    pub(super) mirror_prefix: String,
    #[serde(default)]
    pub(super) initialized: bool,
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

/// Generates a 20-character high-entropy alphanumeric admin password using OS CSPRNG.
pub fn generate_admin_password() -> String {
    crate::crypto::random_alphanumeric(20).unwrap_or_else(|_| {
        const ALPHABET: &[u8] = b"ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789";
        let mut raw = [0u8; 32];
        raw[..16].copy_from_slice(uuid::Uuid::new_v4().as_bytes());
        raw[16..].copy_from_slice(uuid::Uuid::new_v4().as_bytes());
        raw.iter()
            .take(20)
            .map(|&b| {
                let idx = usize::from(b) % ALPHABET.len();
                char::from(ALPHABET.get(idx).copied().unwrap_or(b'A'))
            })
            .collect()
    })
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
pub(super) fn binary_path_in(root_dir: &Path) -> PathBuf {
    let name = if cfg!(target_os = "windows") {
        "openlist.exe"
    } else {
        "openlist"
    };
    root_dir.join("bin").join(name)
}

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
pub(super) fn data_dir_in(root_dir: &Path) -> PathBuf {
    root_dir.join("data")
}

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
fn meta_path_in(root_dir: &Path) -> PathBuf {
    root_dir.join("sidecar_meta.json")
}

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
pub(super) fn load_meta(root_dir: &Path) -> SidecarMeta {
    let path = meta_path_in(root_dir);
    std::fs::read_to_string(path)
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_default()
}

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
fn save_meta_blocking(root_dir: &Path, meta: &SidecarMeta) -> CoreResult<()> {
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

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
pub(super) async fn save_meta_async(root_dir: PathBuf, meta: SidecarMeta) -> CoreResult<()> {
    tokio::task::spawn_blocking(move || save_meta_blocking(&root_dir, &meta))
        .await
        .map_err(|e| CoreError::Io(format!("sidecar meta save task panicked: {e}")))?
}
