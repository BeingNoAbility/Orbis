//! Local file streaming (`local://`), bounded text preview decoding, byte-range
//! parsing, and response header allowlist forwarding.

use std::fs::Metadata;
use std::sync::Arc;

use axum::body::Body;
use axum::http::{HeaderMap, HeaderName, HeaderValue, StatusCode};
use axum::response::{IntoResponse, Response};
use bytes::{Bytes, BytesMut};
use futures_util::StreamExt;
use tokio::io::{AsyncReadExt, AsyncSeekExt};

use super::subtitle::transcode_text_subtitle_utf8;
use super::{send_with_refresh, ProxySession, ProxyState};
use crate::storage::local::{classify_local_io_error, LocalIoErrorKind};

/// Response header carrying a stable machine-readable Orbis proxy error code.
pub(crate) const ORBIS_ERROR_CODE_HEADER: &str = "x-orbis-error-code";

/// Builds a token-free, host-path-free HTTP error response with `X-Orbis-Error-Code`.
pub(crate) fn proxy_error_response(status: StatusCode, error_code: &'static str) -> Response {
    let mut response = Response::new(Body::empty());
    *response.status_mut() = status;
    if let (Ok(name), Ok(value)) = (
        HeaderName::from_bytes(ORBIS_ERROR_CODE_HEADER.as_bytes()),
        HeaderValue::from_str(error_code),
    ) {
        response.headers_mut().insert(name, value);
    }
    response
}

/// Maps a classified [`LocalIoErrorKind`] into a semantic HTTP response
/// (`404`/`403`/`423`/`400`/`500`) carrying `X-Orbis-Error-Code` and an empty body.
pub(crate) fn local_io_kind_error_response(kind: LocalIoErrorKind) -> Response {
    let status =
        StatusCode::from_u16(kind.http_status()).unwrap_or(StatusCode::INTERNAL_SERVER_ERROR);
    proxy_error_response(status, kind.error_code())
}

/// Maps a local `std::io::Error` into a semantic HTTP response carrying `X-Orbis-Error-Code`.
pub(crate) fn map_local_io_error_response(err: &std::io::Error) -> Response {
    local_io_kind_error_response(classify_local_io_error(err))
}

/// Opens a local regular file and returns `(file, metadata)`, translating OS open/stat
/// failures and directory targets into semantic HTTP error responses.
pub(crate) async fn open_local_file_checked(
    fs_path: &str,
) -> Result<(tokio::fs::File, Metadata), Response> {
    let file = match tokio::fs::File::open(fs_path).await {
        Ok(f) => f,
        Err(e) => {
            let kind = classify_local_io_error(&e);
            if kind == LocalIoErrorKind::PermissionDenied
                && tokio::fs::metadata(fs_path).await.is_ok_and(|m| m.is_dir())
            {
                return Err(local_io_kind_error_response(LocalIoErrorKind::IsDirectory));
            }
            return Err(local_io_kind_error_response(kind));
        }
    };
    let meta = match file.metadata().await {
        Ok(m) => m,
        Err(e) => return Err(map_local_io_error_response(&e)),
    };
    if meta.is_dir() {
        return Err(local_io_kind_error_response(LocalIoErrorKind::IsDirectory));
    }
    Ok((file, meta))
}

/// Response headers that are safe to forward to the player.
const FORWARDED_HEADERS: [&str; 5] = [
    "content-type",
    "content-length",
    "content-range",
    "accept-ranges",
    "etag",
];

