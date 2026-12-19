pub mod sorter;

use serde::{Deserialize, Serialize};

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
            ServerType::OpenList => "openlist",
            ServerType::WebDav => "webdav",
        }
    }

    /// Parses the persisted representation, defaulting to `OpenList`.
    pub fn from_db(value: &str) -> Self {
        match value.to_ascii_lowercase().as_str() {
            "webdav" => ServerType::WebDav,
            _ => ServerType::OpenList,
        }
    }
}

/// Persisted configuration of a single remote site.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ServerConfig {
    pub id: String,
    pub name: String,
    pub server_type: ServerType,
    pub base_url: String, // normalized without trailing slash, e.g. "http://192.168.1.10:5244"
    pub username: String,
    pub password: String, // Hydrated at runtime from Flutter SecretStore (OS Keychain)
    pub root_path: String, // defaults to "/"
    pub allow_insecure_tls: bool, // supports self-signed HTTPS
    pub max_concurrency: i32, // defaults to 4
    pub created_at: i64,  // Unix milliseconds
    pub updated_at: i64,  // Unix milliseconds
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
    pub path: String, // normalized absolute virtual path, e.g. "/Movies/demo.mkv"
    pub is_dir: bool,
    pub size: i64,
    pub modified_at: i64, // Unix seconds, 0 when unparsable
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

/// Result returned by `test_server_connection_with_otp`, carrying the detected
/// protocol capabilities plus an optional freshly minted OpenList JWT so saving
/// immediately reuses the verified 2FA session without asking for a second code.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ServerConnectionTestResult {
    pub capabilities: Capabilities,
    pub auth_token: Option<String>,
}

/// Reported total, used, and free byte counts for a local volume, OpenList
/// mounted storage(s), or RFC 4331 WebDAV quota endpoint.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct StorageSpaceInfo {
    /// Total capacity in bytes (`> 0` when reported).
    pub total_bytes: i64,
    /// Used bytes (`>= 0`).
    pub used_bytes: i64,
    /// Available / free bytes (`>= 0`).
    pub free_bytes: i64,
    /// True when OpenList aggregated capacity across multiple mounted storages.
    pub is_aggregated: bool,
    /// Number of distinct mounts contributing to the reported capacity (`>= 1`).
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

    /// Parses a WebDAV `OPTIONS` `Allow` header (e.g. `OPTIONS, GET, HEAD, PROPFIND, PUT, MKCOL, MOVE, COPY, DELETE`).
    ///
    /// Note: Go `golang.org/x/net/webdav` (used by OpenList `/dav`) emits a static
    /// `Allow: OPTIONS, LOCK, DELETE, PROPPATCH, COPY, MOVE, UNLOCK, PROPFIND` header
    /// that omits `PUT` and `MKCOL` even for read-write accounts. We therefore treat
    /// any server advertising WebDAV mutating methods (`DELETE`, `MOVE`, `COPY`,
    /// `PROPPATCH`, `LOCK`, `PUT`, `MKCOL`) as write-capable instead of locking out
    /// uploads/mkdir, and only mark `read_only()` when `Allow` exclusively lists
    /// read-only verbs (`OPTIONS`, `GET`, `HEAD`, `PROPFIND`).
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
        // When a server advertises WebDAV mutations without PUT/MKCOL (e.g. Go
        // x/net/webdav), keep `can_write = true` so uploads/mkdir remain usable;
        // actual account-level denials are surfaced via HTTP 403 -> PermissionDenied.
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
            TransferDirection::Download => "download",
            TransferDirection::Upload => "upload",
            TransferDirection::Relay => "relay",
        }
    }

    pub fn from_db(value: &str) -> Self {
        match value.to_ascii_lowercase().as_str() {
            "upload" => TransferDirection::Upload,
            "relay" => TransferDirection::Relay,
            _ => TransferDirection::Download,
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
            TransferStatus::Pending => "pending",
            TransferStatus::Running => "running",
            TransferStatus::Paused => "paused",
            TransferStatus::Completed => "completed",
            TransferStatus::Failed => "failed",
            TransferStatus::Cancelled => "cancelled",
        }
    }

    pub fn from_db(value: &str) -> Self {
        match value.to_ascii_lowercase().as_str() {
            "running" => TransferStatus::Running,
            "paused" => TransferStatus::Paused,
            "completed" => TransferStatus::Completed,
            "failed" => TransferStatus::Failed,
            "cancelled" => TransferStatus::Cancelled,
            _ => TransferStatus::Pending,
        }
    }

    /// Terminal states never transition again.
    pub fn is_terminal(&self) -> bool {
        matches!(
            self,
            TransferStatus::Completed | TransferStatus::Failed | TransferStatus::Cancelled
        )
    }
}

