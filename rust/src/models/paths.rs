//! Protocol-agnostic virtual path normalization (Layer 1), entry-name validation,
//! MIME/file-type inference, cover detection, and unique-name suggestion.

use crate::error::{CoreError, CoreResult};
use crate::models::{FileEntry, FileType};

/// Rejects invalid single-segment entry basenames (`""`, `"."`, `".."`, path separators, NUL).
pub fn validate_entry_name(name: &str) -> CoreResult<()> {
    if name.is_empty()
        || name == "."
        || name == ".."
        || name.contains('/')
        || name.contains('\\')
        || name.contains('\0')
    {
        return Err(CoreError::InvalidArgument(format!(
            "invalid file or folder name: '{name}'"
        )));
    }
    Ok(())
}

/// Validates and normalizes a protocol-agnostic virtual path (Layer 1).
///
/// - Rejects embedded NUL (`\0`) bytes.
/// - Normalizes `\` to `/`, collapses repeated slashes, resolves `.` and `..` segments
///   clamped at `/`.
/// - Strips outer whitespace ONLY outside leading/trailing slashes, preserving
///   intentional spaces inside filename segments.
/// - Never rewrites Android aliases (`/sdcard`, `/storage/self/primary`), since
///   remote servers may legitimately contain those directory names.
pub fn validate_virtual_path(raw: &str) -> CoreResult<String> {
    if raw.contains('\0') {
        return Err(CoreError::InvalidArgument(
            "virtual path must not contain NUL bytes".to_string(),
        ));
    }
    Ok(normalize_virtual_path_inner(raw))
}

/// Infallible Layer-1 virtual path normalizer (strips any NUL bytes as defense-in-depth).
pub fn normalize_virtual_path(raw: &str) -> String {
    if raw.contains('\0') {
        let cleaned = raw.replace('\0', "");
        return normalize_virtual_path_inner(&cleaned);
    }
    normalize_virtual_path_inner(raw)
}

fn normalize_virtual_path_inner(raw: &str) -> String {
    let replaced = raw.replace('\\', "/");
    if replaced.trim().is_empty() {
        return "/".to_string();
    }
    let mut slice = replaced.as_str();
    let trimmed_start = slice.trim_start();
    if trimmed_start.starts_with('/') {
        slice = trimmed_start;
    }
    let trimmed_end = slice.trim_end();
    if trimmed_end.ends_with('/') {
        slice = trimmed_end;
    }
    let mut stack: Vec<&str> = Vec::new();
    for seg in slice.split('/') {
        if seg.is_empty() || seg == "." {
            continue;
        }
        if seg == ".." {
            stack.pop();
            continue;
        }
        stack.push(seg);
    }
    if stack.is_empty() {
        "/".to_string()
    } else {
        format!("/{}", stack.join("/"))
    }
}

/// Joins a parent virtual path with a child segment, normalizing `.` and `..` cleanly
/// while preserving intentional leading/trailing spaces inside `child`.
pub fn join_virtual_path(parent: &str, child: &str) -> String {
    let p = normalize_virtual_path(parent);
    let c_replaced = child.replace('\\', "/");
    let c = c_replaced.trim_matches('/');
    if c.is_empty() {
        p
    } else if p == "/" {
        normalize_virtual_path(&format!("/{c}"))
    } else {
        normalize_virtual_path(&format!("{p}/{c}"))
    }
}

/// Strips trailing slashes from a base URL so path joins stay unambiguous.
pub fn normalize_base_url(raw: &str) -> String {
    raw.trim().trim_end_matches('/').to_string()
}

