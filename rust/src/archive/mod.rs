//! Zero-download HTTP Range online ZIP/CBZ archive peeker and single-entry extractor.
//!
//! Instead of downloading a multi-hundred-megabyte `.zip` or `.cbz` comic archive,
//! this module fetches only the tail 64 KiB via `HTTP Range`, locates the ZIP
//! End of Central Directory (EOCD) record, parses the Central Directory headers,
//! and extracts individual entries on demand via a second targeted `Range` fetch.

use std::io::Read;

use flate2::read::DeflateDecoder;
use serde::{Deserialize, Serialize};

use crate::error::{CoreError, CoreResult};
use crate::models::ResolvedStream;

const EOCD_SIGNATURE: u32 = 0x0605_4b50;
const CD_HEADER_SIGNATURE: u32 = 0x0201_4b50;
const LOCAL_HEADER_SIGNATURE: u32 = 0x0403_4b50;
const TAIL_PROBE_BYTES: u64 = 65_536;

/// Metadata of a single file or directory inside a remote ZIP/CBZ archive.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ArchiveEntry {
    pub name: String,
    pub is_dir: bool,
    pub compressed_size: i64,
    pub uncompressed_size: i64,
    pub compression_method: i32,
    pub local_header_offset: i64,
}

/// Peeks all entries of a remote ZIP/CBZ archive by reading only its Central Directory
/// over HTTP Range requests.
pub async fn peek_zip_entries(
    http: &reqwest::Client,
    stream: &ResolvedStream,
) -> CoreResult<Vec<ArchiveEntry>> {
    let total_len = resolve_total_len(http, stream).await?;
    if total_len < 22 {
        return Err(CoreError::InvalidArgument(
            "file too small to be a valid ZIP archive".to_string(),
        ));
    }

    let tail_start = total_len.saturating_sub(TAIL_PROBE_BYTES);
    let tail = fetch_range(http, stream, tail_start, total_len - 1).await?;

    let eocd_rel = find_eocd(&tail).ok_or_else(|| {
        CoreError::InvalidArgument("ZIP End of Central Directory not found".to_string())
    })?;
    let cd_size = read_u32_le(&tail, eocd_rel + 12)? as u64;
    let cd_offset = read_u32_le(&tail, eocd_rel + 16)? as u64;

    if cd_offset + cd_size > total_len {
        return Err(CoreError::InvalidArgument(
            "corrupt ZIP Central Directory bounds".to_string(),
        ));
    }

    // Reuse bytes already in `tail` if the Central Directory falls completely inside it.
    let cd_bytes = if cd_offset >= tail_start && (cd_offset + cd_size) <= total_len {
        let rel_start = (cd_offset - tail_start) as usize;
        let rel_end = rel_start + cd_size as usize;
        tail[rel_start..rel_end].to_vec()
    } else if cd_size == 0 {
        Vec::new()
    } else {
        fetch_range(http, stream, cd_offset, cd_offset + cd_size - 1).await?
    };

    parse_central_directory(&cd_bytes)
}

/// Extracts a single entry from a remote ZIP/CBZ archive via a targeted HTTP Range request.
/// Supports `STORE` (0) and `DEFLATE` (8).
pub async fn extract_zip_entry(
    http: &reqwest::Client,
    stream: &ResolvedStream,
    entry: &ArchiveEntry,
) -> CoreResult<Vec<u8>> {
    if entry.is_dir {
        return Ok(Vec::new());
    }
    let local_off = u64::try_from(entry.local_header_offset)
        .map_err(|_| CoreError::InvalidArgument("negative local_header_offset".to_string()))?;
    let comp_len = u64::try_from(entry.compressed_size)
        .map_err(|_| CoreError::InvalidArgument("negative compressed_size".to_string()))?;

    // Fetch local file header (30 bytes) + generous allowance for filename/extra + compressed data.
    let probe_end = local_off + 30 + entry.name.len() as u64 + 512 + comp_len;
    let total_len = resolve_total_len(http, stream).await?;
    let clamped_end = probe_end.min(total_len.saturating_sub(1));
    let raw = fetch_range(http, stream, local_off, clamped_end).await?;

    if raw.len() < 30 || read_u32_le(&raw, 0)? != LOCAL_HEADER_SIGNATURE {
        return Err(CoreError::InvalidArgument(
            "invalid ZIP local file header signature".to_string(),
        ));
    }
    let name_len = read_u16_le(&raw, 26)? as usize;
    let extra_len = read_u16_le(&raw, 28)? as usize;
    let data_start = 30 + name_len + extra_len;
    let data_end = data_start + comp_len as usize;

    let compressed = if data_end <= raw.len() {
        &raw[data_start..data_end]
    } else {
        return Err(CoreError::InvalidArgument(
            "ZIP local entry exceeded fetched range".to_string(),
        ));
    };

    match entry.compression_method {
        0 => Ok(compressed.to_vec()),
        8 => {
            let mut decoder = DeflateDecoder::new(compressed);
            let mut out = Vec::with_capacity(entry.uncompressed_size.max(0) as usize);
            decoder
                .read_to_end(&mut out)
                .map_err(|e| CoreError::Io(format!("deflate decode failed: {e}")))?;
            Ok(out)
        }
        other => Err(CoreError::Unsupported(format!(
            "unsupported ZIP compression method {other}"
        ))),
    }
}

