pub mod sorter;

use serde::{Deserialize, Serialize};

/// Which storage protocol a configured server speaks.
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum ServerType {
    OpenList,
    WebDav,
    Smb,
}

impl ServerType {
    /// Stable string used for SQLite persistence and FFI round-tripping.
    pub fn as_str(&self) -> &'static str {
        match self {
            ServerType::OpenList => "openlist",
            ServerType::WebDav => "webdav",
            ServerType::Smb => "smb",
        }
    }

    /// Parses the persisted representation, defaulting to `OpenList`.
    pub fn from_db(value: &str) -> Self {
        match value.to_ascii_lowercase().as_str() {
            "webdav" => ServerType::WebDav,
            "smb" => ServerType::Smb,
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
}

impl TransferDirection {
    pub fn as_str(&self) -> &'static str {
        match self {
            TransferDirection::Download => "download",
            TransferDirection::Upload => "upload",
        }
    }

    pub fn from_db(value: &str) -> Self {
        match value.to_ascii_lowercase().as_str() {
            "upload" => TransferDirection::Upload,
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

/// Collapses `\\`, repeated `/` and trailing slashes into an absolute virtual path.
pub fn normalize_virtual_path(raw: &str) -> String {
    let trimmed = raw.trim().replace('\\', "/");
    let parts: Vec<&str> = trimmed.split('/').filter(|s| !s.is_empty()).collect();
    if parts.is_empty() {
        "/".to_string()
    } else {
        format!("/{}", parts.join("/"))
    }
}

/// Joins a parent virtual path with a child name, keeping a single leading slash.
pub fn join_virtual_path(parent: &str, child: &str) -> String {
    let p = normalize_virtual_path(parent);
    let c = child.trim().trim_matches('/');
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
        "txt" | "md" | "json" | "yaml" | "yml" | "xml" | "log" | "nfo" | "srt" | "ass" | "vtt"
        | "lrc" | "toml" | "ini" | "rs" | "dart" => FileType::Text,
        _ => FileType::Other,
    }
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
        assert_eq!(infer_file_type("binary.bin", false), FileType::Other);
        assert_eq!(infer_file_type("noext", false), FileType::Other);
        assert_eq!(infer_file_type(".gitignore", false), FileType::Other);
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
}
