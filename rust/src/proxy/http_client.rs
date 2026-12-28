//! Proxy HTTP client construction, redirect SSRF guard, cross-origin credential
//! stripping, and `Content-Range` response validation.

use std::net::IpAddr;
use std::time::Duration;

use crate::error::{CoreError, CoreResult};
use crate::models::ResolvedStream;

/// Builds a no-redirect HTTP client configured for range-accurate media proxying.
pub(crate) fn build_proxy_client(allow_insecure_tls: bool) -> CoreResult<reqwest::Client> {
    reqwest::Client::builder()
        .redirect(reqwest::redirect::Policy::none())
        // Disable automatic `Accept-Encoding: gzip` so upstream servers preserve exact
        // byte `Content-Length` and Range offsets for compressible files (.srt/.txt/.pdf/.epub).
        .no_gzip()
        .connect_timeout(Duration::from_secs(15))
        .read_timeout(Duration::from_secs(20))
        .danger_accept_invalid_certs(allow_insecure_tls)
        .user_agent(concat!("Orbis-Proxy/", env!("CARGO_PKG_VERSION")))
        .build()
        .map_err(|e| {
            CoreError::Network(format!(
                "failed to build proxy HTTP client: {}",
                e.without_url()
            ))
        })
}

pub(crate) fn is_sensitive_auth_header(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    matches!(
        lower.as_str(),
        "authorization" | "proxy-authorization" | "cookie"
    )
}

pub(crate) fn is_forbidden_upstream_header(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    matches!(
        lower.as_str(),
        "host"
            | "range"
            | "transfer-encoding"
            | "content-length"
            | "connection"
            | "keep-alive"
            | "te"
            | "upgrade"
    )
}

pub(crate) fn is_loopback_host(host: &str) -> bool {
    let trimmed = host.trim().trim_start_matches('[').trim_end_matches(']');
    if trimmed.eq_ignore_ascii_case("localhost")
        || trimmed.to_ascii_lowercase().ends_with(".localhost")
    {
        return true;
    }
    match trimmed.parse::<IpAddr>() {
        Ok(IpAddr::V4(v4)) => v4.is_loopback(),
        Ok(IpAddr::V6(v6)) => {
            v6.is_loopback() || v6.to_ipv4_mapped().is_some_and(|v4| v4.is_loopback())
        }
        Err(_) => false,
    }
}

pub(crate) fn is_link_local_or_metadata_host(host: &str) -> bool {
    let trimmed = host.trim().trim_start_matches('[').trim_end_matches(']');
    if trimmed.eq_ignore_ascii_case("metadata.google.internal")
        || trimmed.eq_ignore_ascii_case("metadata")
    {
        return true;
    }
    match trimmed.parse::<IpAddr>() {
        Ok(IpAddr::V4(v4)) => v4.is_link_local() || v4.is_unspecified(),
        Ok(IpAddr::V6(v6)) => {
            let is_ll = (v6.segments()[0] & 0xffc0) == 0xfe80;
            is_ll
                || v6.is_unspecified()
                || v6
                    .to_ipv4_mapped()
                    .is_some_and(|v4| v4.is_link_local() || v4.is_unspecified())
        }
        Err(_) => false,
    }
}

/// Validates a redirect hop target against scheme smuggling and SSRF pivots into
/// loopback or cloud metadata endpoints.
pub(crate) fn validate_redirect_target(
    initial_url: &url::Url,
    next_url: &url::Url,
) -> CoreResult<()> {
    if !matches!(next_url.scheme(), "http" | "https") {
        return Err(CoreError::PermissionDenied(format!(
            "redirect target uses disallowed scheme '{}'",
            next_url.scheme()
        )));
    }
    let Some(next_host) = next_url.host_str() else {
        return Err(CoreError::PermissionDenied(
            "redirect target is missing a host".to_string(),
        ));
    };
    if is_link_local_or_metadata_host(next_host) {
        return Err(CoreError::PermissionDenied(
            "redirect to link-local or metadata host is blocked".to_string(),
        ));
    }
    let initial_is_loopback = initial_url.host_str().is_some_and(is_loopback_host);
    if is_loopback_host(next_host) && !initial_is_loopback {
        return Err(CoreError::PermissionDenied(
            "cross-host redirect to loopback address is blocked".to_string(),
        ));
    }
    Ok(())
}

/// Validates that an HTTP 206 `Content-Range` header starts at `expected_start`.
pub(crate) fn validate_content_range_start(
    headers: &reqwest::header::HeaderMap,
    expected_start: u64,
) -> Result<(), String> {
    let Some(raw) = headers
        .get(reqwest::header::CONTENT_RANGE)
        .and_then(|v| v.to_str().ok())
    else {
        return if expected_start == 0 {
            Ok(())
        } else {
            Err("upstream 206 response missing Content-Range header".to_string())
        };
    };
    let parsed_start = raw
        .trim()
        .strip_prefix("bytes ")
        .and_then(|rest| rest.split_once('-'))
        .and_then(|(start_str, _)| start_str.trim().parse::<u64>().ok());
    if parsed_start != Some(expected_start) {
        return Err(format!(
            "upstream 206 Content-Range start mismatch (expected {expected_start}, got '{raw}')"
        ));
    }
    Ok(())
}