/// Parses an HTTP `Range: bytes=start-[end]` header into inclusive `(start, end)`.
pub(crate) fn parse_byte_range(raw: &str, total_len: u64) -> Option<(u64, u64)> {
    if total_len == 0 {
        return None;
    }
    let spec = raw.trim().strip_prefix("bytes=")?;
    let first = spec.split(',').next()?.trim();
    let (s, e) = first.split_once('-')?;
    if s.is_empty() {
        let suffix: u64 = e.trim().parse().ok()?;
        if suffix == 0 {
            return None;
        }
        let start = total_len.saturating_sub(suffix);
        return Some((start, total_len - 1));
    }
    let start: u64 = s.trim().parse().ok()?;
    if start >= total_len {
        return None;
    }
    let end = if e.trim().is_empty() {
        total_len - 1
    } else {
        e.trim().parse::<u64>().ok()?.min(total_len - 1)
    };
    if end < start {
        return None;
    }
    Some((start, end))
}

pub(crate) fn guess_mime_from_url(url: &str) -> String {
    let without_query = url.split(['?', '#']).next().unwrap_or(url);
    crate::models::infer_mime_type(without_query)
}

pub(crate) fn range_not_satisfiable_response(total_len: u64) -> Response {
    let mut response = Response::new(Body::empty());
    *response.status_mut() = StatusCode::RANGE_NOT_SATISFIABLE;
    if let Ok(v) = HeaderValue::from_str(&format!("bytes */{total_len}")) {
        response
            .headers_mut()
            .insert(axum::http::header::CONTENT_RANGE, v);
    }
    response
}

pub(crate) fn build_bytes_response(
    data: &Bytes,
    content_type: &str,
    range_str: Option<&str>,
    head_only: bool,
) -> Response {
    let total_len = u64::try_from(data.len()).unwrap_or(u64::MAX);
    let (status, slice, content_range) = match range_str {
        Some(raw) if total_len > 0 => match parse_byte_range(raw, total_len) {
            Some((s, e)) => {
                let (Ok(start_idx), Ok(end_idx)) = (usize::try_from(s), usize::try_from(e)) else {
                    return range_not_satisfiable_response(total_len);
                };
                if end_idx >= data.len() {
                    return range_not_satisfiable_response(total_len);
                }
                (
                    StatusCode::PARTIAL_CONTENT,
                    data.slice(start_idx..=end_idx),
                    Some(format!("bytes {s}-{e}/{total_len}")),
                )
            }
            None => return range_not_satisfiable_response(total_len),
        },
        _ => (StatusCode::OK, data.clone(), None),
    };
    let len = slice.len();
    let mut response = if head_only {
        Response::new(Body::empty())
    } else {
        Response::new(Body::from(slice))
    };
    *response.status_mut() = status;
    let headers = response.headers_mut();
    if let Ok(v) = HeaderValue::from_str(content_type) {
        headers.insert(axum::http::header::CONTENT_TYPE, v);
    }
    if let Ok(v) = HeaderValue::from_str(&len.to_string()) {
        headers.insert(axum::http::header::CONTENT_LENGTH, v);
    }
    headers.insert(
        axum::http::header::ACCEPT_RANGES,
        HeaderValue::from_static("bytes"),
    );
    if let Some(cr) = content_range {
        if let Ok(v) = HeaderValue::from_str(&cr) {
            headers.insert(axum::http::header::CONTENT_RANGE, v);
        }
    }
    response
}

pub(crate) fn copy_forwarded_headers(src: &HeaderMap, dst: &mut HeaderMap) {
    for name in FORWARDED_HEADERS {
        if let Some(value) = src.get(name) {
            if let (Ok(header_name), Ok(header_value)) = (
                HeaderName::from_bytes(name.as_bytes()),
                HeaderValue::from_bytes(value.as_bytes()),
            ) {
                dst.insert(header_name, header_value);
            }
        }
    }
}