/// Validates that a remote server `base_url` is a syntactically valid `http://` or `https://` URL.
pub fn validate_http_base_url(raw: &str) -> CoreResult<String> {
    let normalized = normalize_base_url(raw);
    if normalized.is_empty() {
        return Err(CoreError::InvalidArgument(
            "base_url must not be empty".to_string(),
        ));
    }
    let parsed = url::Url::parse(&normalized)
        .map_err(|e| CoreError::InvalidArgument(format!("invalid base_url: {e}")))?;
    if !matches!(parsed.scheme(), "http" | "https") || parsed.host_str().is_none() {
        return Err(CoreError::InvalidArgument(
            "base_url must use http:// or https:// with a valid host".to_string(),
        ));
    }
    Ok(normalized)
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

/// Infers a [`FileType`] from the filename's basename or extension.
///
/// Keeps `.ts` mapped to [`FileType::Video`] (MPEG-TS transport streams) and avoids
/// routing non-ZIP archives (`.xz`, `.bz2`, `.zst`) to [`FileType::Archive`].
pub fn infer_file_type(name: &str, is_dir: bool) -> FileType {
    if is_dir {
        return FileType::Directory;
    }
    let base = name.rsplit(['/', '\\']).next().unwrap_or(name);
    let lower_base = base.to_ascii_lowercase();
    if matches!(
        lower_base.as_str(),
        "dockerfile"
            | "containerfile"
            | "makefile"
            | "cmakelists.txt"
            | "justfile"
            | "readme"
            | "license"
            | "changelog"
            | ".gitignore"
            | ".dockerignore"
            | ".editorconfig"
            | ".env"
    ) {
        return FileType::Text;
    }
    let ext = match lower_base.rsplit_once('.') {
        Some((_, e)) => e,
        None => return FileType::Other,
    };
    match ext {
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
        | "srt" | "ass" | "vtt" | "lrc" | "toml" | "ini" | "rs" | "dart" | "py" | "js" | "jsx"
        | "tsx" | "mjs" | "cjs" | "mts" | "cts" | "go" | "kt" | "kts" | "java" | "c" | "h"
        | "cpp" | "hpp" | "cc" | "cs" | "swift" | "rb" | "php" | "sh" | "bash" | "zsh" | "ps1"
        | "bat" | "cmd" | "html" | "htm" | "css" | "scss" | "less" | "vue" | "svelte" | "sql"
        | "csv" | "tsv" | "conf" | "cfg" | "env" | "properties" | "diff" | "patch" | "rst"
        | "tex" | "gradle" => FileType::Text,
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
            let split_at = name.len().saturating_sub(mext.len());
            name.split_at_checked(split_at).unwrap_or((name, ""))
        } else if let Some(dot) = name.rfind('.') {
            if dot == 0 {
                (name, "")
            } else {
                name.split_at_checked(dot).unwrap_or((name, ""))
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
    format!("{stem} ({}){ext}", uuid::Uuid::new_v4().simple())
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
    fn infer_file_type_expands_code_and_config_while_preserving_ts_video_and_non_zip_archives() {
        // Directories always resolve to Directory regardless of name.
        assert_eq!(infer_file_type("Dockerfile", true), FileType::Directory);
        assert_eq!(infer_file_type("script.py", true), FileType::Directory);

        // CRITICAL: `.ts` stays Video (MPEG-TS transport stream).
        assert_eq!(infer_file_type("clip.ts", false), FileType::Video);
        assert_eq!(infer_file_type("CLIP.TS", false), FileType::Video);
        assert_eq!(infer_file_type("/Movies/stream.ts", false), FileType::Video);
        assert_eq!(infer_file_type("movie.m2ts", false), FileType::Video);

        // CRITICAL: Non-ZIP compressed archives stay Other (not Archive).
        assert_eq!(infer_file_type("backup.tar.xz", false), FileType::Other);
        assert_eq!(infer_file_type("data.bz2", false), FileType::Other);
        assert_eq!(infer_file_type("bundle.zst", false), FileType::Other);
        assert_eq!(infer_file_type("archive.zip", false), FileType::Archive);
        assert_eq!(infer_file_type("comic.cbz", false), FileType::Archive);

        // Expanded safe plain-text code & config extensions map to Text.
        let text_exts = [
            "py",
            "js",
            "jsx",
            "tsx",
            "mjs",
            "cjs",
            "mts",
            "cts",
            "go",
            "kt",
            "kts",
            "java",
            "c",
            "h",
            "cpp",
            "hpp",
            "cc",
            "cs",
            "swift",
            "rb",
            "php",
            "sh",
            "bash",
            "zsh",
            "ps1",
            "bat",
            "cmd",
            "html",
            "htm",
            "css",
            "scss",
            "less",
            "vue",
            "svelte",
            "sql",
            "csv",
            "tsv",
            "conf",
            "cfg",
            "env",
            "properties",
            "diff",
            "patch",
            "rst",
            "tex",
            "gradle",
        ];
        for ext in text_exts {
            let lower = format!("sample.{ext}");
            let upper = format!("/src/SAMPLE.{}", ext.to_ascii_uppercase());
            assert_eq!(
                infer_file_type(&lower, false),
                FileType::Text,
                "{lower} must map to FileType::Text"
            );
            assert_eq!(
                infer_file_type(&upper, false),
                FileType::Text,
                "{upper} must map to FileType::Text"
            );
        }

        // Special extensionless / dotfile basenames map to Text (case-insensitively & in paths).
        let special_names = [
            "Dockerfile",
            "dockerfile",
            "/repo/Dockerfile",
            "Containerfile",
            "Makefile",
            "/repo/Makefile",
            "CMakeLists.txt",
            "Justfile",
            "README",
            "LICENSE",
            "CHANGELOG",
            ".gitignore",
            "/repo/.gitignore",
            ".dockerignore",
            ".editorconfig",
            ".env",
        ];
        for name in special_names {
            assert_eq!(
                infer_file_type(name, false),
                FileType::Text,
                "{name} must map to FileType::Text"
            );
        }

        // Binary / unknown files still fall back to Other.
        assert_eq!(infer_file_type("app.exe", false), FileType::Other);
        assert_eq!(infer_file_type("disk.iso", false), FileType::Other);
        assert_eq!(infer_file_type("no_ext_binary", false), FileType::Other);
    }
}