/// Sends an upstream request while manually following `301`/`302`/`303`/`307`/`308`
/// redirects with SSRF validation and cross-origin credential stripping.
///
/// Security & compatibility rules:
/// * Dangerous upstream headers (`Host`, `Range`, `Transfer-Encoding`, `Content-Length`)
///   are filtered out before sending.
/// * Same-origin hops preserve all allowed headers (including WebDAV Basic Auth).
/// * Cross-origin hops strip `Authorization`, `Proxy-Authorization`, and `Cookie`
///   while preserving anti-hotlink headers (`User-Agent`, `Referer`, custom tokens).
/// * Redirect targets must use `http`/`https` and cannot pivot from a non-loopback
///   origin to loopback or to any link-local/metadata IP.
pub(crate) async fn send_preserving_headers(
    client: &reqwest::Client,
    method: reqwest::Method,
    resolved: &ResolvedStream,
    range_header: Option<&str>,
    max_redirects: usize,
) -> CoreResult<reqwest::Response> {
    let initial_url = url::Url::parse(&resolved.url)
        .map_err(|_| CoreError::InvalidArgument("invalid upstream stream URL".to_string()))?;
    if !matches!(initial_url.scheme(), "http" | "https") {
        return Err(CoreError::InvalidArgument(format!(
            "unsupported upstream URL scheme '{}'",
            initial_url.scheme()
        )));
    }
    let initial_origin = initial_url.origin();
    let mut current_url = initial_url.clone();

    for hop in 0..=max_redirects {
        let same_origin = hop == 0 || current_url.origin() == initial_origin;

        let mut req = client.request(method.clone(), current_url.as_str());
        for h in &resolved.headers {
            if is_forbidden_upstream_header(&h.name) {
                continue;
            }
            if !same_origin && is_sensitive_auth_header(&h.name) {
                continue;
            }
            req = req.header(h.name.as_str(), h.value.as_str());
        }
        if let Some(range) = range_header {
            req = req.header(reqwest::header::RANGE, range);
        }
        let resp = req
            .send()
            .await
            .map_err(|e| CoreError::from(e.without_url()))?;
        if hop < max_redirects && matches!(resp.status().as_u16(), 301 | 302 | 303 | 307 | 308) {
            if let Some(loc) = resp
                .headers()
                .get(reqwest::header::LOCATION)
                .and_then(|v| v.to_str().ok())
            {
                let next = current_url.join(loc).map_err(|_| {
                    CoreError::Network("upstream redirect Location header is invalid".to_string())
                })?;
                validate_redirect_target(&initial_url, &next)?;
                current_url = next;
                continue;
            }
        }
        return Ok(resp);
    }

    client
        .request(method, current_url.as_str())
        .send()
        .await
        .map_err(|e| CoreError::from(e.without_url()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sensitive_auth_headers_identified_case_insensitively() {
        assert!(is_sensitive_auth_header("Authorization"));
        assert!(is_sensitive_auth_header("authorization"));
        assert!(is_sensitive_auth_header("Cookie"));
        assert!(is_sensitive_auth_header("Proxy-Authorization"));
        assert!(!is_sensitive_auth_header("Referer"));
        assert!(!is_sensitive_auth_header("User-Agent"));
        assert!(!is_sensitive_auth_header("X-Referer-Guard"));
    }

    #[test]
    fn redirect_guard_blocks_ssrf_pivots_and_non_http_schemes() {
        let remote = url::Url::parse("https://nas.example.com/video.mkv").unwrap();
        let loopback = url::Url::parse("http://127.0.0.1:8080/secret").unwrap();
        let ipv6_loopback = url::Url::parse("http://[::1]:8080/secret").unwrap();
        let metadata = url::Url::parse("http://169.254.169.254/latest/meta-data/").unwrap();
        let file_uri = url::Url::parse("file:///etc/passwd").unwrap();
        let cdn = url::Url::parse("https://cdn.example.net/video.mkv").unwrap();

        assert!(validate_redirect_target(&remote, &loopback).is_err());
        assert!(validate_redirect_target(&remote, &ipv6_loopback).is_err());
        assert!(validate_redirect_target(&remote, &metadata).is_err());
        assert!(validate_redirect_target(&remote, &file_uri).is_err());
        assert!(validate_redirect_target(&remote, &cdn).is_ok());

        // Loopback initial URL (e.g. local OpenList sidecar) may redirect to loopback,
        // but still cannot redirect to cloud metadata.
        let local_origin = url::Url::parse("http://127.0.0.1:5244/d/video.mkv").unwrap();
        assert!(validate_redirect_target(&local_origin, &loopback).is_ok());
        assert!(validate_redirect_target(&local_origin, &metadata).is_err());
    }
}
