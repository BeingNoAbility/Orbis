//! WebDAV URL encoding, href decoding, origin/path splitting, and date helpers.

use percent_encoding::{percent_decode_str, utf8_percent_encode, NON_ALPHANUMERIC};

use super::WebDavProvider;
use crate::error::{CoreError, CoreResult};
use crate::models::normalize_virtual_path;

/// RFC 3986 unreserved characters that stay literal when percent-encoding a segment.
const SEGMENT_SAFE: &percent_encoding::AsciiSet = &NON_ALPHANUMERIC
    .remove(b'-')
    .remove(b'_')
    .remove(b'.')
    .remove(b'~');

impl WebDavProvider {
    /// Builds the absolute URL of a virtual path, encoding every segment
    /// (including segments inside `base_path` / `root_path`).
    pub fn url_for(&self, path: &str) -> String {
        let mut url = String::new();
        url.push_str(&self.base_url);
        for segment in self.base_path.split('/').filter(|s| !s.is_empty()) {
            url.push('/');
            url.push_str(&utf8_percent_encode(segment, SEGMENT_SAFE).to_string());
        }
        let normalized = normalize_virtual_path(path);
        for segment in normalized.split('/').filter(|s| !s.is_empty()) {
            url.push('/');
            url.push_str(&utf8_percent_encode(segment, SEGMENT_SAFE).to_string());
        }
        if url.is_empty() {
            url.push('/');
        }
        url
    }

    /// Builds the absolute URL of a collection, always ending with `/`.
    pub fn url_for_dir(&self, path: &str) -> String {
        let url = self.url_for(path);
        if url.ends_with('/') {
            url
        } else {
            format!("{url}/")
        }
    }
}

/// Converts a raw `href` into a normalized virtual path, stripping an already-decoded `base_path`.
pub(super) fn href_to_virtual_path(href: &str, base_path: &str) -> String {
    let without_scheme = match href.split_once("://") {
        Some((_, after_scheme)) => match after_scheme.find('/') {
            Some(slash) => after_scheme.get(slash..).unwrap_or("/"),
            None => "/",
        },
        None => href,
    };
    let raw_path = without_scheme
        .split(['?', '#'])
        .next()
        .unwrap_or(without_scheme);
    let decoded = percent_decode_str(raw_path).decode_utf8_lossy().to_string();
    let norm_decoded = normalize_virtual_path(&decoded);
    let norm_base = if base_path.is_empty() || base_path == "/" {
        String::new()
    } else {
        normalize_virtual_path(base_path)
    };
    let stripped = if norm_base.is_empty() {
        norm_decoded
    } else if let Some(rest) = norm_decoded.strip_prefix(&norm_base) {
        if rest.is_empty() || rest.starts_with('/') {
            rest.to_string()
        } else {
            norm_decoded
        }
    } else {
        norm_decoded
    };
    normalize_virtual_path(&stripped)
}

/// Compares two virtual paths ignoring trailing slashes.
pub(super) fn same_path(a: &str, b: &str) -> bool {
    normalize_virtual_path(a) == normalize_virtual_path(b)
}

/// Parses an RFC 2822/HTTP date, degrading to `0` on failure.
pub(super) fn parse_http_date(raw: &str) -> i64 {
    let raw = raw.trim();
    if raw.is_empty() {
        return 0;
    }
    if let Ok(ts) = jiff::fmt::rfc2822::DateTimeParser::new().parse_timestamp(raw) {
        return ts.as_second();
    }
    if let Ok(ts) = raw.parse::<jiff::Timestamp>() {
        return ts.as_second();
    }
    0
}

/// Splits `http://host:port/base/path` into the origin and the base path.
pub(super) fn split_origin_and_path(url: &str) -> (String, String) {
    let Some((scheme, after_scheme)) = url.split_once("://") else {
        return (url.trim_end_matches('/').to_string(), String::new());
    };
    match after_scheme.find('/') {
        Some(offset) => {
            let authority = after_scheme.get(..offset).unwrap_or(after_scheme);
            let path = after_scheme.get(offset..).unwrap_or("");
            let origin = format!("{scheme}://{}", authority.trim_end_matches('/'));
            (origin, path.trim_end_matches('/').to_string())
        }
        None => (url.trim_end_matches('/').to_string(), String::new()),
    }
}

/// Builds a WebDAV verb such as `PROPFIND`, `MKCOL` or `MOVE`.
pub(super) fn custom_method(verb: &str) -> CoreResult<reqwest::Method> {
    reqwest::Method::from_bytes(verb.as_bytes())
        .map_err(|e| CoreError::InvalidArgument(format!("invalid WebDAV method {verb}: {e}")))
}
