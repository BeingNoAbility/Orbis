//! Zero-download HTTP Range online ZIP/CBZ archive peeker and single-entry extractor.
//!
//! Supports:
//! - Standard ZIP and ZIP64 (>4 GiB archive offsets, sizes, and entry counts)
//! - UTF-8 (bit 11) and legacy non-UTF-8 CJK archive filenames (GB18030/GBK & Shift-JIS)
//! - Unconditional CRC-32 integrity verification on extracted entries (`STORE` & `DEFLATE`)
//! - Strict `206 Content-Range` offset validation and 64 MiB decompression cap

use std::io::Read;

use encoding_rs::{GB18030, SHIFT_JIS};
use flate2::read::DeflateDecoder;
use futures_util::StreamExt;
use serde::{Deserialize, Serialize};

use crate::error::{CoreError, CoreResult};
use crate::models::ResolvedStream;

const EOCD_SIGNATURE: u32 = 0x0605_4b50;
const ZIP64_LOCATOR_SIGNATURE: u32 = 0x0706_4b50;
const ZIP64_EOCD_SIGNATURE: u32 = 0x0606_4b50;
const CD_HEADER_SIGNATURE: u32 = 0x0201_4b50;
const LOCAL_HEADER_SIGNATURE: u32 = 0x0403_4b50;
const ZIP64_EXTRA_HEADER_ID: u16 = 0x0001;
const FLAG_ENCRYPTED: u16 = 0x0001;
const FLAG_UTF8: u16 = 0x0800;
const U32_SENTINEL: u32 = 0xFFFF_FFFF;
const TAIL_PROBE_BYTES: u64 = 65_536;
/// Hard safety cap on a single extracted archive entry (64 MiB) to prevent OOM / zip bombs.
pub const MAX_EXTRACT_BYTES: u64 = 64 * 1024 * 1024;
/// Hard safety cap on Central Directory size (16 MiB) to protect low-RAM Android TV devices.
pub const MAX_CENTRAL_DIRECTORY_BYTES: u64 = 16 * 1024 * 1024;
/// Hard safety cap on parsed ZIP entry count to prevent memory exhaustion on pathological archives.
pub const MAX_ARCHIVE_ENTRIES: usize = 100_000;

/// Metadata of a single file or directory inside a remote ZIP/CBZ archive.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ArchiveEntry {
    pub name: String,
    pub is_dir: bool,
    pub compressed_size: i64,
    pub uncompressed_size: i64,
    pub compression_method: i32,
    pub local_header_offset: i64,
    /// Expected IEEE 802.3 CRC-32 checksum from the Central Directory header.
    #[serde(default)]
    pub crc32: u32,
}