async fn resolve_total_len(http: &reqwest::Client, stream: &ResolvedStream) -> CoreResult<u64> {
    if let Some(len) = stream.content_length {
        if len > 0 {
            return Ok(len as u64);
        }
    }
    let mut req = http.head(&stream.url);
    for h in &stream.headers {
        req = req.header(h.name.as_str(), h.value.as_str());
    }
    let resp = req.send().await?;
    resp.headers()
        .get(reqwest::header::CONTENT_LENGTH)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.trim().parse::<u64>().ok())
        .ok_or_else(|| {
            CoreError::Unsupported("upstream did not provide Content-Length for archive".into())
        })
}

async fn fetch_range(
    http: &reqwest::Client,
    stream: &ResolvedStream,
    start: u64,
    end: u64,
) -> CoreResult<Vec<u8>> {
    let mut req = http
        .get(&stream.url)
        .header(reqwest::header::RANGE, format!("bytes={start}-{end}"));
    for h in &stream.headers {
        req = req.header(h.name.as_str(), h.value.as_str());
    }
    let resp = req.send().await?;
    let status = resp.status().as_u16();
    if status != 206 && !(status == 200 && start == 0) {
        return Err(CoreError::Upstream {
            status,
            message: format!("range request bytes={start}-{end} returned {status}"),
        });
    }
    Ok(resp.bytes().await?.to_vec())
}

fn find_eocd(buf: &[u8]) -> Option<usize> {
    if buf.len() < 22 {
        return None;
    }
    let max_start = buf.len() - 22;
    for i in (0..=max_start).rev() {
        if u32::from_le_bytes([buf[i], buf[i + 1], buf[i + 2], buf[i + 3]]) == EOCD_SIGNATURE {
            let comment_len = u16::from_le_bytes([buf[i + 20], buf[i + 21]]) as usize;
            if i + 22 + comment_len == buf.len() {
                return Some(i);
            }
        }
    }
    None
}

fn parse_central_directory(cd: &[u8]) -> CoreResult<Vec<ArchiveEntry>> {
    let mut entries = Vec::new();
    let mut offset = 0usize;
    while offset + 46 <= cd.len() {
        if read_u32_le(cd, offset)? != CD_HEADER_SIGNATURE {
            break;
        }
        let compression_method = i32::from(read_u16_le(cd, offset + 10)?);
        let compressed_size = i64::from(read_u32_le(cd, offset + 20)?);
        let uncompressed_size = i64::from(read_u32_le(cd, offset + 24)?);
        let name_len = read_u16_le(cd, offset + 28)? as usize;
        let extra_len = read_u16_le(cd, offset + 30)? as usize;
        let comment_len = read_u16_le(cd, offset + 32)? as usize;
        let local_header_offset = i64::from(read_u32_le(cd, offset + 42)?);

        let name_start = offset + 46;
        let name_end = name_start + name_len;
        if name_end > cd.len() {
            return Err(CoreError::InvalidArgument(
                "truncated ZIP central directory entry".to_string(),
            ));
        }
        let name = String::from_utf8_lossy(&cd[name_start..name_end]).to_string();
        let is_dir = name.ends_with('/');
        entries.push(ArchiveEntry {
            name,
            is_dir,
            compressed_size,
            uncompressed_size,
            compression_method,
            local_header_offset,
        });
        offset = name_end + extra_len + comment_len;
    }
    Ok(entries)
}

fn read_u16_le(buf: &[u8], off: usize) -> CoreResult<u16> {
    if off + 2 > buf.len() {
        return Err(CoreError::InvalidArgument(
            "unexpected EOF reading u16".into(),
        ));
    }
    Ok(u16::from_le_bytes([buf[off], buf[off + 1]]))
}

fn read_u32_le(buf: &[u8], off: usize) -> CoreResult<u32> {
    if off + 4 > buf.len() {
        return Err(CoreError::InvalidArgument(
            "unexpected EOF reading u32".into(),
        ));
    }
    Ok(u32::from_le_bytes([
        buf[off],
        buf[off + 1],
        buf[off + 2],
        buf[off + 3],
    ]))
}