/// A queued download/upload job.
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
///
/// OpenList `state` codes:
/// `0 = Pending`, `1 = Running`, `2 = Succeeded`, `3 = Canceling`,
/// `4 = Canceled`, `5 = Errored`, `6 = Failing`, `7 = Failed`,
/// `8 = WaitingRetry`, `9 = BeforeRetry`.
/// Note: when `total_bytes == -1` (unknown Content-Length), `state == 2`
/// can legitimately occur with `progress == 0.0`.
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
    /// Local OS file path when `is_local == true`, otherwise the upstream direct URL.
    pub url: String,
    /// Required HTTP headers (e.g. `Authorization`, `Referer`, `User-Agent`) when non-empty.
    pub headers: Vec<HeaderPair>,
    /// True when the item is already a local OS file (`LOCAL_SERVER_ID`).
    pub is_local: bool,
    /// True when an external player can stream `url` directly with zero custom headers & zero proxy.
    pub is_direct_passthrough: bool,
    /// True when `headers` includes `Authorization` (e.g. authenticated WebDAV).
    pub requires_auth: bool,
    /// Inferred MIME type (e.g. `"video/*"`, `"audio/*"`, `"application/pdf"`).
    pub mime_type: String,
    /// Optional loopback proxy URL registered on-demand (safe Desktop fallback when headers are required).
    pub fallback_proxy_url: Option<String>,
    /// File size in bytes when known (`0` if unknown).
    pub size: i64,
    /// Human-readable protocol label (`"Local"`, `"OpenList"`, `"WebDAV"`).
    pub provider_label: String,
}

/// Metadata describing a single destination filename collision detected before
/// executing a copy, move, paste, split-pane transfer, or upload.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct TransferConflictInfo {
    /// Colliding entry name (basename).
    pub name: String,
    /// True when source and destination point to the exact same storage & directory
    /// (overwrite must be disabled to prevent self-destruction).
    pub is_same_location: bool,
    /// True when the source item is a directory.
    pub src_is_dir: bool,
    /// Source file size in bytes (`0` for directories or when unknown).
    pub src_size: i64,
    /// Source last-modified timestamp in Unix seconds (`0` when unknown).
    pub src_modified_at: i64,
    /// True when the existing destination entry is a directory.
    pub dst_is_dir: bool,
    /// Existing destination file size in bytes (`0` for directories or when unknown).
    pub dst_size: i64,
    /// Existing destination last-modified timestamp in Unix seconds (`0` when unknown).
    pub dst_modified_at: i64,
    /// Guaranteed-unused target filename in the destination directory for "Keep both".
    pub suggested_rename: String,
}

/// Per-item execution plan produced after resolving any name conflicts.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ResolvedTransferItem {
    /// Original entry name inside `src_dir`.
    pub src_name: String,
    /// Target entry name inside `dst_dir` (equals `src_name` unless "Keep both" renamed it).
    pub dst_name: String,
    /// Whether an existing target at `dst_dir/dst_name` should be replaced.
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
    /// Returned ONLY during first-time initialization so Flutter stores it in OS Keychain.
    pub initial_admin_password: Option<String>,
}