/// Peeks all entries of a remote ZIP/CBZ archive by reading only its Central Directory
/// over HTTP Range requests (with full ZIP64 support).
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
    let mut cd_size = u64::from(read_u32_le(&tail, eocd_rel + 12)?);
    let mut cd_offset = u64::from(read_u32_le(&tail, eocd_rel + 16)?);

    // Resolve ZIP64 End of Central Directory Locator + Record if 32-bit sentinels are present.
    if (cd_size == u64::from(U32_SENTINEL) || cd_offset == u64::from(U32_SENTINEL))
        && eocd_rel >= 20
    {
        let loc_rel = eocd_rel - 20;
        if read_u32_le(&tail, loc_rel)? == ZIP64_LOCATOR_SIGNATURE {
            let eocd64_offset = read_u64_le(&tail, loc_rel + 8)?;
            let eocd64_end = eocd64_offset.checked_add(56).ok_or_else(|| {
                CoreError::InvalidArgument("corrupt ZIP64 EOCD offset overflow".to_string())
            })?;
            if eocd64_end > total_len {
                return Err(CoreError::InvalidArgument(
                    "corrupt ZIP64 EOCD offset".to_string(),
                ));
            }
            let eocd64_bytes = if eocd64_offset >= tail_start {
                let s = usize::try_from(eocd64_offset - tail_start).map_err(|_| {
                    CoreError::InvalidArgument("corrupt ZIP64 EOCD relative offset".to_string())
                })?;
                let e = s.checked_add(56).ok_or_else(|| {
                    CoreError::InvalidArgument("corrupt ZIP64 EOCD slice overflow".to_string())
                })?;
                tail.get(s..e)
                    .ok_or_else(|| {
                        CoreError::InvalidArgument(
                            "ZIP64 EOCD out of fetched tail bounds".to_string(),
                        )
                    })?
                    .to_vec()
            } else {
                fetch_range(http, stream, eocd64_offset, eocd64_end - 1).await?
            };
            if eocd64_bytes.len() >= 56 && read_u32_le(&eocd64_bytes, 0)? == ZIP64_EOCD_SIGNATURE {
                if cd_size == u64::from(U32_SENTINEL) {
                    cd_size = read_u64_le(&eocd64_bytes, 40)?;
                }
                if cd_offset == u64::from(U32_SENTINEL) {
                    cd_offset = read_u64_le(&eocd64_bytes, 48)?;
                }
            }
        }
    }

    if cd_size > MAX_CENTRAL_DIRECTORY_BYTES {
        return Err(CoreError::Unsupported(format!(
            "ZIP Central Directory exceeds maximum allowed size ({} MiB)",
            MAX_CENTRAL_DIRECTORY_BYTES / (1024 * 1024)
        )));
    }
    let cd_end = cd_offset.checked_add(cd_size).ok_or_else(|| {
        CoreError::InvalidArgument("corrupt ZIP Central Directory bounds overflow".to_string())
    })?;
    if cd_end > total_len {
        return Err(CoreError::InvalidArgument(
            "corrupt ZIP Central Directory bounds".to_string(),
        ));
    }

    // Reuse bytes already in `tail` if the Central Directory falls completely inside it.
    let cd_bytes = if cd_size == 0 {
        Vec::new()
    } else if cd_offset >= tail_start {
        let rel_start = usize::try_from(cd_offset - tail_start).map_err(|_| {
            CoreError::InvalidArgument("corrupt ZIP Central Directory relative offset".to_string())
        })?;
        let cd_len = usize::try_from(cd_size).map_err(|_| {
            CoreError::InvalidArgument(
                "ZIP Central Directory size exceeds addressable memory".to_string(),
            )
        })?;
        let rel_end = rel_start.checked_add(cd_len).ok_or_else(|| {
            CoreError::InvalidArgument("corrupt ZIP Central Directory slice overflow".to_string())
        })?;
        tail.get(rel_start..rel_end)
            .ok_or_else(|| {
                CoreError::InvalidArgument(
                    "ZIP Central Directory out of fetched tail bounds".to_string(),
                )
            })?
            .to_vec()
    } else {
        fetch_range(http, stream, cd_offset, cd_end - 1).await?
    };

    parse_central_directory(&cd_bytes)
}

