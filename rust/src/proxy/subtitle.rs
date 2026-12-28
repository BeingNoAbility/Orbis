//! Automatic non-UTF-8 -> UTF-8 subtitle transcoding and byte-bounded subtitle cache pool.

use std::collections::{HashMap, VecDeque};

use axum::body::Body;
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use bytes::Bytes;
use futures_util::StreamExt;
use tokio::io::AsyncReadExt;

use super::local_stream::{
    build_bytes_response, copy_forwarded_headers, guess_mime_from_url, map_local_io_error_response,
    open_local_file_checked, serve_local_file,
};
use super::{handle_remote_passthrough, send_with_refresh, ProxySession, ProxyState};

/// Hard memory cap (16 MiB) for buffering external text subtitles during automatic
/// non-UTF-8 -> UTF-8 transcoding; larger files transparently fall back to raw streaming.
pub const MAX_SUBTITLE_TRANSCODE_BYTES: usize = 16 * 1024 * 1024;

/// Global RAM ceiling across all cached transcoded subtitle sessions (32 MiB; clamped to
/// `max_cache_bytes` on low-RAM TV devices).
pub(crate) const MAX_GLOBAL_SUBTITLE_CACHE_BYTES: usize = 32 * 1024 * 1024;

/// Prefix sample size (64 KiB) used to detect legacy subtitle charsets before performing
/// a single full decode pass.
const SUBTITLE_DETECT_SAMPLE_BYTES: usize = 64 * 1024;

#[derive(Clone)]
pub(crate) struct TranscodedSubtitle {
    pub(crate) bytes: Bytes,
    pub(crate) content_type: String,
}

/// Global byte-bounded FIFO cache for transcoded external text subtitles.
#[derive(Default)]
pub(crate) struct SubtitleCachePool {
    entries: HashMap<String, TranscodedSubtitle>,
    order: VecDeque<String>,
    total_bytes: usize,
}

impl SubtitleCachePool {
    pub(crate) fn get(&self, session_id: &str) -> Option<TranscodedSubtitle> {
        self.entries.get(session_id).cloned()
    }

    pub(crate) fn insert(
        &mut self,
        session_id: String,
        sub: TranscodedSubtitle,
        max_total_bytes: usize,
    ) {
        let entry_len = sub.bytes.len();
        if entry_len > max_total_bytes {
            return;
        }
        if let Some(prev) = self.entries.remove(&session_id) {
            self.total_bytes = self.total_bytes.saturating_sub(prev.bytes.len());
            self.order.retain(|k| *k != session_id);
        }
        while self.total_bytes.saturating_add(entry_len) > max_total_bytes {
            let Some(oldest) = self.order.pop_front() else {
                break;
            };
            if let Some(evicted) = self.entries.remove(&oldest) {
                self.total_bytes = self.total_bytes.saturating_sub(evicted.bytes.len());
            }
        }
        self.total_bytes = self.total_bytes.saturating_add(entry_len);
        self.order.push_back(session_id.clone());
        self.entries.insert(session_id, sub);
    }

    pub(crate) fn remove(&mut self, session_id: &str) {
        if let Some(prev) = self.entries.remove(session_id) {
            self.total_bytes = self.total_bytes.saturating_sub(prev.bytes.len());
            self.order.retain(|k| k != session_id);
        }
    }
}

/// Returns true if the virtual/file path refers to a text-based subtitle format
/// eligible for automatic non-UTF-8 -> UTF-8 transcoding (excludes binary `.sup`/`.idx`).
pub fn is_text_subtitle_path(path: &str) -> bool {
    let clean = path.split(['?', '#']).next().unwrap_or(path);
    let Some((_, ext)) = clean.rsplit_once('.') else {
        return false;
    };
    matches!(
        ext.to_ascii_lowercase().as_str(),
        "srt" | "ass" | "ssa" | "vtt" | "sub" | "lrc"
    )
}

