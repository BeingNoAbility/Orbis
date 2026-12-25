//! FFI-exposed domain DTOs (kept consolidated in `models/mod.rs` so FRB codegen
//! emits a single stable `lib/src/rust/models.dart`).

pub mod paths;
pub mod sorter;

use serde::{Deserialize, Serialize};

use crate::error::CoreErrorCode;

pub use self::paths::{
    detect_folder_cover, file_name_of, infer_file_type, infer_mime_type, join_virtual_path,
    normalize_base_url, normalize_virtual_path, parent_virtual_path, suggest_unique_name,
    validate_entry_name, validate_http_base_url, validate_virtual_path,
};

/// Virtual in-memory server ID routing directly to the host OS filesystem
/// (`LocalStorageProvider`), never persisted in SQLite `servers`.
pub const LOCAL_SERVER_ID: &str = "__local__";

/// Deterministic server ID for the Desktop managed Local OpenList sidecar site.
pub const LOCAL_OPENLIST_SERVER_ID: &str = "__orbis_local_openlist__";

/// Quick-access local folder or mounted disk volume discovered on the host OS.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct LocalRootEntry {
    pub name: String,
    pub path: String,
    pub kind: String,
}

/// Which storage protocol a configured server speaks.
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum ServerType {
    OpenList,
    WebDav,
}

impl ServerType {
    /// Stable string used for SQLite persistence and FFI round-tripping.
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::OpenList => "openlist",
            Self::WebDav => "webdav",
        }
    }

    /// Parses the persisted representation, defaulting to `OpenList`.
    pub fn from_db(value: &str) -> Self {
        match value.to_ascii_lowercase().as_str() {
            "webdav" => Self::WebDav,
            _ => Self::OpenList,
        }
    }
}

/// Persisted configuration of a single remote site.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ServerConfig {
    pub id: String,
    pub name: String,
    pub server_type: ServerType,
    pub base_url: String,
    pub username: String,
    pub password: String,
    pub root_path: String,
    pub allow_insecure_tls: bool,
    pub max_concurrency: i32,
    pub created_at: i64,
    pub updated_at: i64,
}

impl ServerConfig {
    /// Clamps user-supplied values into a usable configuration.
    pub fn normalized(mut self) -> Self {
        self.base_url = normalize_base_url(&self.base_url);
        self.root_path = normalize_virtual_path(&self.root_path);
        if self.max_concurrency <= 0 {
            self.max_concurrency = 4;
        }
        self
    }
}

/// Coarse file category used to pick icons and preview routes.
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum FileType {
    Directory,
    Video,
    Audio,
    Image,
    Pdf,
    Epub,
    Archive,
    Text,
    Other,
}

/// A single directory entry as exposed to Flutter.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct FileEntry {
    pub name: String,
    pub path: String,
    pub is_dir: bool,
    pub size: i64,
    pub modified_at: i64,
    pub file_type: FileType,
    pub thumb_url: Option<String>,
    pub etag: Option<String>,
    pub sign: Option<String>,
}

/// Feature matrix advertised by a storage driver.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct Capabilities {
    pub supports_pagination: bool,
    pub supports_server_search: bool,
    pub supports_thumbnails: bool,
    pub supports_direct_link: bool,
    pub supports_offline_dl: bool,
}

/// Result returned by `test_server_connection_with_otp`.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ServerConnectionTestResult {
    pub capabilities: Capabilities,
    pub auth_token: Option<String>,
}

/// Reported total, used, and free byte counts for a local volume, OpenList
/// mounted storage(s), or RFC 4331 WebDAV quota endpoint.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct StorageSpaceInfo {
    pub total_bytes: i64,
    pub used_bytes: i64,
    pub free_bytes: i64,
    pub is_aggregated: bool,
    pub mount_count: i32,
}

/// Effective account-level permissions resolved for a configured site.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct AccountPermissions {
    pub can_write: bool,
    pub can_rename: bool,
    pub can_move: bool,
    pub can_copy: bool,
    pub can_delete: bool,
    pub can_offline_dl: bool,
    pub is_read_only: bool,
}

impl AccountPermissions {
    /// Full local/WebDAV permissions without OpenList offline download.
    pub fn full_no_offline() -> Self {
        Self {
            can_write: true,
            can_rename: true,
            can_move: true,
            can_copy: true,
            can_delete: true,
            can_offline_dl: false,
            is_read_only: false,
        }
    }

    /// Full permissions including OpenList offline download (e.g. admin account).
    pub fn full_with_offline() -> Self {
        Self {
            can_offline_dl: true,
            ..Self::full_no_offline()
        }
    }