/// Infers a clean MIME type from a virtual file path or filename.
pub fn infer_mime_type(name: &str) -> String {
    let ext = match name.rsplit_once('.') {
        Some((_, e)) => e.to_ascii_lowercase(),
        None => return "application/octet-stream".to_string(),
    };
    match ext.as_str() {
        "mp4" | "m4v" => "video/mp4",
        "mkv" => "video/x-matroska",
        "webm" => "video/webm",
        "avi" => "video/x-msvideo",
        "mov" => "video/quicktime",
        "ts" | "m2ts" => "video/mp2t",
        "flv" => "video/x-flv",
        "wmv" => "video/x-ms-wmv",
        "3gp" => "video/3gpp",
        "rmvb" | "rm" | "mpg" | "mpeg" | "vob" => "video/*",
        "mp3" => "audio/mpeg",
        "flac" => "audio/flac",
        "wav" => "audio/wav",
        "aac" | "m4a" => "audio/mp4",
        "ogg" | "opus" => "audio/ogg",
        "ape" | "alac" | "wma" => "audio/*",
        "jpg" | "jpeg" => "image/jpeg",
        "png" => "image/png",
        "webp" => "image/webp",
        "gif" => "image/gif",
        "bmp" => "image/bmp",
        "avif" => "image/avif",
        "heic" | "heif" => "image/heic",
        "svg" => "image/svg+xml",
        "pdf" => "application/pdf",
        "epub" => "application/epub+zip",
        "zip" | "cbz" => "application/zip",
        "txt" | "md" | "markdown" | "mkd" | "log" | "json" | "yaml" | "yml" | "toml" | "xml"
        | "csv" => "text/plain",
        "doc" => "application/msword",
        "docx" => "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "xls" => "application/vnd.ms-excel",
        "xlsx" => "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "ppt" => "application/vnd.ms-powerpoint",
        "pptx" => "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        _ => "application/octet-stream",
    }
    .to_string()
}

/// Collapses `\\`, repeated `/` and trailing slashes into an absolute virtual path
/// without stripping valid leading/trailing spaces inside path segments.
pub fn normalize_virtual_path(raw: &str) -> String {
    let replaced = raw.replace('\\', "/");
    if replaced.trim().is_empty() {
        return "/".to_string();
    }
    // Strip outer whitespace only when it sits outside a leading/trailing slash
    // (e.g. `"  /A B/  "` -> `"/A B"`), while preserving intentional spaces inside
    // filenames like `"/dir/ foo.txt "` or `" report.pdf "`.
    let mut slice = replaced.as_str();
    let trimmed_start = slice.trim_start();
    if trimmed_start.starts_with('/') {
        slice = trimmed_start;
    }
    let trimmed_end = slice.trim_end();
    if trimmed_end.ends_with('/') {
        slice = trimmed_end;
    }
    let parts: Vec<&str> = slice.split('/').filter(|s| !s.is_empty()).collect();
    if parts.is_empty() {
        "/".to_string()
    } else {
        format!("/{}", parts.join("/"))
    }
}

/// Joins a parent virtual path with a child name, keeping a single leading slash
/// and preserving leading/trailing spaces in `child`.
pub fn join_virtual_path(parent: &str, child: &str) -> String {
    let p = normalize_virtual_path(parent);
    let c_replaced = child.replace('\\', "/");
    let c = c_replaced.trim_matches('/');
    if c.is_empty() {
        p
    } else if p == "/" {
        format!("/{c}")
    } else {
        format!("{p}/{c}")
    }
}

/// Strips trailing slashes from a base URL so path joins stay unambiguous.
pub fn normalize_base_url(raw: &str) -> String {
    let trimmed = raw.trim();
    let trimmed = trimmed.trim_end_matches('/');
    trimmed.to_string()
}

/// Returns the last path segment of a virtual path (`/` for the root).
pub fn file_name_of(path: &str) -> String {
    let normalized = normalize_virtual_path(path);
    match normalized.rsplit_once('/') {
        Some((_, name)) if !name.is_empty() => name.to_string(),
        _ => "/".to_string(),
    }
}