/// Automatically converts non-UTF-8 text subtitles (`UTF-16 LE/BE`, `GB18030`/`GBK`,
/// `Big5`, `Shift-JIS`, `Windows-1252`) to BOM-free UTF-8.
///
/// Returns `(payload, is_utf8_text)`. Already-valid UTF-8 is returned without re-encoding
/// (stripping any leading UTF-8 BOM). Binary streams such as VobSub MPEG-PS `.sub` files
/// are detected and returned untouched with `is_utf8_text = false`.
pub fn transcode_text_subtitle_utf8(raw: &[u8]) -> (Bytes, bool) {
    if raw.is_empty() {
        return (Bytes::new(), true);
    }

    // 1. UTF-8 BOM (EF BB BF) -> strip BOM if rest is valid UTF-8.
    if let Some(rest) = raw.strip_prefix(&[0xEF, 0xBB, 0xBF]) {
        if std::str::from_utf8(rest).is_ok() {
            return (Bytes::copy_from_slice(rest), true);
        }
    }

    // 2. UTF-16 LE / BE BOM (skip UTF-32 LE BOM `FF FE 00 00`).
    if raw.starts_with(&[0xFF, 0xFE]) && !raw.starts_with(&[0xFF, 0xFE, 0x00, 0x00]) {
        let (cow, _) = encoding_rs::UTF_16LE.decode_with_bom_removal(raw);
        return (Bytes::from(cow.into_owned().into_bytes()), true);
    }
    if raw.starts_with(&[0xFE, 0xFF]) {
        let (cow, _) = encoding_rs::UTF_16BE.decode_with_bom_removal(raw);
        return (Bytes::from(cow.into_owned().into_bytes()), true);
    }

    // 3. Binary guard (e.g. VobSub MPEG-PS `.sub`, PGS `PG`, or unexpected NUL bytes).
    if raw.starts_with(&[0x00, 0x00, 0x01, 0xBA]) || raw.starts_with(b"PG") || raw.contains(&0) {
        return (Bytes::copy_from_slice(raw), false);
    }

    // 4. Fast path: already valid UTF-8.
    if std::str::from_utf8(raw).is_ok() {
        return (Bytes::copy_from_slice(raw), true);
    }

    // 5. Legacy charset detection & transcoding on a 64 KiB prefix sample.
    let sample = match raw.get(..SUBTITLE_DETECT_SAMPLE_BYTES) {
        Some(prefix) => match prefix.iter().rposition(|&b| b == b'\n') {
            Some(nl) if nl > 0 => prefix.get(..=nl).unwrap_or(prefix),
            _ => prefix,
        },
        None => raw,
    };

    let (gb_sample, _) = encoding_rs::GB18030.decode_without_bom_handling(sample);
    let gb_score = score_gb18030(sample, &gb_sample);

    let (big5_sample, _) = encoding_rs::BIG5.decode_without_bom_handling(sample);
    let big5_score = score_big5(sample, &big5_sample);

    let (sjis_sample, _) = encoding_rs::SHIFT_JIS.decode_without_bom_handling(sample);
    let sjis_score = score_shift_jis(&sjis_sample);

    let (_win_sample, _) = encoding_rs::WINDOWS_1252.decode_without_bom_handling(sample);
    let win_score = score_windows_1252(sample);

    let mut best_score = gb_score;
    let mut best_encoding: &'static encoding_rs::Encoding = encoding_rs::GB18030;

    if big5_score > best_score {
        best_score = big5_score;
        best_encoding = encoding_rs::BIG5;
    }
    if sjis_score > best_score {
        best_score = sjis_score;
        best_encoding = encoding_rs::SHIFT_JIS;
    }
    if win_score > best_score {
        best_encoding = encoding_rs::WINDOWS_1252;
    }

    let (decoded, _) = best_encoding.decode_without_bom_handling(raw);
    (Bytes::from(decoded.into_owned().into_bytes()), true)
}