/// Extracts a single entry from a remote ZIP/CBZ archive via a targeted HTTP Range request,
/// verifying CRC-32 integrity after decompression. Supports `STORE` (0) and `DEFLATE` (8).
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

    let uncomp_len = u64::try_from(entry.uncompressed_size.max(0)).unwrap_or(u64::MAX);
    if comp_len > MAX_EXTRACT_BYTES || uncomp_len > MAX_EXTRACT_BYTES {
        return Err(CoreError::Unsupported(format!(
            "archive entry exceeds maximum in-memory preview size ({} MiB)",
            MAX_EXTRACT_BYTES / (1024 * 1024)
        )));
    }

    if entry.compression_method == 99 {
        return Err(CoreError::Unsupported(
            "encrypted ZIP entries are not supported for online preview".to_string(),
        ));
    }

    // Fetch local file header (30 bytes) + allowance for filename/extra + compressed data.
    let total_len = resolve_total_len(http, stream).await?;
    if local_off >= total_len {
        return Err(CoreError::InvalidArgument(
            "ZIP local file header offset exceeds archive size".to_string(),
        ));
    }
    let name_len_u64 = u64::try_from(entry.name.len()).unwrap_or(u64::MAX);
    let probe_end = local_off
        .saturating_add(30)
        .saturating_add(name_len_u64)
        .saturating_add(512)
        .saturating_add(comp_len);
    let clamped_end = probe_end.min(total_len.saturating_sub(1));
    let raw = fetch_range(http, stream, local_off, clamped_end).await?;

    if raw.len() < 30 || read_u32_le(&raw, 0)? != LOCAL_HEADER_SIGNATURE {
        return Err(CoreError::InvalidArgument(
            "invalid ZIP local file header signature".to_string(),
        ));
    }
    let local_flags = read_u16_le(&raw, 6)?;
    if (local_flags & FLAG_ENCRYPTED) != 0 {
        return Err(CoreError::Unsupported(
            "encrypted ZIP entries are not supported for online preview".to_string(),
        ));
    }
    let local_crc32 = read_u32_le(&raw, 14)?;
    let expected_crc32 = if entry.crc32 != 0 {
        entry.crc32
    } else {
        local_crc32
    };
    let name_len = usize::from(read_u16_le(&raw, 26)?);
    let extra_len = usize::from(read_u16_le(&raw, 28)?);
    let data_start = 30usize
        .checked_add(name_len)
        .and_then(|v| v.checked_add(extra_len))
        .ok_or_else(|| {
            CoreError::InvalidArgument("ZIP local header length overflow".to_string())
        })?;
    let comp_usize = usize::try_from(comp_len)
        .map_err(|_| CoreError::InvalidArgument("ZIP compressed length overflow".to_string()))?;
    let data_end = data_start
        .checked_add(comp_usize)
        .ok_or_else(|| CoreError::InvalidArgument("ZIP local data range overflow".to_string()))?;

    let compressed = if comp_len == 0 {
        Vec::new()
    } else if let Some(slice) = raw.get(data_start..data_end) {
        slice.to_vec()
    } else {
        // Local header extra field exceeded our initial 512-byte speculative allowance:
        // issue a second exact Range fetch for the payload bytes.
        let data_start_u64 = u64::try_from(data_start).map_err(|_| {
            CoreError::InvalidArgument("ZIP local payload offset overflow".to_string())
        })?;
        let abs_start = local_off.checked_add(data_start_u64).ok_or_else(|| {
            CoreError::InvalidArgument("ZIP local payload offset overflow".to_string())
        })?;
        let abs_end = abs_start.checked_add(comp_len).ok_or_else(|| {
            CoreError::InvalidArgument("ZIP local payload end overflow".to_string())
        })?;
        if abs_end > total_len {
            return Err(CoreError::InvalidArgument(
                "ZIP local entry exceeded archive bounds".to_string(),
            ));
        }
        fetch_range(http, stream, abs_start, abs_end - 1).await?
    };

    let out = match entry.compression_method {
        0 => compressed,
        8 => {
            let cap_hint =
                usize::try_from(uncomp_len.min(MAX_EXTRACT_BYTES)).unwrap_or(4 * 1024 * 1024);
            tokio::task::spawn_blocking(move || -> CoreResult<Vec<u8>> {
                let mut decoder =
                    DeflateDecoder::new(compressed.as_slice()).take(MAX_EXTRACT_BYTES + 1);
                let mut out = Vec::with_capacity(cap_hint.min(4 * 1024 * 1024));
                decoder
                    .read_to_end(&mut out)
                    .map_err(|e| CoreError::Io(format!("deflate decode failed: {e}")))?;
                if u64::try_from(out.len()).unwrap_or(u64::MAX) > MAX_EXTRACT_BYTES {
                    return Err(CoreError::Unsupported(format!(
                        "decompressed archive entry exceeds maximum preview size ({} MiB)",
                        MAX_EXTRACT_BYTES / (1024 * 1024)
                    )));
                }
                Ok(out)
            })
            .await
            .map_err(|e| CoreError::Io(format!("deflate task panicked: {e}")))??
        }
        other => {
            return Err(CoreError::Unsupported(format!(
                "unsupported ZIP compression method {other}"
            )));
        }
    };

    // Always verify CRC-32 (including entries claiming crc32 == 0 for non-empty data).
    let actual_crc32 = crc32fast::hash(&out);
    if actual_crc32 != expected_crc32 {
        return Err(CoreError::Io(format!(
            "ZIP CRC-32 checksum mismatch for '{}' (expected {expected_crc32:#010x}, got {actual_crc32:#010x})",
            entry.name
        )));
    }

    Ok(out)
}