/// Serves a bounded text preview slice (`<= 256 KiB + 16`), automatically
/// decoding UTF-16LE/BE, GB18030/GBK, Big5, Shift-JIS, and Windows-1252 to
/// UTF-8 while preserving binary files verbatim so the UI can detect them.
pub(crate) async fn serve_decoded_text_preview(
    state: &ProxyState,
    session: &Arc<ProxySession>,
    _range_str: Option<&str>,
) -> Response {
    const MAX_PREVIEW_READ: usize = 256 * 1024 + 16;
    const MAX_PREVIEW_READ_U64: u64 = 256 * 1024 + 16;
    const PREVIEW_RANGE_HDR: &str = "bytes=0-262159";

    let (resolved, _) = session.current_stream().await;
    let mut raw = if let Some(local_path) = resolved.url.strip_prefix("local://") {
        let (file, _meta) = match open_local_file_checked(local_path).await {
            Ok(pair) => pair,
            Err(resp) => return resp,
        };
        let mut buf = Vec::with_capacity(16 * 1024);
        let mut limited = file.take(MAX_PREVIEW_READ_U64);
        if let Err(e) = limited.read_to_end(&mut buf).await {
            return map_local_io_error_response(&e);
        }
        buf
    } else {
        let upstream = match send_with_refresh(
            state,
            session,
            reqwest::Method::GET,
            Some(PREVIEW_RANGE_HDR),
        )
        .await
        {
            Ok(r) => r,
            Err(msg) => return (StatusCode::BAD_GATEWAY, Body::from(msg)).into_response(),
        };
        let status =
            StatusCode::from_u16(upstream.status().as_u16()).unwrap_or(StatusCode::BAD_GATEWAY);
        if !status.is_success() {
            return (status, Body::empty()).into_response();
        }
        let mut buf = Vec::with_capacity(16 * 1024);
        let mut stream = upstream.bytes_stream();
        while let Some(chunk_res) = stream.next().await {
            match chunk_res {
                Ok(chunk) => {
                    let remain = MAX_PREVIEW_READ.saturating_sub(buf.len());
                    if remain == 0 {
                        break;
                    }
                    let take = chunk.len().min(remain);
                    if let Some(slice) = chunk.get(..take) {
                        buf.extend_from_slice(slice);
                    }
                    if buf.len() >= MAX_PREVIEW_READ {
                        break;
                    }
                }
                Err(e) => {
                    return (
                        StatusCode::BAD_GATEWAY,
                        Body::from(format!("failed reading text preview: {}", e.without_url())),
                    )
                        .into_response();
                }
            }
        }
        buf
    };

    let has_utf16_le_bom = raw.starts_with(&[0xFF, 0xFE]);
    let has_utf16_be_bom = raw.starts_with(&[0xFE, 0xFF]);
    let has_utf16_bom = has_utf16_le_bom || has_utf16_be_bom;
    let sample_len = raw.len().min(4096);
    let nul_count = raw
        .get(..sample_len)
        .map_or(0, |s| s.iter().filter(|&&b| b == 0).count());
    let looks_binary = !has_utf16_bom && nul_count >= 2;

    if looks_binary {
        return build_bytes_response(&Bytes::from(raw), "application/octet-stream", None, false);
    }

    if has_utf16_bom {
        if raw.len() % 2 == 1 {
            raw.pop();
        }
        if raw.len() >= MAX_PREVIEW_READ - 1 && raw.len() >= 4 {
            if let Some(tail) = raw.get(raw.len() - 2..raw.len()) {
                if let Ok(pair) = <[u8; 2]>::try_from(tail) {
                    let last_u16 = if has_utf16_le_bom {
                        u16::from_le_bytes(pair)
                    } else {
                        u16::from_be_bytes(pair)
                    };
                    if (0xD800..=0xDBFF).contains(&last_u16) {
                        raw.truncate(raw.len() - 2);
                    }
                }
            }
        }
    } else if raw.len() >= MAX_PREVIEW_READ {
        if let Err(err) = std::str::from_utf8(&raw) {
            if err.error_len().is_none() && err.valid_up_to() > 0 {
                raw.truncate(err.valid_up_to());
            }
        }
    }

    let Ok((decoded, _)) =
        tokio::task::spawn_blocking(move || transcode_text_subtitle_utf8(&raw)).await
    else {
        return (
            StatusCode::BAD_GATEWAY,
            Body::from("text preview decoding task failed"),
        )
            .into_response();
    };
    build_bytes_response(&decoded, "text/plain; charset=utf-8", None, false)
}