/// Returns the parent virtual path of `path` (`/` stays `/`).
pub fn parent_virtual_path(path: &str) -> String {
    let normalized = normalize_virtual_path(path);
    match normalized.rsplit_once('/') {
        Some((parent, _)) if !parent.is_empty() => parent.to_string(),
        _ => "/".to_string(),
    }
}

/// Infers a [`FileType`] from the file extension.
pub fn infer_file_type(name: &str, is_dir: bool) -> FileType {
    if is_dir {
        return FileType::Directory;
    }
    let ext = match name.rsplit_once('.') {
        Some((_, e)) => e.to_ascii_lowercase(),
        None => return FileType::Other,
    };
    match ext.as_str() {
        "mp4" | "mkv" | "webm" | "avi" | "mov" | "flv" | "ts" | "m2ts" | "wmv" | "m4v" => {
            FileType::Video
        }
        "mp3" | "flac" | "wav" | "aac" | "ogg" | "opus" | "m4a" | "ape" | "alac" => FileType::Audio,
        "jpg" | "jpeg" | "png" | "webp" | "gif" | "avif" | "bmp" | "svg" | "heic" => {
            FileType::Image
        }
        "pdf" => FileType::Pdf,
        "epub" => FileType::Epub,
        "zip" | "cbz" | "rar" | "cbr" | "7z" | "tar" | "gz" => FileType::Archive,
        "txt" | "md" | "markdown" | "mkd" | "json" | "yaml" | "yml" | "xml" | "log" | "nfo"
        | "srt" | "ass" | "vtt" | "lrc" | "toml" | "ini" | "rs" | "dart" => FileType::Text,
        _ => FileType::Other,
    }
}

/// Generates a unique filename/folder name in a directory by appending ` (1)`,
/// ` (2)`, … before the extension while preserving dotfiles (`.env` -> `.env (1)`)
/// and common multi-part archive extensions (`backup.tar.gz` -> `backup (1).tar.gz`).
pub fn suggest_unique_name<F>(name: &str, is_dir: bool, exists: F) -> String
where
    F: Fn(&str) -> bool,
{
    const MULTI_EXTS: &[&str] = &[
        ".tar.gz", ".tar.xz", ".tar.bz2", ".tar.zst", ".tar.lz4", ".tar.br",
    ];
    let (stem, ext) = if is_dir {
        (name, "")
    } else {
        let lower = name.to_ascii_lowercase();
        if let Some(mext) = MULTI_EXTS
            .iter()
            .find(|suffix| lower.ends_with(**suffix) && name.len() > suffix.len())
        {
            let split_at = name.len() - mext.len();
            (&name[..split_at], &name[split_at..])
        } else if let Some(dot) = name.rfind('.') {
            if dot == 0 {
                // Hidden dotfile with no extension (e.g. `.gitignore`).
                (name, "")
            } else {
                (&name[..dot], &name[dot..])
            }
        } else {
            (name, "")
        }
    };

    for idx in 1..=9_999u32 {
        let candidate = format!("{stem} ({idx}){ext}");
        if !exists(&candidate) {
            return candidate;
        }
    }
    let fallback = format!("{stem} ({}){ext}", uuid::Uuid::new_v4().simple());
    fallback
}

/// Priority-ordered local folder cover stems (no external scraping).
const COVER_STEMS: &[&str] = &["folder", "poster", "cover", "backdrop", "fanart"];
/// Supported lightweight image extensions for local folder covers.
const COVER_EXTS: &[&str] = &["jpg", "jpeg", "png", "webp"];