/// Decodes a ZIP entry filename honoring UTF-8 flag bit 11, valid UTF-8 fallback,
/// and automatic GB18030 (GBK) / Shift-JIS detection for legacy CJK archives.
pub fn decode_zip_filename(raw: &[u8], flags: u16) -> String {
    if (flags & FLAG_UTF8) != 0 {
        return String::from_utf8_lossy(raw).into_owned();
    }
    if let Ok(valid) = std::str::from_utf8(raw) {
        return valid.to_string();
    }
    let (gbk, _, gbk_had_err) = GB18030.decode(raw);
    let (sjis, _, sjis_had_err) = SHIFT_JIS.decode(raw);

    match (gbk_had_err, sjis_had_err) {
        (false, true) => gbk.into_owned(),
        (true, false) => sjis.into_owned(),
        _ => {
            // Both decoded cleanly (or both had errors): prefer Shift-JIS when it
            // yields Hiragana/Katakana characters typical of Japanese comic CBZs;
            // otherwise prefer GB18030/GBK for Chinese Windows archives.
            let sjis_kana = sjis.chars().filter(|c| is_japanese_kana(*c)).count();
            let gbk_cjk = gbk.chars().filter(|c| is_cjk_ideograph(*c)).count();
            if sjis_kana > 0 && sjis_kana * 2 >= gbk_cjk {
                sjis.into_owned()
            } else {
                gbk.into_owned()
            }
        }
    }
}

fn is_japanese_kana(c: char) -> bool {
    matches!(u32::from(c), 0x3040..=0x309F | 0x30A0..=0x30FF | 0xFF66..=0xFF9F)
}

fn is_cjk_ideograph(c: char) -> bool {
    matches!(u32::from(c), 0x4E00..=0x9FFF | 0x3400..=0x4DBF)
}

async fn resolve_total_len(http: &reqwest::Client, stream: &ResolvedStream) -> CoreResult<u64> {
    if let Some(len) = stream.content_length {
        if let Ok(positive) = u64::try_from(len) {
            if positive > 0 {
                return Ok(positive);
            }
        }
    }
    let mut req = http
        .head(&stream.url)
        .header(reqwest::header::ACCEPT_ENCODING, "identity");
    for h in &stream.headers {
        req = req.header(h.name.as_str(), h.value.as_str());
    }
    let resp = req.send().await?;
    let status = resp.status();
    if !status.is_success() {
        return Err(CoreError::Upstream {
            status: status.as_u16(),
            message: format!("archive HEAD probe failed with HTTP {}", status.as_u16()),
        });
    }
    resp.headers()
        .get(reqwest::header::CONTENT_LENGTH)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.trim().parse::<u64>().ok())
        .ok_or_else(|| {
            CoreError::Unsupported("upstream did not provide Content-Length for archive".into())
        })
}

fn validate_content_range_start(
    headers: &reqwest::header::HeaderMap,
    expected_start: u64,
) -> CoreResult<()> {
    let Some(raw) = headers
        .get(reqwest::header::CONTENT_RANGE)
        .and_then(|v| v.to_str().ok())
    else {
        return if expected_start == 0 {
            Ok(())
        } else {
            Err(CoreError::Upstream {
                status: 206,
                message: "HTTP 206 response missing Content-Range header".to_string(),
            })
        };
    };
    let parsed_start = raw
        .trim()
        .strip_prefix("bytes ")
        .and_then(|rest| rest.split_once('-'))
        .and_then(|(start_str, _)| start_str.trim().parse::<u64>().ok());
    if parsed_start != Some(expected_start) {
        return Err(CoreError::Upstream {
            status: 206,
            message: format!(
                "HTTP 206 Content-Range start mismatch (expected {expected_start}, header '{raw}')"
            ),
        });
    }
    Ok(())
}