    /// Read-only account or directory permissions (browse, preview & copy-out only).
    pub fn read_only() -> Self {
        Self {
            can_write: false,
            can_rename: false,
            can_move: false,
            can_copy: false,
            can_delete: false,
            can_offline_dl: false,
            is_read_only: true,
        }
    }

    /// Parses a WebDAV `OPTIONS` `Allow` header.
    ///
    /// Returns `None` if the header contains no HTTP method tokens so callers can
    /// fall back to [`Self::full_no_offline`] on servers that omit `Allow`.
    pub fn from_webdav_allow(allow_header: &str) -> Option<Self> {
        let methods: Vec<String> = allow_header
            .split(',')
            .map(|token| token.trim().to_ascii_uppercase())
            .filter(|token| !token.is_empty())
            .collect();
        if methods.is_empty() {
            return None;
        }
        let has = |m: &str| methods.iter().any(|token| token == m);
        let has_put_or_mkcol = has("PUT") || has("MKCOL");
        let has_other_mutation =
            has("DELETE") || has("MOVE") || has("COPY") || has("PROPPATCH") || has("LOCK");
        if !has_put_or_mkcol && !has_other_mutation {
            return Some(Self::read_only());
        }
        let can_write = has_put_or_mkcol || has_other_mutation;
        let can_move = has("MOVE") || has_put_or_mkcol;
        let can_rename = can_move;
        let can_copy = has("COPY") || has_put_or_mkcol;
        let can_delete = has("DELETE") || has_put_or_mkcol;
        Some(Self {
            can_write,
            can_rename,
            can_move,
            can_copy,
            can_delete,
            can_offline_dl: false,
            is_read_only: false,
        })
    }

    /// Parses OpenList `/api/me` (`role == 2` is admin; otherwise standard bitmask).
    pub fn from_openlist_mask(role: i32, permission: i64) -> Self {
        if role == 2 {
            return Self::full_with_offline();
        }
        let bit = |idx: u32| (permission & (1_i64 << idx)) != 0;
        let can_offline_dl = bit(2);
        let can_write = bit(3);
        let can_rename = bit(4);
        let can_move = bit(5);
        let can_copy = bit(6);
        let can_delete = bit(7);
        let is_read_only =
            !(can_write || can_rename || can_move || can_copy || can_delete || can_offline_dl);
        Self {
            can_write,
            can_rename,
            can_move,
            can_copy,
            can_delete,
            can_offline_dl,
            is_read_only,
        }
    }
}

/// One page of a directory listing.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct DirPage {
    pub path: String,
    pub entries: Vec<FileEntry>,
    pub total: i64,
    pub page: i32,
    pub per_page: i32,
    pub has_more: bool,
    pub from_cache: bool,
}

/// Extra HTTP header required to consume a resolved stream.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct HeaderPair {
    pub name: String,
    pub value: String,
}

/// A resolved, directly playable/downloadable stream.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ResolvedStream {
    pub url: String,
    pub headers: Vec<HeaderPair>,
    pub content_length: Option<i64>,
    pub accept_ranges: bool,
    pub expires_at: Option<i64>,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum TransferDirection {
    Download,
    Upload,
    Relay,
}

impl TransferDirection {
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Download => "download",
            Self::Upload => "upload",
            Self::Relay => "relay",
        }
    }

    pub fn from_db(value: &str) -> Self {
        match value.to_ascii_lowercase().as_str() {
            "upload" => Self::Upload,
            "relay" => Self::Relay,
            _ => Self::Download,
        }
    }
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum TransferStatus {
    Pending,
    Running,
    Paused,
    Completed,
    Failed,
    Cancelled,
}

impl TransferStatus {
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Pending => "pending",
            Self::Running => "running",
            Self::Paused => "paused",
            Self::Completed => "completed",
            Self::Failed => "failed",
            Self::Cancelled => "cancelled",
        }
    }

    pub fn from_db(value: &str) -> Self {
        match value.to_ascii_lowercase().as_str() {
            "running" => Self::Running,
            "paused" => Self::Paused,
            "completed" => Self::Completed,
            "failed" => Self::Failed,
            "cancelled" => Self::Cancelled,
            _ => Self::Pending,
        }
    }

    /// Terminal states never transition again.
    pub fn is_terminal(&self) -> bool {
        matches!(self, Self::Completed | Self::Failed | Self::Cancelled)
    }
}

/// A queued download/upload/relay job.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct TransferTask {
    pub id: String,
    pub server_id: String,
    pub direction: TransferDirection,
    pub remote_path: String,
    pub local_path: String,
    pub file_name: String,
    pub total_bytes: i64,
    pub transferred_bytes: i64,
    pub status: TransferStatus,
    pub error_code: Option<CoreErrorCode>,
    pub error_message: Option<String>,
    pub etag: Option<String>,
    pub created_at: i64,
    pub updated_at: i64,
}