/// Streams a local OS file with full HTTP 206 byte-range support.
pub(crate) async fn serve_local_file(
    fs_path: &str,
    range_str: Option<&str>,
    head_only: bool,
) -> Response {
    let (mut file, meta) = match open_local_file_checked(fs_path).await {
        Ok(pair) => pair,
        Err(resp) => return resp,
    };
    let total_len = meta.len();
    let mime = guess_mime_from_url(fs_path);

    let (status, start, length, content_range) = match range_str {
        Some(raw) if total_len > 0 => match parse_byte_range(raw, total_len) {
            Some((s, e)) => (
                StatusCode::PARTIAL_CONTENT,
                s,
                e.saturating_sub(s).saturating_add(1),
                Some(format!("bytes {s}-{e}/{total_len}")),
            ),
            None => return range_not_satisfiable_response(total_len),
        },
        _ => (StatusCode::OK, 0, total_len, None),
    };

    let mut response = if head_only {
        Response::new(Body::empty())
    } else {
        if start > 0 {
            if let Err(e) = file.seek(std::io::SeekFrom::Start(start)).await {
                return map_local_io_error_response(&e);
            }
        }
        let stream = futures_util::stream::try_unfold(
            (file, BytesMut::with_capacity(128 * 1024), length),
            |(mut f, mut buf, remaining)| async move {
                if remaining == 0 {
                    return Ok::<_, std::io::Error>(None);
                }
                let to_read_u64 = remaining.min(64 * 1024);
                let to_read = usize::try_from(to_read_u64).unwrap_or(64 * 1024);
                if buf.capacity() < to_read {
                    buf.reserve(to_read);
                }
                let mut limited = (&mut f).take(to_read_u64);
                let n = limited.read_buf(&mut buf).await?;
                if n == 0 {
                    return Ok(None);
                }
                let chunk = buf.split().freeze();
                let n_u64 = u64::try_from(n).unwrap_or(u64::MAX);
                Ok(Some((chunk, (f, buf, remaining.saturating_sub(n_u64)))))
            },
        );
        Response::new(Body::from_stream(stream))
    };

    *response.status_mut() = status;
    let resp_headers = response.headers_mut();
    if let Ok(v) = HeaderValue::from_str(&mime) {
        resp_headers.insert(axum::http::header::CONTENT_TYPE, v);
    }
    if let Ok(v) = HeaderValue::from_str(&length.to_string()) {
        resp_headers.insert(axum::http::header::CONTENT_LENGTH, v);
    }
    resp_headers.insert(
        axum::http::header::ACCEPT_RANGES,
        HeaderValue::from_static("bytes"),
    );
    if let Some(cr) = content_range {
        if let Ok(v) = HeaderValue::from_str(&cr) {
            resp_headers.insert(axum::http::header::CONTENT_RANGE, v);
        }
    }
    response
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::models::ResolvedStream;
    use crate::proxy::LocalProxyServer;

    #[test]
    fn forwarded_header_allowlist_is_exact() {
        assert_eq!(
            FORWARDED_HEADERS,
            [
                "content-type",
                "content-length",
                "content-range",
                "accept-ranges",
                "etag"
            ]
        );
    }

    #[test]
    fn parses_standard_and_suffix_byte_ranges() {
        assert_eq!(parse_byte_range("bytes=0-9", 100), Some((0, 9)));
        assert_eq!(parse_byte_range("bytes=50-", 100), Some((50, 99)));
        assert_eq!(parse_byte_range("bytes=50-500", 100), Some((50, 99)));
        assert_eq!(parse_byte_range("bytes=-10", 100), Some((90, 99)));
        assert_eq!(parse_byte_range("bytes=100-110", 100), None);
    }

    #[tokio::test]
    async fn local_io_kind_error_response_emits_exact_status_header_and_empty_body() {
        let cases = [
            (LocalIoErrorKind::NotFound, 404u16, "not_found"),
            (
                LocalIoErrorKind::PermissionDenied,
                403u16,
                "permission_denied",
            ),
            (LocalIoErrorKind::FileLocked, 423u16, "file_locked"),
            (LocalIoErrorKind::IsDirectory, 400u16, "is_directory"),
            (LocalIoErrorKind::Io, 500u16, "io_error"),
        ];
        for (kind, expected_status, expected_code) in cases {
            let resp = local_io_kind_error_response(kind);
            assert_eq!(resp.status().as_u16(), expected_status);
            assert_eq!(
                resp.headers()
                    .get(ORBIS_ERROR_CODE_HEADER)
                    .and_then(|v| v.to_str().ok()),
                Some(expected_code)
            );
            let body = axum::body::to_bytes(resp.into_body(), 1024).await.unwrap();
            assert!(body.is_empty(), "error body must stay empty for {kind:?}");
        }
    }

    #[tokio::test]
    async fn proxy_local_and_auth_errors_emit_semantic_status_and_orbis_error_code() {
        let rt = tokio::runtime::Handle::current();
        let proxy = LocalProxyServer::start(&rt).await.unwrap();
        let client = reqwest::Client::new();
        let dir = tempfile::tempdir().unwrap();

        // 1. Auth & expired-session rejection on both GET and HEAD.
        let bad_token_url = format!(
            "http://127.0.0.1:{}/stream/wrongtoken/00000000000000000000000000000000",
            proxy.port()
        );
        for resp in [
            client.get(&bad_token_url).send().await.unwrap(),
            client.head(&bad_token_url).send().await.unwrap(),
        ] {
            assert_eq!(resp.status().as_u16(), 403);
            assert_eq!(
                resp.headers()
                    .get(ORBIS_ERROR_CODE_HEADER)
                    .and_then(|v| v.to_str().ok()),
                Some("forbidden")
            );
            assert!(resp.bytes().await.unwrap().is_empty());
        }

        let missing_session_url = format!(
            "http://127.0.0.1:{}/stream/{}/00000000000000000000000000000000",
            proxy.port(),
            proxy.access_token()
        );
        for resp in [
            client.get(&missing_session_url).send().await.unwrap(),
            client.head(&missing_session_url).send().await.unwrap(),
        ] {
            assert_eq!(resp.status().as_u16(), 404);
            assert_eq!(
                resp.headers()
                    .get(ORBIS_ERROR_CODE_HEADER)
                    .and_then(|v| v.to_str().ok()),
                Some("session_expired")
            );
            assert!(resp.bytes().await.unwrap().is_empty());
        }

        // 2. Missing local file across raw stream, HEAD, decode_text=1, and subtitle endpoint.
        let missing_path = dir.path().join("does_not_exist.srt");
        let missing_stream = ResolvedStream {
            url: format!("local://{}", missing_path.display()),
            headers: Vec::new(),
            content_length: Some(12),
            accept_ranges: true,
            expires_at: None,
        };
        let missing_url = proxy
            .register_passthrough_stream(missing_stream.clone(), None, false)
            .await;
        let missing_sub_url = proxy
            .register_subtitle_text_stream(missing_stream, None, false)
            .await;

        for resp in [
            client.get(&missing_url).send().await.unwrap(),
            client.head(&missing_url).send().await.unwrap(),
            client
                .get(format!("{missing_url}?decode_text=1"))
                .send()
                .await
                .unwrap(),
            client.get(&missing_sub_url).send().await.unwrap(),
        ] {
            assert_eq!(resp.status().as_u16(), 404);
            assert_eq!(
                resp.headers()
                    .get(ORBIS_ERROR_CODE_HEADER)
                    .and_then(|v| v.to_str().ok()),
                Some("not_found")
            );
            let body = resp.text().await.unwrap();
            assert!(body.is_empty());
        }

        // 3. Local directory rejected with 400 + is_directory across all local proxy endpoints.
        let sub_dir = dir.path().join("folder_entry");
        std::fs::create_dir(&sub_dir).unwrap();
        let dir_stream = ResolvedStream {
            url: format!("local://{}", sub_dir.display()),
            headers: Vec::new(),
            content_length: Some(0),
            accept_ranges: true,
            expires_at: None,
        };
        let dir_url = proxy
            .register_passthrough_stream(dir_stream.clone(), None, false)
            .await;
        let dir_sub_url = proxy
            .register_subtitle_text_stream(dir_stream, None, false)
            .await;
        for resp in [
            client.get(&dir_url).send().await.unwrap(),
            client.head(&dir_url).send().await.unwrap(),
            client
                .get(format!("{dir_url}?decode_text=1"))
                .send()
                .await
                .unwrap(),
            client.get(&dir_sub_url).send().await.unwrap(),
        ] {
            assert_eq!(resp.status().as_u16(), 400);
            assert_eq!(
                resp.headers()
                    .get(ORBIS_ERROR_CODE_HEADER)
                    .and_then(|v| v.to_str().ok()),
                Some("is_directory")
            );
            assert!(resp.bytes().await.unwrap().is_empty());
        }

        // 4. Unreadable local file (chmod 000 on Unix) returns 403 + permission_denied with no path leak.
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let secret_file = dir.path().join("secret_locked_000.srt");
            std::fs::write(&secret_file, b"classified").unwrap();
            std::fs::set_permissions(&secret_file, std::fs::Permissions::from_mode(0o000)).unwrap();

            let denied_stream = ResolvedStream {
                url: format!("local://{}", secret_file.display()),
                headers: Vec::new(),
                content_length: Some(10),
                accept_ranges: true,
                expires_at: None,
            };
            let denied_url = proxy
                .register_passthrough_stream(denied_stream.clone(), None, false)
                .await;
            let denied_sub_url = proxy
                .register_subtitle_text_stream(denied_stream, None, false)
                .await;

            let results = [
                client.get(&denied_url).send().await.unwrap(),
                client.head(&denied_url).send().await.unwrap(),
                client
                    .get(format!("{denied_url}?decode_text=1"))
                    .send()
                    .await
                    .unwrap(),
                client.get(&denied_sub_url).send().await.unwrap(),
            ];

            // Always restore permissions before asserting so TempDir cleanup never fails.
            let _ = std::fs::set_permissions(&secret_file, std::fs::Permissions::from_mode(0o644));

            for resp in results {
                assert_eq!(resp.status().as_u16(), 403);
                assert_eq!(
                    resp.headers()
                        .get(ORBIS_ERROR_CODE_HEADER)
                        .and_then(|v| v.to_str().ok()),
                    Some("permission_denied")
                );
                let body = resp.text().await.unwrap();
                assert!(body.is_empty());
                assert!(!body.contains("secret_locked_000.srt"));
            }
        }

        // 5. Upstream network error with presigned `?sign=` URL never leaks query token in 502 body.
        let closed_port = {
            let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
            listener.local_addr().unwrap().port()
        };
        let presigned_url =
            format!("http://127.0.0.1:{closed_port}/private/movie.mkv?sign=PRESIGNED_SECRET_98765");
        let remote_url = proxy
            .register_passthrough_stream(
                ResolvedStream {
                    url: presigned_url,
                    headers: Vec::new(),
                    content_length: Some(1024),
                    accept_ranges: true,
                    expires_at: None,
                },
                None,
                false,
            )
            .await;
        let failed = client.get(&remote_url).send().await.unwrap();
        assert_eq!(failed.status().as_u16(), 502);
        let err_body = failed.text().await.unwrap();
        assert!(
            !err_body.contains("PRESIGNED_SECRET_98765") && !err_body.contains("sign="),
            "presigned query secret leaked in proxy error body: {err_body}"
        );
    }
}
