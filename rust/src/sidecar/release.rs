//! Release asset discovery, mirror URL validation, bounded checksum fetching,
//! and bounded archive download with SHA-256 / MD5 verification.

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
use std::path::{Path, PathBuf};
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
use std::sync::Arc;
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
use std::time::{Duration, Instant};

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
use futures_util::StreamExt;
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
use md5::{Digest, Md5};
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
use tokio::io::AsyncWriteExt;
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
use tokio::sync::{broadcast, Mutex};

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
use super::status::{build_snapshot, SidecarRuntime};
use crate::error::{CoreError, CoreResult};
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
use crate::models::LocalOpenListStatus;

/// Hard cap on checksum/release JSON metadata downloads (1 MiB).
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
const MAX_METADATA_BYTES: usize = 1024 * 1024;
/// Hard cap on OpenList release archive downloads (256 MiB).
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
const MAX_ARCHIVE_DOWNLOAD_BYTES: u64 = 256 * 1024 * 1024;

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

/// Validates that an optional user-supplied mirror prefix uses `http`/`https`
/// and does not target loopback or link-local metadata endpoints.
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
pub(super) fn validate_mirror_prefix(mirror_prefix: &str) -> CoreResult<()> {
    let trimmed = mirror_prefix.trim();
    if trimmed.is_empty() {
        return Ok(());
    }
    let sample = apply_mirror_prefix("https://github.com/OpenListTeam/OpenList", trimmed);
    let parsed = url::Url::parse(&sample).map_err(|_| {
        CoreError::InvalidArgument("mirror_prefix must be a valid http:// or https:// URL".into())
    })?;
    if !matches!(parsed.scheme(), "http" | "https") {
        return Err(CoreError::InvalidArgument(
            "mirror_prefix must use http:// or https://".to_string(),
        ));
    }
    let Some(host) = parsed.host_str() else {
        return Err(CoreError::InvalidArgument(
            "mirror_prefix is missing a host".to_string(),
        ));
    };
    if crate::proxy::http_client::is_loopback_host(host)
        || crate::proxy::http_client::is_link_local_or_metadata_host(host)
    {
        return Err(CoreError::InvalidArgument(
            "mirror_prefix cannot target loopback or link-local metadata addresses".to_string(),
        ));
    }
    Ok(())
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
        let Some(raw_file) = parts.next() else {
            continue;
        };
        let raw_file = raw_file.trim_start_matches('*');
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

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
async fn read_bounded_utf8(resp: reqwest::Response, max_bytes: usize) -> Option<String> {
    let mut buf = Vec::new();
    let mut stream = resp.bytes_stream();
    while let Some(chunk_res) = stream.next().await {
        let chunk = chunk_res.ok()?;
        if buf.len().saturating_add(chunk.len()) > max_bytes {
            return None;
        }
        buf.extend_from_slice(&chunk);
    }
    String::from_utf8(buf).ok()
}

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
async fn fetch_checksum_from_url(
    http: &reqwest::Client,
    url: &str,
    asset_name: &str,
    is_sha256: bool,
) -> Option<ExpectedChecksum> {
    let resp = http
        .get(url)
        .timeout(Duration::from_secs(15))
        .send()
        .await
        .ok()?;
    if !resp.status().is_success() {
        return None;
    }
    let txt = read_bounded_utf8(resp, MAX_METADATA_BYTES).await?;
    if is_sha256 {
        parse_sha256_for_asset(&txt, asset_name).map(ExpectedChecksum::Sha256)
    } else {
        parse_md5_for_asset(&txt, asset_name).map(ExpectedChecksum::Md5)
    }
}

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
async fn resolve_release_urls(
    http: &reqwest::Client,
    release_api_base: &str,
    release_download_base: &str,
    asset_name: &str,
) -> (Option<String>, String, Option<String>, String) {
    let api_url = format!("{}/releases/latest", release_api_base.trim_end_matches('/'));
    if let Ok(resp) = http
        .get(&api_url)
        .header("Accept", "application/vnd.github+json")
        .timeout(Duration::from_secs(10))
        .send()
        .await
    {
        if resp.status().is_success() {
            if let Some(body) = read_bounded_utf8(resp, MAX_METADATA_BYTES).await {
                if let Ok(json) = serde_json::from_str::<serde_json::Value>(&body) {
                    let tag = json
                        .get("tag_name")
                        .and_then(|v| v.as_str())
                        .map(ToOwned::to_owned);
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
                        let base = release_download_base.trim_end_matches('/');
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
    }

    let base = release_download_base.trim_end_matches('/');
    (
        None,
        format!("{base}/{asset_name}"),
        None,
        format!("{base}/md5.txt"),
    )
}

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
pub(super) struct ReleaseDownloadTarget<'a> {
    pub(super) http: &'a reqwest::Client,
    pub(super) root_dir: &'a Path,
    pub(super) release_api_base: &'a str,
    pub(super) release_download_base: &'a str,
    pub(super) asset_name: &'a str,
    pub(super) mirror: &'a str,
}

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
pub(super) async fn download_release_archive(
    target: ReleaseDownloadTarget<'_>,
    state: &Arc<Mutex<SidecarRuntime>>,
    events: &broadcast::Sender<LocalOpenListStatus>,
    cached_lan_ip: &std::sync::Mutex<Option<(Instant, String)>>,
) -> CoreResult<(Option<String>, PathBuf, i64, i64)> {
    let (tag_opt, raw_asset_url, raw_sha256_url, raw_md5_url) = resolve_release_urls(
        target.http,
        target.release_api_base,
        target.release_download_base,
        target.asset_name,
    )
    .await;
    let download_url = apply_mirror_prefix(&raw_asset_url, target.mirror);

    tokio::fs::create_dir_all(target.root_dir)
        .await
        .map_err(|e| CoreError::Io(format!("failed creating sidecar dir: {e}")))?;

    let mut expected_checksum: Option<ExpectedChecksum> = None;
    if let Some(ref raw_sha) = raw_sha256_url {
        expected_checksum =
            fetch_checksum_from_url(target.http, raw_sha, target.asset_name, true).await;
        if expected_checksum.is_none() && !target.mirror.trim().is_empty() {
            let mirrored_sha = apply_mirror_prefix(raw_sha, target.mirror);
            expected_checksum =
                fetch_checksum_from_url(target.http, &mirrored_sha, target.asset_name, true).await;
        }
    }
    if expected_checksum.is_none() {
        expected_checksum =
            fetch_checksum_from_url(target.http, &raw_md5_url, target.asset_name, false).await;
        if expected_checksum.is_none() && !target.mirror.trim().is_empty() {
            let mirrored_md5 = apply_mirror_prefix(&raw_md5_url, target.mirror);
            expected_checksum =
                fetch_checksum_from_url(target.http, &mirrored_md5, target.asset_name, false).await;
        }
    }
    let expected_checksum = expected_checksum.ok_or_else(|| {
        CoreError::Io(format!(
            "refusing to install OpenList ({}): failed to fetch verified release checksum",
            target.asset_name
        ))
    })?;

    let resp = target
        .http
        .get(&download_url)
        .timeout(Duration::from_secs(600))
        .send()
        .await
        .map_err(|e| {
            CoreError::Network(format!(
                "failed downloading OpenList asset {}: {}",
                target.asset_name,
                e.without_url()
            ))
        })?;
    if !resp.status().is_success() {
        return Err(CoreError::Upstream {
            status: resp.status().as_u16(),
            message: format!("failed downloading OpenList asset {}", target.asset_name),
        });
    }

    if let Some(cl) = resp.content_length() {
        if cl > MAX_ARCHIVE_DOWNLOAD_BYTES {
            return Err(CoreError::Unsupported(format!(
                "OpenList release archive exceeds maximum allowed size ({} MiB)",
                MAX_ARCHIVE_DOWNLOAD_BYTES / (1024 * 1024)
            )));
        }
    }

    let total = resp
        .content_length()
        .and_then(|v| i64::try_from(v).ok())
        .unwrap_or(0);
    let archive_path = target
        .root_dir
        .join(format!("{}.download", target.asset_name));
    let mut md5_hasher = Md5::new();
    let mut sha256_hasher = crate::crypto::Sha256::new();
    let download_res: CoreResult<i64> = async {
        let mut file = tokio::fs::File::create(&archive_path)
            .await
            .map_err(|e| CoreError::Io(format!("failed creating archive temp file: {e}")))?;
        let mut done_u64: u64 = 0;
        let mut last_emit = Instant::now();
        let mut stream = resp.bytes_stream();
        while let Some(chunk_res) = stream.next().await {
            let chunk = chunk_res.map_err(|e| {
                CoreError::Network(format!(
                    "stream error downloading OpenList: {}",
                    e.without_url()
                ))
            })?;
            let chunk_len = u64::try_from(chunk.len()).unwrap_or(u64::MAX);
            done_u64 = done_u64.saturating_add(chunk_len);
            if done_u64 > MAX_ARCHIVE_DOWNLOAD_BYTES {
                return Err(CoreError::Unsupported(format!(
                    "OpenList release archive exceeded maximum allowed size ({} MiB)",
                    MAX_ARCHIVE_DOWNLOAD_BYTES / (1024 * 1024)
                )));
            }
            match expected_checksum {
                ExpectedChecksum::Sha256(_) => sha256_hasher.update(&chunk),
                ExpectedChecksum::Md5(_) => md5_hasher.update(&chunk),
            }
            file.write_all(&chunk)
                .await
                .map_err(|e| CoreError::Io(format!("failed writing archive chunk: {e}")))?;
            let done = i64::try_from(done_u64).unwrap_or(i64::MAX);
            if last_emit.elapsed() >= Duration::from_millis(120) || (total > 0 && done >= total) {
                last_emit = Instant::now();
                let mut guard = state.lock().await;
                guard.download_done_bytes = done;
                guard.download_total_bytes = total;
                let _ = events.send(build_snapshot(
                    target.root_dir,
                    cached_lan_ip,
                    &guard,
                    false,
                ));
            }
        }
        file.flush()
            .await
            .map_err(|e| CoreError::Io(format!("failed flushing archive: {e}")))?;
        Ok(i64::try_from(done_u64).unwrap_or(i64::MAX))
    }
    .await;

    let done = match download_res {
        Ok(n) => n,
        Err(err) => {
            let _ = tokio::fs::remove_file(&archive_path).await;
            return Err(err);
        }
    };

    match expected_checksum {
        ExpectedChecksum::Sha256(expected) => {
            let actual = sha256_hasher.finalize_hex();
            if actual != expected {
                let _ = tokio::fs::remove_file(&archive_path).await;
                return Err(CoreError::Io(format!(
                    "OpenList SHA-256 checksum mismatch (expected {expected}, got {actual})"
                )));
            }
        }
        ExpectedChecksum::Md5(expected) => {
            let actual = format!("{:x}", md5_hasher.finalize());
            if actual != expected {
                let _ = tokio::fs::remove_file(&archive_path).await;
                return Err(CoreError::Io(format!(
                    "OpenList checksum mismatch (expected {expected}, got {actual})"
                )));
            }
        }
    }

    Ok((tag_opt, archive_path, done, total))
}