async fn fetch_range(
    http: &reqwest::Client,
    stream: &ResolvedStream,
    start: u64,
    end: u64,
) -> CoreResult<Vec<u8>> {
    if start > end {
        return Err(CoreError::InvalidArgument(format!(
            "invalid archive range bytes={start}-{end}"
        )));
    }
    let expected_u64 = end
        .checked_sub(start)
        .and_then(|d| d.checked_add(1))
        .ok_or_else(|| CoreError::InvalidArgument("archive range length overflow".to_string()))?;
    let max_fetch = MAX_EXTRACT_BYTES.saturating_add(TAIL_PROBE_BYTES);
    if expected_u64 > max_fetch {
        return Err(CoreError::Unsupported(
            "requested archive byte range exceeds safety cap".to_string(),
        ));
    }
    let want_len = usize::try_from(expected_u64)
        .map_err(|_| CoreError::Unsupported("archive range exceeds addressable memory".into()))?;
    let mut req = http
        .get(&stream.url)
        .header(reqwest::header::ACCEPT_ENCODING, "identity")
        .header(reqwest::header::RANGE, format!("bytes={start}-{end}"));
    for h in &stream.headers {
        req = req.header(h.name.as_str(), h.value.as_str());
    }
    let resp = req.send().await?;
    let status = resp.status().as_u16();
    if status == 206 {
        validate_content_range_start(resp.headers(), start)?;
    } else if !(status == 200 && start == 0) {
        return Err(CoreError::Upstream {
            status,
            message: format!("range request bytes={start}-{end} returned {status}"),
        });
    }
    let mut body = resp.bytes_stream();
    let mut buf = Vec::with_capacity(want_len.min(256 * 1024));
    while let Some(chunk_res) = body.next().await {
        let chunk = chunk_res?;
        if buf.len().saturating_add(chunk.len()) >= want_len {
            let remaining = want_len.saturating_sub(buf.len());
            if let Some(slice) = chunk.get(..remaining) {
                buf.extend_from_slice(slice);
            }
            break;
        }
        buf.extend_from_slice(&chunk);
    }
    if buf.len() < want_len {
        return Err(CoreError::Io(format!(
            "truncated archive range bytes={start}-{end}: expected {want_len} bytes, got {}",
            buf.len()
        )));
    }
    Ok(buf)
}

fn find_eocd(buf: &[u8]) -> Option<usize> {
    if buf.len() < 22 {
        return None;
    }
    let max_start = buf.len() - 22;
    for i in (0..=max_start).rev() {
        let sig_bytes: [u8; 4] = buf.get(i..i + 4)?.try_into().ok()?;
        if u32::from_le_bytes(sig_bytes) == EOCD_SIGNATURE {
            let comment_bytes: [u8; 2] = buf.get(i + 20..i + 22)?.try_into().ok()?;
            let comment_len = usize::from(u16::from_le_bytes(comment_bytes));
            if i.checked_add(22).and_then(|v| v.checked_add(comment_len)) == Some(buf.len()) {
                return Some(i);
            }
        }
    }
    None
}

/// Parses Central Directory bytes (supporting ZIP64 extra field `0x0001` & CJK names).
pub fn parse_central_directory(cd: &[u8]) -> CoreResult<Vec<ArchiveEntry>> {
    let mut entries = Vec::new();
    let mut offset = 0usize;
    while offset.checked_add(46).is_some_and(|end| end <= cd.len()) {
        if read_u32_le(cd, offset)? != CD_HEADER_SIGNATURE {
            break;
        }
        if entries.len() >= MAX_ARCHIVE_ENTRIES {
            return Err(CoreError::Unsupported(format!(
                "ZIP archive exceeds maximum supported entry count ({MAX_ARCHIVE_ENTRIES})"
            )));
        }
        let flags = read_u16_le(cd, offset + 8)?;
        let compression_method = i32::from(read_u16_le(cd, offset + 10)?);
        let crc32 = read_u32_le(cd, offset + 16)?;
        let comp32 = read_u32_le(cd, offset + 20)?;
        let uncomp32 = read_u32_le(cd, offset + 24)?;
        let name_len = usize::from(read_u16_le(cd, offset + 28)?);
        let extra_len = usize::from(read_u16_le(cd, offset + 30)?);
        let comment_len = usize::from(read_u16_le(cd, offset + 32)?);
        let local_off32 = read_u32_le(cd, offset + 42)?;

        let name_start = offset + 46;
        let name_end = name_start.checked_add(name_len).ok_or_else(|| {
            CoreError::InvalidArgument("ZIP central directory name length overflow".to_string())
        })?;
        let extra_end = name_end.checked_add(extra_len).ok_or_else(|| {
            CoreError::InvalidArgument("ZIP central directory extra length overflow".to_string())
        })?;
        let next_offset = extra_end.checked_add(comment_len).ok_or_else(|| {
            CoreError::InvalidArgument("ZIP central directory comment length overflow".to_string())
        })?;
        if extra_end > cd.len() || next_offset > cd.len() {
            return Err(CoreError::InvalidArgument(
                "truncated ZIP central directory entry".to_string(),
            ));
        }

        let mut uncompressed_size = u64::from(uncomp32);
        let mut compressed_size = u64::from(comp32);
        let mut local_header_offset = u64::from(local_off32);

        if uncomp32 == U32_SENTINEL || comp32 == U32_SENTINEL || local_off32 == U32_SENTINEL {
            let extra_slice = cd.get(name_end..extra_end).ok_or_else(|| {
                CoreError::InvalidArgument("truncated ZIP64 extra field".to_string())
            })?;
            parse_zip64_extra(
                extra_slice,
                uncomp32 == U32_SENTINEL,
                comp32 == U32_SENTINEL,
                local_off32 == U32_SENTINEL,
                &mut uncompressed_size,
                &mut compressed_size,
                &mut local_header_offset,
            )?;
        }

        let name_slice = cd.get(name_start..name_end).ok_or_else(|| {
            CoreError::InvalidArgument("truncated ZIP entry filename".to_string())
        })?;
        let name = decode_zip_filename(name_slice, flags);
        let is_dir = name.ends_with('/');
        entries.push(ArchiveEntry {
            name,
            is_dir,
            compressed_size: i64::try_from(compressed_size).unwrap_or(i64::MAX),
            uncompressed_size: i64::try_from(uncompressed_size).unwrap_or(i64::MAX),
            compression_method,
            local_header_offset: i64::try_from(local_header_offset).unwrap_or(i64::MAX),
            crc32,
        });
        offset = next_offset;
    }
    Ok(entries)
}