fn count_bad_decoded_chars(decoded: &str) -> (i64, i64) {
    let mut replacements = 0i64;
    let mut ctrl = 0i64;
    for ch in decoded.chars() {
        if ch == '\u{FFFD}' {
            replacements += 1;
        } else if u32::from(ch) < 0x20 && ch != '\t' && ch != '\n' && ch != '\r' {
            ctrl += 1;
        }
    }
    (replacements, ctrl)
}

fn score_gb18030(raw: &[u8], decoded: &str) -> i64 {
    let (replacements, ctrl) = count_bad_decoded_chars(decoded);
    let mut score = -50 * replacements - 20 * ctrl;
    let mut i = 0usize;
    while let Some(&b1) = raw.get(i) {
        if b1 < 0x80 {
            i += 1;
            continue;
        }
        if let Some(&b2) = raw.get(i + 1) {
            if (0x81..=0xFE).contains(&b1) && (0x40..=0xFE).contains(&b2) && b2 != 0x7F {
                if ((0xA1..=0xA9).contains(&b1) || (0xB0..=0xD7).contains(&b1))
                    && (0xA1..=0xFE).contains(&b2)
                {
                    score += 4;
                } else if (0xD8..=0xF7).contains(&b1) && (0xA1..=0xFE).contains(&b2) {
                    score += 2;
                }
                i += 2;
                continue;
            }
            if (0x81..=0xFE).contains(&b1) && (0x30..=0x39).contains(&b2) && i + 3 < raw.len() {
                i += 4;
                continue;
            }
        }
        i += 1;
    }
    score
}

fn score_big5(raw: &[u8], decoded: &str) -> i64 {
    let (replacements, ctrl) = count_bad_decoded_chars(decoded);
    let mut score = -50 * replacements - 20 * ctrl;
    let mut i = 0usize;
    while let Some(&b1) = raw.get(i) {
        if b1 < 0x80 {
            i += 1;
            continue;
        }
        if let Some(&b2) = raw.get(i + 1) {
            let valid_trail = (0x40..=0x7E).contains(&b2) || (0xA1..=0xFE).contains(&b2);
            if (0xA1..=0xF9).contains(&b1) && valid_trail {
                let in_level1 =
                    (0xA1..=0xC5).contains(&b1) || (b1 == 0xC6 && (0x40..=0x7E).contains(&b2));
                if in_level1 {
                    if (0x40..=0x7E).contains(&b2) {
                        score += 5;
                    } else {
                        score += 3;
                    }
                } else if (0xC9..=0xF9).contains(&b1) {
                    score += 1;
                }
                i += 2;
                continue;
            }
        }
        i += 1;
    }
    score
}

fn score_shift_jis(decoded: &str) -> i64 {
    let (replacements, ctrl) = count_bad_decoded_chars(decoded);
    let mut score = -50 * replacements - 20 * ctrl;
    for ch in decoded.chars() {
        match ch {
            '\u{3040}'..='\u{30FF}' => score += 6,
            '\u{3000}'..='\u{303F}' | '\u{FF01}'..='\u{FF5E}' => score += 3,
            '\u{4E00}'..='\u{9FFF}' => score += 2,
            '\u{FF61}'..='\u{FF9F}' => score -= 3,
            _ => {}
        }
    }
    score
}

fn score_windows_1252(raw: &[u8]) -> i64 {
    let mut score = 0i64;
    for (idx, &b) in raw.iter().enumerate() {
        if b < 0x80 {
            continue;
        }
        if matches!(b, 0x81 | 0x8D | 0x8F | 0x90 | 0x9D) {
            score -= 10;
            continue;
        }
        let prev_high = idx
            .checked_sub(1)
            .and_then(|p| raw.get(p))
            .is_some_and(|&v| v >= 0x80);
        let next_high = raw.get(idx + 1).is_some_and(|&v| v >= 0x80);
        if !prev_high && !next_high {
            score += 3;
        } else {
            score -= 2;
        }
    }
    score
}