/// Progress event broadcast to Flutter through a `StreamSink`.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct TransferProgressEvent {
    pub task_id: String,
    pub transferred_bytes: i64,
    pub total_bytes: i64,
    pub speed_bytes_per_sec: i64,
    pub status: TransferStatus,
    pub error_code: Option<CoreErrorCode>,
    pub error_message: Option<String>,
}

/// Resume position of a played media file.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct PlaybackProgress {
    pub server_id: String,
    pub remote_path: String,
    pub position_ms: i64,
    pub duration_ms: i64,
    pub updated_at: i64,
    /// Optional canonical virtual path of sibling/folder cover artwork (never a URL).
    pub cover_path: Option<String>,
}

/// Broadcast event emitted after a Stale-While-Revalidate background directory refresh.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct DirUpdatedEvent {
    pub server_id: String,
    pub path: String,
    pub total: i64,
    pub updated_at: i64,
}

/// FFI-friendly metadata of a single entry inside a remote ZIP/CBZ archive.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ArchiveEntryInfo {
    pub name: String,
    pub is_dir: bool,
    pub compressed_size: i64,
    pub uncompressed_size: i64,
    pub compression_method: i32,
    pub local_header_offset: i64,
}

/// Active Android TV LAN QR pairing session details.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct PairingSessionInfo {
    pub url: String,
    pub pin: String,
    pub port: i32,
}

/// Shareable remote link metadata returned by `resolve_share_link`.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ShareLinkInfo {
    pub url: String,
    pub is_direct: bool,
    pub requires_auth: bool,
    pub provider_label: String,
    pub warning: Option<String>,
}

/// Server-side OpenList offline download task.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct OfflineDownloadTask {
    pub id: String,
    pub name: String,
    pub state: i32,
    pub status: String,
    pub progress: f64,
    pub error: String,
    pub total_bytes: i64,
    pub creator: String,
}

/// Runtime cache occupancy counts exposed to Settings for granular clearing.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct CacheStats {
    pub dir_cache_entries: i64,
    pub dir_cache_bytes: i64,
    pub archive_cache_entries: i64,
}

/// Resolved external-app launch metadata for smart direct-passthrough vs download fallback.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ExternalLaunchTarget {
    pub url: String,
    pub headers: Vec<HeaderPair>,
    pub is_local: bool,
    pub is_direct_passthrough: bool,
    pub requires_auth: bool,
    pub mime_type: String,
    pub fallback_proxy_url: Option<String>,
    pub size: i64,
    pub provider_label: String,
}

/// Metadata describing a single destination filename collision detected before transfer.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct TransferConflictInfo {
    pub name: String,
    pub is_same_location: bool,
    pub src_is_dir: bool,
    pub src_size: i64,
    pub src_modified_at: i64,
    pub dst_is_dir: bool,
    pub dst_size: i64,
    pub dst_modified_at: i64,
    pub suggested_rename: String,
}

/// Per-item execution plan produced after resolving any name conflicts.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ResolvedTransferItem {
    pub src_name: String,
    pub dst_name: String,
    pub overwrite: bool,
}

/// Lifecycle phase of the Desktop on-demand Local OpenList sidecar engine.
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum SidecarPhase {
    NotInstalled,
    Downloading,
    Extracting,
    Stopped,
    Starting,
    Running,
    Error,
}

/// Live status snapshot of the Desktop Local OpenList sidecar engine.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct LocalOpenListStatus {
    pub supported: bool,
    pub phase: SidecarPhase,
    pub installed: bool,
    pub installed_version: String,
    pub binary_path: String,
    pub data_dir: String,
    pub port: i32,
    pub bind_lan: bool,
    pub auto_start: bool,
    pub local_url: String,
    pub lan_url: String,
    pub mirror_prefix: String,
    pub existing_5244_detected: bool,
    pub last_error: Option<String>,
    pub recent_logs: Vec<String>,
    pub download_done_bytes: i64,
    pub download_total_bytes: i64,
}

/// Partial configuration update for the Desktop Local OpenList sidecar engine.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct LocalOpenListConfigPatch {
    pub preferred_port: Option<i32>,
    pub bind_lan: Option<bool>,
    pub auto_start: Option<bool>,
    pub mirror_prefix: Option<String>,
}

/// Result returned when starting the Desktop Local OpenList sidecar engine.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct LocalOpenListStartResult {
    pub status: LocalOpenListStatus,
    pub initial_admin_password: Option<String>,
}
