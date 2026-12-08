//! Zero-download HTTP Range online ZIP/CBZ archive peeker and single-entry extractor.
//!
//! Supports:
//! - Standard ZIP and ZIP64 (>4 GiB archive offsets, sizes, and entry counts)
//! - UTF-8 (bit 11) and legacy non-UTF-8 CJK archive filenames (GB18030/GBK & Shift-JIS)
//! - CRC-32 integrity verification on extracted entries (`STORE` & `DEFLATE`)
//! - Strict streaming length caps & 64 MiB decompression cap to prevent OOM / zip bombs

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
const FLAG_UTF8: u16 = 0x0800;
const U32_SENTINEL: u32 = 0xFFFF_FFFF;
const TAIL_PROBE_BYTES: u64 = 65_536;
/// Hard safety cap on a single extracted archive entry (64 MiB) to prevent OOM / zip bombs.
pub const MAX_EXTRACT_BYTES: u64 = 64 * 1024 * 1024;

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
    let mut cd_size = read_u32_le(&tail, eocd_rel + 12)? as u64;
    let mut cd_offset = read_u32_le(&tail, eocd_rel + 16)? as u64;

    // Resolve ZIP64 End of Central Directory Locator + Record if 32-bit sentinels are present.
    if (cd_size == u64::from(U32_SENTINEL) || cd_offset == u64::from(U32_SENTINEL))
        && eocd_rel >= 20
    {
        let loc_rel = eocd_rel - 20;
        if read_u32_le(&tail, loc_rel)? == ZIP64_LOCATOR_SIGNATURE {
            let eocd64_offset = read_u64_le(&tail, loc_rel + 8)?;
            let eocd64_bytes =
                if eocd64_offset >= tail_start && eocd64_offset + 56 <= total_len {
                    let s = (eocd64_offset - tail_start) as usize;
                    tail[s..s + 56].to_vec()
                } else if eocd64_offset + 56 <= total_len {
                    fetch_range(http, stream, eocd64_offset, eocd64_offset + 55).await?
                } else {
                    return Err(CoreError::InvalidArgument(
                        "corrupt ZIP64 EOCD offset".to_string(),
                    ));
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

    if cd_offset.saturating_add(cd_size) > total_len {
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
    let local_crc32 = read_u32_le(&raw, 14)?;
    let expected_crc32 = if entry.crc32 != 0 {
        entry.crc32
    } else {
        local_crc32
    };
    let name_len = read_u16_le(&raw, 26)? as usize;
    let extra_len = read_u16_le(&raw, 28)? as usize;
    let data_start = 30 + name_len + extra_len;
    let data_end = data_start + comp_len as usize;

    let compressed = if data_end <= raw.len() {
        raw[data_start..data_end].to_vec()
    } else {
        return Err(CoreError::InvalidArgument(
            "ZIP local entry exceeded fetched range".to_string(),
        ));
    };

    let out = match entry.compression_method {
        0 => compressed,
        8 => {
            let cap_hint = (uncomp_len.min(MAX_EXTRACT_BYTES)) as usize;
            tokio::task::spawn_blocking(move || -> CoreResult<Vec<u8>> {
                let mut decoder = DeflateDecoder::new(&compressed[..]).take(MAX_EXTRACT_BYTES + 1);
                let mut out = Vec::with_capacity(cap_hint.min(4 * 1024 * 1024));
                decoder
                    .read_to_end(&mut out)
                    .map_err(|e| CoreError::Io(format!("deflate decode failed: {e}")))?;
                if (out.len() as u64) > MAX_EXTRACT_BYTES {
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

    if expected_crc32 != 0 {
        let actual_crc32 = crc32fast::hash(&out);
        if actual_crc32 != expected_crc32 {
            return Err(CoreError::Io(format!(
                "ZIP CRC-32 checksum mismatch for '{}' (expected {expected_crc32:#010x}, got {actual_crc32:#010x})",
                entry.name
            )));
        }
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
    matches!(c as u32, 0x3040..=0x309F | 0x30A0..=0x30FF | 0xFF66..=0xFF9F)
}

fn is_cjk_ideograph(c: char) -> bool {
    matches!(c as u32, 0x4E00..=0x9FFF | 0x3400..=0x4DBF)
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
    // Cap streamed body length to the requested range size (+ safety bound) so an
    // upstream that ignores Range and responds `200 OK` on a huge archive cannot OOM.
    let want_len = usize::try_from(end.saturating_sub(start).saturating_add(1))
        .unwrap_or(MAX_EXTRACT_BYTES as usize)
        .min((MAX_EXTRACT_BYTES as usize).saturating_add(TAIL_PROBE_BYTES as usize));
    let mut stream = resp.bytes_stream();
    let mut buf = Vec::with_capacity(want_len.min(256 * 1024));
    while let Some(chunk_res) = stream.next().await {
        let chunk = chunk_res?;
        if buf.len().saturating_add(chunk.len()) >= want_len {
            let remaining = want_len.saturating_sub(buf.len());
            buf.extend_from_slice(&chunk[..remaining]);
            break;
        }
        buf.extend_from_slice(&chunk);
    }
    Ok(buf)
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

/// Parses Central Directory bytes (supporting ZIP64 extra field `0x0001` & CJK names).
pub fn parse_central_directory(cd: &[u8]) -> CoreResult<Vec<ArchiveEntry>> {
    let mut entries = Vec::new();
    let mut offset = 0usize;
    while offset + 46 <= cd.len() {
        if read_u32_le(cd, offset)? != CD_HEADER_SIGNATURE {
            break;
        }
        let flags = read_u16_le(cd, offset + 8)?;
        let compression_method = i32::from(read_u16_le(cd, offset + 10)?);
        let crc32 = read_u32_le(cd, offset + 16)?;
        let comp32 = read_u32_le(cd, offset + 20)?;
        let uncomp32 = read_u32_le(cd, offset + 24)?;
        let name_len = read_u16_le(cd, offset + 28)? as usize;
        let extra_len = read_u16_le(cd, offset + 30)? as usize;
        let comment_len = read_u16_le(cd, offset + 32)? as usize;
        let local_off32 = read_u32_le(cd, offset + 42)?;

        let name_start = offset + 46;
        let name_end = name_start + name_len;
        let extra_end = name_end + extra_len;
        if extra_end > cd.len() {
            return Err(CoreError::InvalidArgument(
                "truncated ZIP central directory entry".to_string(),
            ));
        }

        let mut uncompressed_size = u64::from(uncomp32);
        let mut compressed_size = u64::from(comp32);
        let mut local_header_offset = u64::from(local_off32);

        if uncomp32 == U32_SENTINEL || comp32 == U32_SENTINEL || local_off32 == U32_SENTINEL {
            parse_zip64_extra(
                &cd[name_end..extra_end],
                uncomp32 == U32_SENTINEL,
                comp32 == U32_SENTINEL,
                local_off32 == U32_SENTINEL,
                &mut uncompressed_size,
                &mut compressed_size,
                &mut local_header_offset,
            )?;
        }

        let name = decode_zip_filename(&cd[name_start..name_end], flags);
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
        offset = extra_end + comment_len;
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
    while pos + 4 <= extra.len() {
        let header_id = read_u16_le(extra, pos)?;
        let data_size = read_u16_le(extra, pos + 2)? as usize;
        pos += 4;
        if pos + data_size > extra.len() {
            break;
        }
        if header_id == ZIP64_EXTRA_HEADER_ID {
            let block = &extra[pos..pos + data_size];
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
        pos += data_size;
    }
    Ok(())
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

fn read_u64_le(buf: &[u8], off: usize) -> CoreResult<u64> {
    if off + 8 > buf.len() {
        return Err(CoreError::InvalidArgument(
            "unexpected EOF reading u64".into(),
        ));
    }
    Ok(u64::from_le_bytes([
        buf[off],
        buf[off + 1],
        buf[off + 2],
        buf[off + 3],
        buf[off + 4],
        buf[off + 5],
        buf[off + 6],
        buf[off + 7],
    ]))
}