/// Serves an external text subtitle stream, transparently transcoding non-UTF-8 files
/// (`<= MAX_SUBTITLE_TRANSCODE_BYTES`) to UTF-8 with accurate `Content-Length` & Range support.
pub(crate) async fn serve_text_subtitle(
    state: &ProxyState,
    session_id: &str,
    session: &ProxySession,
    range_str: Option<&str>,
    head_only: bool,
) -> Response {
    if let Some(cached) = state.subtitle_cache_pool.lock().await.get(session_id) {
        return build_bytes_response(&cached.bytes, &cached.content_type, range_str, head_only);
    }

    let _singleflight = session.subtitle_fetch_lock.lock().await;
    if let Some(cached) = state.subtitle_cache_pool.lock().await.get(session_id) {
        return build_bytes_response(&cached.bytes, &cached.content_type, range_str, head_only);
    }

    let max_transcode_u64 = u64::try_from(MAX_SUBTITLE_TRANSCODE_BYTES).unwrap_or(u64::MAX);
    let max_transcode_i64 = i64::try_from(MAX_SUBTITLE_TRANSCODE_BYTES).unwrap_or(i64::MAX);

    let (resolved, _) = session.current_stream().await;
    if let Some(local_path) = resolved.url.strip_prefix("local://") {
        let (file, meta) = match open_local_file_checked(local_path).await {
            Ok(pair) => pair,
            Err(resp) => return resp,
        };
        if meta.len() > max_transcode_u64 {
            drop(file);
            return serve_local_file(local_path, range_str, head_only).await;
        }
        let cap_hint = usize::try_from(meta.len())
            .unwrap_or(16 * 1024)
            .min(256 * 1024);
        let mut raw = Vec::with_capacity(cap_hint);
        let mut limited = file.take(max_transcode_u64.saturating_add(1));
        if let Err(e) = limited.read_to_end(&mut raw).await {
            return map_local_io_error_response(&e);
        }
        drop(limited);
        if raw.len() > MAX_SUBTITLE_TRANSCODE_BYTES {
            return serve_local_file(local_path, range_str, head_only).await;
        }
        let Ok((payload, is_utf8_text)) =
            tokio::task::spawn_blocking(move || transcode_text_subtitle_utf8(&raw)).await
        else {
            return (
                StatusCode::BAD_GATEWAY,
                Body::from("subtitle transcoding task failed"),
            )
                .into_response();
        };
        let content_type = if is_utf8_text {
            "text/plain; charset=utf-8".to_string()
        } else {
            guess_mime_from_url(local_path)
        };
        let cached = TranscodedSubtitle {
            bytes: payload,
            content_type,
        };
        state.subtitle_cache_pool.lock().await.insert(
            session_id.to_string(),
            cached.clone(),
            state.subtitle_cache_budget(),
        );
        return build_bytes_response(&cached.bytes, &cached.content_type, range_str, head_only);
    }

    if resolved
        .content_length
        .is_some_and(|n| n > max_transcode_i64)
    {
        return handle_remote_passthrough(state, session, range_str, head_only).await;
    }

    let upstream = match send_with_refresh(state, session, reqwest::Method::GET, None).await {
        Ok(r) => r,
        Err(msg) => return (StatusCode::BAD_GATEWAY, Body::from(msg)).into_response(),
    };
    let status =
        StatusCode::from_u16(upstream.status().as_u16()).unwrap_or(StatusCode::BAD_GATEWAY);
    let upstream_headers = upstream.headers().clone();

    if !status.is_success() {
        let mut response = if head_only {
            Response::new(Body::empty())
        } else {
            Response::new(Body::from_stream(upstream.bytes_stream()))
        };
        *response.status_mut() = status;
        copy_forwarded_headers(&upstream_headers, response.headers_mut());
        return response;
    }

    let declared_len = upstream_headers
        .get(reqwest::header::CONTENT_LENGTH)
        .and_then(|v| v.to_str().ok())
        .and_then(|s| s.parse::<usize>().ok());
    if declared_len.is_some_and(|n| n > MAX_SUBTITLE_TRANSCODE_BYTES) {
        if head_only {
            let mut response = Response::new(Body::empty());
            *response.status_mut() = status;
            copy_forwarded_headers(&upstream_headers, response.headers_mut());
            return response;
        }
        if range_str.is_some() {
            return handle_remote_passthrough(state, session, range_str, false).await;
        }
        let mut response = Response::new(Body::from_stream(upstream.bytes_stream()));
        *response.status_mut() = status;
        copy_forwarded_headers(&upstream_headers, response.headers_mut());
        return response;
    }

    let mut raw = Vec::with_capacity(declared_len.unwrap_or(16 * 1024).min(256 * 1024));
    let mut stream = upstream.bytes_stream();
    let mut exceeded = false;
    while let Some(chunk_res) = stream.next().await {
        let chunk = match chunk_res {
            Ok(c) => c,
            Err(e) => {
                return (
                    StatusCode::BAD_GATEWAY,
                    Body::from(format!(
                        "failed reading subtitle upstream: {}",
                        e.without_url()
                    )),
                )
                    .into_response();
            }
        };
        if raw.len().saturating_add(chunk.len()) > MAX_SUBTITLE_TRANSCODE_BYTES {
            raw.extend_from_slice(&chunk);
            exceeded = true;
            break;
        }
        raw.extend_from_slice(&chunk);
    }

    if exceeded {
        if head_only {
            let mut response = Response::new(Body::empty());
            *response.status_mut() = status;
            copy_forwarded_headers(&upstream_headers, response.headers_mut());
            return response;
        }
        if range_str.is_some() {
            return handle_remote_passthrough(state, session, range_str, false).await;
        }
        let prefix = Bytes::from(raw);
        let combined =
            futures_util::stream::once(async move { Ok::<Bytes, reqwest::Error>(prefix) })
                .chain(stream);
        let mut response = Response::new(Body::from_stream(combined));
        *response.status_mut() = status;
        copy_forwarded_headers(&upstream_headers, response.headers_mut());
        return response;
    }

    let Ok((payload, is_utf8_text)) =
        tokio::task::spawn_blocking(move || transcode_text_subtitle_utf8(&raw)).await
    else {
        return (
            StatusCode::BAD_GATEWAY,
            Body::from("subtitle transcoding task failed"),
        )
            .into_response();
    };
    let content_type = if is_utf8_text {
        "text/plain; charset=utf-8".to_string()
    } else {
        upstream_headers
            .get(reqwest::header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .map_or_else(|| "application/octet-stream".to_string(), ToOwned::to_owned)
    };
    let cached = TranscodedSubtitle {
        bytes: payload,
        content_type,
    };
    state.subtitle_cache_pool.lock().await.insert(
        session_id.to_string(),
        cached.clone(),
        state.subtitle_cache_budget(),
    );
    build_bytes_response(&cached.bytes, &cached.content_type, range_str, head_only)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::models::ResolvedStream;
    use crate::proxy::LocalProxyServer;

    #[test]
    fn identifies_text_subtitle_extensions_excluding_binary_graphics() {
        assert!(is_text_subtitle_path("/Movies/1917.ass"));
        assert!(is_text_subtitle_path("/Movies/1917.SRT"));
        assert!(is_text_subtitle_path("/Anime/ep01.ssa"));
        assert!(is_text_subtitle_path("/Web/video.vtt?sign=abc"));
        assert!(is_text_subtitle_path("/Legacy/movie.sub"));
        assert!(!is_text_subtitle_path("/Bluray/movie.sup"));
        assert!(!is_text_subtitle_path("/DVD/movie.idx"));
        assert!(!is_text_subtitle_path("/Movies/1917.mkv"));
    }

    #[test]
    fn transcodes_utf8_bom_utf16_gb18030_big5_shift_jis_and_win1252() {
        let utf8 = "1\n00:00:01,000 --> 00:00:04,000\n你好世界 1917\n";
        let (out, is_text) = transcode_text_subtitle_utf8(utf8.as_bytes());
        assert!(is_text);
        assert_eq!(out.as_ref(), utf8.as_bytes());

        let mut with_bom = vec![0xEF, 0xBB, 0xBF];
        with_bom.extend_from_slice(utf8.as_bytes());
        let (out, is_text) = transcode_text_subtitle_utf8(&with_bom);
        assert!(is_text);
        assert_eq!(out.as_ref(), utf8.as_bytes());

        let mut utf16le = vec![0xFF, 0xFE];
        for unit in utf8.encode_utf16() {
            utf16le.extend_from_slice(&unit.to_le_bytes());
        }
        let (out, is_text) = transcode_text_subtitle_utf8(&utf16le);
        assert!(is_text);
        assert_eq!(std::str::from_utf8(&out).unwrap(), utf8);

        let mut utf16be = vec![0xFE, 0xFF];
        for unit in utf8.encode_utf16() {
            utf16be.extend_from_slice(&unit.to_be_bytes());
        }
        let (out, is_text) = transcode_text_subtitle_utf8(&utf16be);
        assert!(is_text);
        assert_eq!(std::str::from_utf8(&out).unwrap(), utf8);

        let zh_sample =
            "1\r\n00:00:01,000 --> 00:00:04,500\r\n欢迎观看经典战争电影，字幕测试正常显示！\r\n";
        let (gb_bytes, _, unmappable) = encoding_rs::GB18030.encode(zh_sample);
        assert!(!unmappable);
        let (out, is_text) = transcode_text_subtitle_utf8(&gb_bytes);
        assert!(is_text);
        assert_eq!(std::str::from_utf8(&out).unwrap(), zh_sample);

        let tw_sample = "[Events]\r\nDialogue: 0,0:00:01.00,0:00:05.00,Default,,0,0,0,,歡迎來到電影世界，這是繁體中文字幕測試！\r\n";
        let (big5_bytes, _, unmappable) = encoding_rs::BIG5.encode(tw_sample);
        assert!(!unmappable);
        let (out, is_text) = transcode_text_subtitle_utf8(&big5_bytes);
        assert!(is_text);
        assert_eq!(std::str::from_utf8(&out).unwrap(), tw_sample);

        let jp_sample = "[Events]\r\nDialogue: 0,0:00:01.00,0:00:05.00,Default,,0,0,0,,こんにちは世界！これはテスト字幕です。\r\n";
        let (sjis_bytes, _, unmappable) = encoding_rs::SHIFT_JIS.encode(jp_sample);
        assert!(!unmappable);
        let (out, is_text) = transcode_text_subtitle_utf8(&sjis_bytes);
        assert!(is_text);
        assert_eq!(std::str::from_utf8(&out).unwrap(), jp_sample);

        let eu_sample =
            "1\n00:00:01,000 --> 00:00:04,000\n\u{201C}Café résumé naïve — über Español\u{201D}\n";
        let (win_bytes, _, unmappable) = encoding_rs::WINDOWS_1252.encode(eu_sample);
        assert!(!unmappable);
        let (out, is_text) = transcode_text_subtitle_utf8(&win_bytes);
        assert!(is_text);
        assert_eq!(std::str::from_utf8(&out).unwrap(), eu_sample);

        let vobsub_raw = [0x00u8, 0x00, 0x01, 0xBA, 0x44, 0x00, 0x04, 0x00];
        let (out, is_text) = transcode_text_subtitle_utf8(&vobsub_raw);
        assert!(!is_text);
        assert_eq!(out.as_ref(), &vobsub_raw);
    }

    #[tokio::test]
    async fn proxy_transcodes_gbk_subtitle_and_respects_16mib_cap() {
        let rt = tokio::runtime::Handle::current();
        let proxy = LocalProxyServer::start(&rt).await.unwrap();
        let client = reqwest::Client::new();

        let dir = tempfile::tempdir().unwrap();
        let srt_path = dir.path().join("legacy_gbk.srt");
        let zh = "1\n00:00:01,000 --> 00:00:03,000\n老电影经典中文字幕\n";
        let (gb_bytes, _, _) = encoding_rs::GB18030.encode(zh);
        std::fs::write(&srt_path, gb_bytes.as_ref()).unwrap();

        let url = proxy
            .register_subtitle_text_stream(
                ResolvedStream {
                    url: format!("local://{}", srt_path.display()),
                    headers: Vec::new(),
                    content_length: Some(i64::try_from(gb_bytes.len()).unwrap()),
                    accept_ranges: true,
                    expires_at: None,
                },
                None,
                false,
            )
            .await;

        let head = client.head(&url).send().await.unwrap();
        assert_eq!(head.status(), 200);
        assert_eq!(
            head.headers()
                .get("content-type")
                .and_then(|v| v.to_str().ok()),
            Some("text/plain; charset=utf-8")
        );
        assert_eq!(
            head.headers()
                .get("content-length")
                .and_then(|v| v.to_str().ok()),
            Some(zh.len().to_string().as_str())
        );

        let get = client.get(&url).send().await.unwrap();
        assert_eq!(get.status(), 200);
        assert_eq!(get.text().await.unwrap(), zh);

        let big_path = dir.path().join("oversized.sub");
        let big_len = MAX_SUBTITLE_TRANSCODE_BYTES + 4096;
        std::fs::write(&big_path, vec![0xB0u8; big_len]).unwrap();
        let big_url = proxy
            .register_subtitle_text_stream(
                ResolvedStream {
                    url: format!("local://{}", big_path.display()),
                    headers: Vec::new(),
                    content_length: Some(i64::try_from(big_len).unwrap()),
                    accept_ranges: true,
                    expires_at: None,
                },
                None,
                false,
            )
            .await;
        let head_big = client.head(&big_url).send().await.unwrap();
        assert_eq!(head_big.status(), 200);
        assert_eq!(
            head_big
                .headers()
                .get("content-length")
                .and_then(|v| v.to_str().ok()),
            Some(big_len.to_string().as_str())
        );

        let mock_server = wiremock::MockServer::start().await;
        let jp = "[Events]\nDialogue: 0,0:00:01.00,0:00:04.00,Default,,0,0,0,,こんにちは世界！\n";
        let (sjis_bytes, _, _) = encoding_rs::SHIFT_JIS.encode(jp);
        wiremock::Mock::given(wiremock::matchers::method("GET"))
            .and(wiremock::matchers::path("/sub.ass"))
            .respond_with(
                wiremock::ResponseTemplate::new(200)
                    .insert_header("content-type", "application/octet-stream")
                    .set_body_bytes(sjis_bytes.as_ref().to_vec()),
            )
            .mount(&mock_server)
            .await;

        let remote_url = proxy
            .register_subtitle_text_stream(
                ResolvedStream {
                    url: format!("{}/sub.ass", mock_server.uri()),
                    headers: Vec::new(),
                    content_length: Some(i64::try_from(sjis_bytes.len()).unwrap()),
                    accept_ranges: true,
                    expires_at: None,
                },
                None,
                false,
            )
            .await;

        let remote_resp = client.get(&remote_url).send().await.unwrap();
        assert_eq!(remote_resp.status(), 200);
        assert_eq!(
            remote_resp
                .headers()
                .get("content-type")
                .and_then(|v| v.to_str().ok()),
            Some("text/plain; charset=utf-8")
        );
        assert_eq!(remote_resp.text().await.unwrap(), jp);

        let ranged = client
            .get(&remote_url)
            .header("range", "bytes=0-7")
            .send()
            .await
            .unwrap();
        assert_eq!(ranged.status(), 206);
        assert_eq!(ranged.text().await.unwrap(), "[Events]");
    }
}