/// Maximum tarball size loaded for remote peek/extract (64 MiB safety cap).
const MAX_TAR_PEEK_BYTES: u64 = 64 * 1024 * 1024;

/// Lists entries inside a `.tar`, `.tar.gz`, or `.tgz` archive streamed from [stream].
pub async fn peek_tar_entries(
    http: &reqwest::Client,
    stream: &ResolvedStream,
    gzipped: bool,
) -> CoreResult<Vec<ArchiveEntry>> {
    let raw = fetch_bounded_archive_bytes(http, stream, MAX_TAR_PEEK_BYTES).await?;
    parse_tar_entries(&raw, gzipped)
}

/// Extracts one file from a `.tar`, `.tar.gz`, or `.tgz` archive.
pub async fn extract_tar_entry(
    http: &reqwest::Client,
    stream: &ResolvedStream,
    entry_name: &str,
    gzipped: bool,
) -> CoreResult<Vec<u8>> {
    let raw = fetch_bounded_archive_bytes(http, stream, MAX_TAR_PEEK_BYTES).await?;
    extract_tar_bytes(&raw, entry_name, gzipped)
}

async fn fetch_bounded_archive_bytes(
    http: &reqwest::Client,
    stream: &ResolvedStream,
    max_bytes: u64,
) -> CoreResult<Vec<u8>> {
    if let Some(len) = stream.content_length {
        if len as u64 > max_bytes {
            return Err(CoreError::Unsupported(format!(
                "tar archive exceeds {} MiB inline preview limit",
                max_bytes / (1024 * 1024)
            )));
        }
    }
    let mut req = http.get(&stream.url);
    for h in &stream.headers {
        req = req.header(h.name.as_str(), h.value.as_str());
    }
    let resp = req.send().await?;
    if !resp.status().is_success() {
        return Err(CoreError::Network(format!(
            "archive fetch failed with HTTP {}",
            resp.status().as_u16()
        )));
    }
    let bytes = resp.bytes().await?;
    if bytes.len() as u64 > max_bytes {
        return Err(CoreError::Unsupported(format!(
            "tar archive exceeds {} MiB inline preview limit",
            max_bytes / (1024 * 1024)
        )));
    }
    Ok(bytes.to_vec())
}

fn parse_tar_entries(raw: &[u8], gzipped: bool) -> CoreResult<Vec<ArchiveEntry>> {
    use std::io::Cursor;
    let reader: Box<dyn std::io::Read> = if gzipped {
        Box::new(flate2::read::GzDecoder::new(Cursor::new(raw)))
    } else {
        Box::new(Cursor::new(raw))
    };
    let mut archive = tar::Archive::new(reader);
    let mut out = Vec::new();
    let entries = archive
        .entries()
        .map_err(|e| CoreError::Io(format!("invalid tar archive: {e}")))?;
    for entry_res in entries {
        let entry = entry_res.map_err(|e| CoreError::Io(format!("tar entry error: {e}")))?;
        let path = entry
            .path()
            .map_err(|e| CoreError::Io(format!("tar path error: {e}")))?
            .to_string_lossy()
            .to_string();
        let is_dir = entry.header().entry_type().is_dir();
        let size = entry.header().size().unwrap_or(0);
        out.push(ArchiveEntry {
            name: path,
            is_dir,
            compressed_size: size as i64,
            uncompressed_size: size as i64,
            compression_method: if gzipped { 8 } else { 0 },
            local_header_offset: 0,
        });
    }
    Ok(out)
}

fn extract_tar_bytes(raw: &[u8], target_name: &str, gzipped: bool) -> CoreResult<Vec<u8>> {
    use std::io::{Cursor, Read};
    let reader: Box<dyn std::io::Read> = if gzipped {
        Box::new(flate2::read::GzDecoder::new(Cursor::new(raw)))
    } else {
        Box::new(Cursor::new(raw))
    };
    let mut archive = tar::Archive::new(reader);
    let entries = archive
        .entries()
        .map_err(|e| CoreError::Io(format!("invalid tar archive: {e}")))?;
    for entry_res in entries {
        let mut entry = entry_res.map_err(|e| CoreError::Io(format!("tar entry error: {e}")))?;
        let path = entry
            .path()
            .map_err(|e| CoreError::Io(format!("tar path error: {e}")))?
            .to_string_lossy()
            .to_string();
        if path == target_name {
            let mut buf = Vec::new();
            entry
                .read_to_end(&mut buf)
                .map_err(|e| CoreError::Io(format!("tar read error: {e}")))?;
            return Ok(buf);
        }
    }
    Err(CoreError::NotFound(format!("archive entry {target_name}")))
}