fn parse_zip64_extra(
    extra: &[u8],
    need_uncomp: bool,
    need_comp: bool,
    need_offset: bool,
    uncompressed_size: &mut u64,
    compressed_size: &mut u64,
    local_header_offset: &mut u64,
) -> CoreResult<()> {
    let mut pos = 0usize;
    while pos.checked_add(4).is_some_and(|end| end <= extra.len()) {
        let header_id = read_u16_le(extra, pos)?;
        let data_size = usize::from(read_u16_le(extra, pos + 2)?);
        pos += 4;
        let Some(block_end) = pos.checked_add(data_size) else {
            break;
        };
        let Some(block) = extra.get(pos..block_end) else {
            break;
        };
        if header_id == ZIP64_EXTRA_HEADER_ID {
            let mut cursor = 0usize;
            if need_uncomp && cursor + 8 <= block.len() {
                *uncompressed_size = read_u64_le(block, cursor)?;
                cursor += 8;
            }
            if need_comp && cursor + 8 <= block.len() {
                *compressed_size = read_u64_le(block, cursor)?;
                cursor += 8;
            }
            if need_offset && cursor + 8 <= block.len() {
                *local_header_offset = read_u64_le(block, cursor)?;
            }
            return Ok(());
        }
        pos = block_end;
    }
    Ok(())
}

fn read_u16_le(buf: &[u8], off: usize) -> CoreResult<u16> {
    let bytes: [u8; 2] = off
        .checked_add(2)
        .and_then(|end| buf.get(off..end))
        .and_then(|s| s.try_into().ok())
        .ok_or_else(|| CoreError::InvalidArgument("unexpected EOF reading u16".into()))?;
    Ok(u16::from_le_bytes(bytes))
}

fn read_u32_le(buf: &[u8], off: usize) -> CoreResult<u32> {
    let bytes: [u8; 4] = off
        .checked_add(4)
        .and_then(|end| buf.get(off..end))
        .and_then(|s| s.try_into().ok())
        .ok_or_else(|| CoreError::InvalidArgument("unexpected EOF reading u32".into()))?;
    Ok(u32::from_le_bytes(bytes))
}

fn read_u64_le(buf: &[u8], off: usize) -> CoreResult<u64> {
    let bytes: [u8; 8] = off
        .checked_add(8)
        .and_then(|end| buf.get(off..end))
        .and_then(|s| s.try_into().ok())
        .ok_or_else(|| CoreError::InvalidArgument("unexpected EOF reading u64".into()))?;
    Ok(u64::from_le_bytes(bytes))
}