/// Picks the highest-priority local cover image (`folder.jpg`, `poster.jpg`,
/// `cover.png`, `backdrop.jpg`, `fanart.jpg`, …) inside a directory's listing.
pub fn detect_folder_cover(entries: &[FileEntry]) -> Option<&FileEntry> {
    let mut best: Option<(usize, usize, &FileEntry)> = None;
    for entry in entries {
        if entry.is_dir {
            continue;
        }
        let lower = entry.name.to_ascii_lowercase();
        let Some((stem, ext)) = lower.rsplit_once('.') else {
            continue;
        };
        let Some(stem_rank) = COVER_STEMS.iter().position(|s| *s == stem) else {
            continue;
        };
        let Some(ext_rank) = COVER_EXTS.iter().position(|e| *e == ext) else {
            continue;
        };
        match best {
            Some((b_stem, b_ext, _)) if (stem_rank, ext_rank) >= (b_stem, b_ext) => {}
            _ => best = Some((stem_rank, ext_rank, entry)),
        }
    }
    best.map(|(_, _, entry)| entry)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalizes_virtual_paths() {
        assert_eq!(normalize_virtual_path(""), "/");
        assert_eq!(normalize_virtual_path("/"), "/");
        assert_eq!(normalize_virtual_path("///"), "/");
        assert_eq!(normalize_virtual_path("Movies"), "/Movies");
        assert_eq!(normalize_virtual_path("/Movies/"), "/Movies");
        assert_eq!(
            normalize_virtual_path("//Movies//demo.mkv//"),
            "/Movies/demo.mkv"
        );
        assert_eq!(
            normalize_virtual_path(r"\Movies\demo.mkv"),
            "/Movies/demo.mkv"
        );
        assert_eq!(normalize_virtual_path("  /A B/  "), "/A B");
    }

    #[test]
    fn joins_virtual_paths() {
        assert_eq!(join_virtual_path("/", "Movies"), "/Movies");
        assert_eq!(join_virtual_path("/Movies", "demo.mkv"), "/Movies/demo.mkv");
        assert_eq!(
            join_virtual_path("/Movies", "/demo.mkv"),
            "/Movies/demo.mkv"
        );
        assert_eq!(join_virtual_path("/Movies/", ""), "/Movies");
        assert_eq!(join_virtual_path("", "x"), "/x");
    }

    #[test]
    fn computes_names_and_parents() {
        assert_eq!(file_name_of("/Movies/demo.mkv"), "demo.mkv");
        assert_eq!(file_name_of("/"), "/");
        assert_eq!(parent_virtual_path("/Movies/demo.mkv"), "/Movies");
        assert_eq!(parent_virtual_path("/Movies"), "/");
        assert_eq!(parent_virtual_path("/"), "/");
    }

    #[test]
    fn normalizes_base_urls() {
        assert_eq!(normalize_base_url("http://a.b:5244/"), "http://a.b:5244");
        assert_eq!(
            normalize_base_url("  http://a.b:5244//  "),
            "http://a.b:5244"
        );
    }

    #[test]
    fn infers_file_types() {
        assert_eq!(infer_file_type("Movies", true), FileType::Directory);
        assert_eq!(infer_file_type("DEMO.MKV", false), FileType::Video);
        assert_eq!(infer_file_type("song.flac", false), FileType::Audio);
        assert_eq!(infer_file_type("pic.HEIC", false), FileType::Image);
        assert_eq!(infer_file_type("book.pdf", false), FileType::Pdf);
        assert_eq!(infer_file_type("book.epub", false), FileType::Epub);
        assert_eq!(infer_file_type("pack.cbz", false), FileType::Archive);
        assert_eq!(infer_file_type("notes.md", false), FileType::Text);
        assert_eq!(infer_file_type("README.markdown", false), FileType::Text);
        assert_eq!(infer_file_type("guide.MKD", false), FileType::Text);
        assert_eq!(infer_file_type("binary.bin", false), FileType::Other);
        assert_eq!(infer_file_type("noext", false), FileType::Other);
        assert_eq!(infer_file_type(".gitignore", false), FileType::Other);
    }

    #[test]
    fn infers_markdown_mime_types() {
        assert_eq!(infer_mime_type("notes.md"), "text/plain");
        assert_eq!(infer_mime_type("README.markdown"), "text/plain");
        assert_eq!(infer_mime_type("guide.MKD"), "text/plain");
    }

    #[test]
    fn server_type_round_trips() {
        assert_eq!(ServerType::from_db("webdav"), ServerType::WebDav);
        assert_eq!(ServerType::from_db("OpenList"), ServerType::OpenList);
        assert_eq!(ServerType::from_db("garbage"), ServerType::OpenList);
        assert_eq!(ServerType::OpenList.as_str(), "openlist");
        assert_eq!(ServerType::WebDav.as_str(), "webdav");
    }

    #[test]
    fn transfer_status_round_trips_and_terminality() {
        assert_eq!(TransferStatus::from_db("running"), TransferStatus::Running);
        assert_eq!(TransferStatus::from_db("failed"), TransferStatus::Failed);
        assert_eq!(TransferStatus::from_db("???"), TransferStatus::Pending);
        assert_eq!(TransferStatus::Completed.as_str(), "completed");
        assert!(TransferStatus::Completed.is_terminal());
        assert!(TransferStatus::Failed.is_terminal());
        assert!(!TransferStatus::Running.is_terminal());
        assert_eq!(
            TransferDirection::from_db("upload"),
            TransferDirection::Upload
        );
        assert_eq!(TransferDirection::Download.as_str(), "download");
    }

    #[test]
    fn server_config_normalizes_defaults() {
        let cfg = ServerConfig {
            id: "s1".into(),
            name: "Site".into(),
            server_type: ServerType::OpenList,
            base_url: "http://127.0.0.1:5244/".into(),
            username: String::new(),
            password: String::new(),
            root_path: String::new(),
            allow_insecure_tls: false,
            max_concurrency: 0,
            created_at: 1,
            updated_at: 1,
        }
        .normalized();
        assert_eq!(cfg.base_url, "http://127.0.0.1:5244");
        assert_eq!(cfg.root_path, "/");
        assert_eq!(cfg.max_concurrency, 4);
    }

    #[test]
    fn detects_local_folder_cover_by_priority_case_insensitively() {
        let mk = |name: &str, is_dir: bool| FileEntry {
            name: name.to_string(),
            path: format!("/Movies/{name}"),
            is_dir,
            size: 1024,
            modified_at: 0,
            file_type: infer_file_type(name, is_dir),
            thumb_url: None,
            etag: None,
            sign: None,
        };
        let entries = vec![
            mk("movie.mkv", false),
            mk("fanart.jpg", false),
            mk("Cover.PNG", false),
            mk("poster.jpg", false),
            mk("folder.jpg", true), // directory must be ignored
        ];
        let picked = detect_folder_cover(&entries).expect("should find poster.jpg");
        assert_eq!(picked.name, "poster.jpg");

        let mut with_folder = entries.clone();
        with_folder.push(mk("Folder.JPG", false));
        let picked2 = detect_folder_cover(&with_folder).expect("should prefer Folder.JPG");
        assert_eq!(picked2.name, "Folder.JPG");

        let none_entries = vec![mk("movie.mkv", false), mk("notes.txt", false)];
        assert!(detect_folder_cover(&none_entries).is_none());
    }

    #[test]
    fn suggest_unique_name_preserves_extensions_dotfiles_multi_exts_and_folders() {
        let taken: std::collections::HashSet<&str> = [
            "report.pdf",
            "report (1).pdf",
            "archive.tar.gz",
            ".env",
            "Photos",
        ]
        .into_iter()
        .collect();
        assert_eq!(
            suggest_unique_name("report.pdf", false, |c| taken.contains(c)),
            "report (2).pdf"
        );
        assert_eq!(
            suggest_unique_name("archive.tar.gz", false, |c| taken.contains(c)),
            "archive (1).tar.gz"
        );
        assert_eq!(
            suggest_unique_name(".env", false, |c| taken.contains(c)),
            ".env (1)"
        );
        assert_eq!(
            suggest_unique_name("Photos", true, |c| taken.contains(c)),
            "Photos (1)"
        );
    }
}
