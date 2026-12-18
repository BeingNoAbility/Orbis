//! WebDAV streaming driver.
//!
//! `PROPFIND` responses are parsed with `quick_xml`'s pull reader: no DOM tree,
//! no regex, constant memory regardless of directory size. Namespace prefixes
//! (`D:`, `d:`, `lp1:`, …) are normalized away by [`local_name`].

use async_trait::async_trait;
use base64::Engine as _;
use futures_util::stream::{self, StreamExt, TryStreamExt};
use percent_encoding::{percent_decode_str, utf8_percent_encode, NON_ALPHANUMERIC};
use quick_xml::events::Event;
use quick_xml::Reader;

use super::build_http_client;
use super::provider::StorageProvider;
use crate::error::{CoreError, CoreResult};
use crate::models::{
    file_name_of, infer_file_type, join_virtual_path, normalize_base_url, normalize_virtual_path,
    parent_virtual_path, AccountPermissions, Capabilities, DirPage, FileEntry, HeaderPair,
    ResolvedStream, ServerConfig, StorageSpaceInfo,
};

/// Characters that stay literal when percent-encoding a path segment.
///
/// `NON_ALPHANUMERIC` keeps only ASCII letters/digits; WebDAV servers expect the
/// RFC 3986 unreserved set (`-`, `_`, `.`, `~`) to survive verbatim.
const SEGMENT_SAFE: &percent_encoding::AsciiSet = &NON_ALPHANUMERIC
    .remove(b'-')
    .remove(b'_')
    .remove(b'.')
    .remove(b'~');

/// WebDAV driver.
pub struct WebDavProvider {
    base_url: String,
    base_path: String,
    http: reqwest::Client,
    authorization: Option<String>,
    cached_permissions: tokio::sync::RwLock<Option<AccountPermissions>>,
}

impl std::fmt::Debug for WebDavProvider {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("WebDavProvider")
            .field("base_url", &self.base_url)
            .finish_non_exhaustive()
    }
}

impl WebDavProvider {
    /// Builds a driver from a stored site configuration.
    pub fn new(config: ServerConfig) -> CoreResult<Self> {
        let http = build_http_client(config.allow_insecure_tls)?;
        Self::with_client(config, http)
    }

    /// Builds a driver around an injected HTTP client (used by tests).
    pub fn with_client(config: ServerConfig, http: reqwest::Client) -> CoreResult<Self> {
        let config = config.normalized();
        let base_url = normalize_base_url(&config.base_url);
        if base_url.is_empty() {
            return Err(CoreError::InvalidArgument(
                "WebDAV base_url must not be empty".to_string(),
            ));
        }
        let (origin, raw_base_path) = split_origin_and_path(&base_url);
        let decoded_raw_base = percent_decode_str(&raw_base_path)
            .decode_utf8_lossy()
            .to_string();
        let norm_raw_base = if decoded_raw_base.is_empty() || decoded_raw_base == "/" {
            String::new()
        } else {
            normalize_virtual_path(&decoded_raw_base)
        };
        let norm_root = normalize_virtual_path(&config.root_path);
        let base_path = if norm_root == "/" {
            norm_raw_base
        } else if norm_raw_base.is_empty() {
            norm_root
        } else {
            format!("{}{}", norm_raw_base.trim_end_matches('/'), norm_root)
        };
        let authorization = if config.username.trim().is_empty() {
            None
        } else {
            let raw = format!("{}:{}", config.username, config.password);
            Some(format!(
                "Basic {}",
                base64::engine::general_purpose::STANDARD.encode(raw)
            ))
        };
        Ok(Self {
            base_url: origin,
            base_path,
            http,
            authorization,
            cached_permissions: tokio::sync::RwLock::new(None),
        })
    }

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

    /// Builds the absolute URL of a *collection*, always ending with `/`.
    ///
    /// WebDAV treats a trailing slash as "this is a collection", and several
    /// servers answer `404` on `PROPFIND`/`MKCOL` without it.
    pub fn url_for_dir(&self, path: &str) -> String {
        let url = self.url_for(path);
        if url.ends_with('/') {
            url
        } else {
            format!("{url}/")
        }
    }

    /// Applies Basic auth when credentials are configured.
    fn authorize(&self, builder: reqwest::RequestBuilder) -> reqwest::RequestBuilder {
        match &self.authorization {
            Some(value) => builder.header(reqwest::header::AUTHORIZATION, value),
            None => builder,
        }
    }

    fn map_status(&self, status: u16, message: &str, path: &str) -> CoreError {
        match status {
            401 => CoreError::Auth(if message.is_empty() {
                "unauthorized".to_string()
            } else {
                message.to_string()
            }),
            403 if message.to_ascii_lowercase().contains("password") => {
                CoreError::PasswordRequired(path.to_string())
            }
            403 => CoreError::PermissionDenied(if message.is_empty() {
                "forbidden".to_string()
            } else {
                message.to_string()
            }),
            404 => CoreError::NotFound(path.to_string()),
            409 | 412 => CoreError::Conflict(if message.is_empty() {
                format!("destination already exists: {path}")
            } else {
                message.to_string()
            }),
            429 => CoreError::RateLimited {
                retry_after_secs: None,
            },
            other => CoreError::Upstream {
                status: other,
                message: message.to_string(),
            },
        }
    }

    /// Executes a request and turns non-success statuses into [`CoreError`].
    async fn send_checked(
        &self,
        builder: reqwest::RequestBuilder,
        path: &str,
        accept: &[u16],
    ) -> CoreResult<reqwest::Response> {
        let resp = builder.send().await?;
        let status = resp.status();
        if status.as_u16() == 429 {
            return Err(CoreError::RateLimited {
                retry_after_secs: resp
                    .headers()
                    .get(reqwest::header::RETRY_AFTER)
                    .and_then(|v| v.to_str().ok())
                    .and_then(|v| v.trim().parse::<i64>().ok()),
            });
        }
        if accept.contains(&status.as_u16()) || status.is_success() {
            return Ok(resp);
        }
        let code = status.as_u16();
        let body = resp.text().await.unwrap_or_default();
        Err(self.map_status(code, &body, path))
    }

    /// Runs a `PROPFIND` with the given depth and parses the multistatus body.
    async fn propfind(&self, path: &str, depth: &str) -> CoreResult<Vec<DavEntry>> {
        let url = if depth == "0" && normalize_virtual_path(path) != "/" {
            self.url_for(path)
        } else {
            self.url_for_dir(path)
        };
        let body = r#"<?xml version="1.0" encoding="utf-8"?>
<D:propfind xmlns:D="DAV:">
  <D:prop>
    <D:displayname/>
    <D:getcontentlength/>
    <D:getlastmodified/>
    <D:getetag/>
    <D:resourcetype/>
  </D:prop>
</D:propfind>"#;
        let resp = self
            .authorize(
                self.http
                    .request(
                        reqwest::Method::from_bytes(b"PROPFIND").map_err(|e| {
                            CoreError::InvalidArgument(format!("invalid PROPFIND method: {e}"))
                        })?,
                        &url,
                    )
                    .header("Depth", depth)
                    .header(
                        reqwest::header::CONTENT_TYPE,
                        "application/xml; charset=utf-8",
                    )
                    .body(body),
            )
            .send()
            .await?;
        let status = resp.status();
        if status.as_u16() == 429 {
            return Err(CoreError::RateLimited {
                retry_after_secs: resp
                    .headers()
                    .get(reqwest::header::RETRY_AFTER)
                    .and_then(|v| v.to_str().ok())
                    .and_then(|v| v.trim().parse::<i64>().ok()),
            });
        }
        if !status.is_success() {
            let code = status.as_u16();
            let text = resp.text().await.unwrap_or_default();
            return Err(self.map_status(code, &text, path));
        }
        let body_text = resp.text().await?;
        // A bare `200 OK` (no body) is legal for Depth:0 probes on some servers.
        if body_text.trim().is_empty() {
            return Ok(Vec::new());
        }
        let xml = body_text;
        let exclude_self = if depth == "0" { None } else { Some(path) };
        parse_multistatus_inner(&xml, &self.base_path, exclude_self)
    }

    async fn transfer_dav_single(
        &self,
        verb: &str,
        src_dir: &str,
        dst_dir: &str,
        src_name: &str,
        dst_name: &str,
        overwrite: bool,
    ) -> CoreResult<()> {
        let src_parent = normalize_virtual_path(src_dir);
        let dst_parent = normalize_virtual_path(dst_dir);
        let src = join_virtual_path(&src_parent, src_name);
        let dst = join_virtual_path(&dst_parent, dst_name);
        if src == dst {
            return Ok(());
        }
        let method = custom_method(verb)?;
        let src_url = self.url_for(&src);
        let dst_url = self.url_for(&dst);
        let req = self
            .authorize(self.http.request(method, &src_url))
            .header("Destination", dst_url)
            .header("Overwrite", if overwrite { "T" } else { "F" });
        self.send_checked(req, &dst, &[201, 204]).await?;
        Ok(())
    }

    async fn transfer_dav_items(
        &self,
        verb: &str,
        src_dir: &str,
        dst_dir: &str,
        names: &[String],
    ) -> CoreResult<()> {
        let src_parent = normalize_virtual_path(src_dir);
        let dst_parent = normalize_virtual_path(dst_dir);
        let method = custom_method(verb)?;
        stream::iter(names.iter().cloned())
            .map(|name| {
                let src_parent = src_parent.clone();
                let dst_parent = dst_parent.clone();
                let method = method.clone();
                async move {
                    let src = join_virtual_path(&src_parent, &name);
                    let dst = join_virtual_path(&dst_parent, &name);
                    let src_url = self.url_for(&src);
                    let dst_url = self.url_for(&dst);
                    let req = self
                        .authorize(self.http.request(method, &src_url))
                        .header("Destination", dst_url)
                        .header("Overwrite", "F");
                    self.send_checked(req, &src, &[201, 204]).await
                }
            })
            .buffer_unordered(4)
            .try_for_each(|_| async { Ok(()) })
            .await
    }

    /// Deletes a single WebDAV target with RFC 4918 collection compatibility:
    /// 1. Sends standard `DELETE <url>`.
    /// 2. On upstream HTTP 500/409/405 (common on strict or Go `x/net/webdav`
    ///    servers for collections), retries with a trailing slash `<url>/`.
    /// 3. If still rejected and the target is a non-empty directory, deletes
    ///    children depth-first (bounded to 16 levels) before removing the folder.
    fn delete_single_target<'a>(
        &'a self,
        target: &'a str,
        depth: usize,
    ) -> std::pin::Pin<Box<dyn std::future::Future<Output = CoreResult<()>> + Send + 'a>> {
        Box::pin(async move {
            let url = self.url_for(target);
            let first_err = match self
                .send_checked(self.authorize(self.http.delete(&url)), target, &[200, 204])
                .await
            {
                Ok(_) => return Ok(()),
                Err(err) => err,
            };

            let retryable_collection_err = matches!(
                first_err,
                CoreError::Upstream {
                    status: 405 | 409 | 500,
                    ..
                } | CoreError::Conflict(_)
            );
            if !retryable_collection_err || depth >= 16 {
                return Err(first_err);
            }

            let slash_url = if url.ends_with('/') {
                url.clone()
            } else {
                format!("{url}/")
            };
            if slash_url != url
                && self
                    .send_checked(
                        self.authorize(self.http.delete(&slash_url)),
                        target,
                        &[200, 204],
                    )
                    .await
                    .is_ok()
            {
                return Ok(());
            }

            // If target is a non-empty collection, clear children depth-first then retry.
            let is_dir = self
                .stat(target, None)
                .await
                .map(|e| e.is_dir)
                .unwrap_or(false);
            if !is_dir {
                return Err(first_err);
            }
            let listing = self.list_dir(target, 1, 500, true, None).await?;
            if listing.entries.is_empty() {
                return Err(first_err);
            }
            for child in listing.entries {
                self.delete_single_target(&child.path, depth + 1).await?;
            }
            if self
                .send_checked(self.authorize(self.http.delete(&url)), target, &[200, 204])
                .await
                .is_ok()
            {
                return Ok(());
            }
            self.send_checked(
                self.authorize(self.http.delete(&slash_url)),
                target,
                &[200, 204],
            )
            .await?;
            Ok(())
        })
    }
}

#[async_trait]
impl StorageProvider for WebDavProvider {
    fn capabilities(&self) -> Capabilities {
        Capabilities {
            supports_pagination: false,
            supports_server_search: false,
            supports_thumbnails: false,
            supports_direct_link: true,
            supports_offline_dl: false,
        }
    }

    async fn permissions(&self) -> CoreResult<AccountPermissions> {
        if let Some(cached) = self.cached_permissions.read().await.clone() {
            return Ok(cached);
        }
        let url = self.url_for_dir("/");
        match self
            .authorize(self.http.request(reqwest::Method::OPTIONS, &url))
            .send()
            .await
        {
            Ok(resp) if resp.status().is_success() => {
                let allow_joined = resp
                    .headers()
                    .get_all(reqwest::header::ALLOW)
                    .iter()
                    .filter_map(|v| v.to_str().ok())
                    .collect::<Vec<_>>()
                    .join(",");
                let resolved = AccountPermissions::from_webdav_allow(&allow_joined)
                    .unwrap_or_else(AccountPermissions::full_no_offline);
                *self.cached_permissions.write().await = Some(resolved.clone());
                Ok(resolved)
            }
            // If OPTIONS is unsupported (e.g. 405), cache fallback; if transient/auth error, do not poison cache.
            Ok(resp) if resp.status() == reqwest::StatusCode::METHOD_NOT_ALLOWED => {
                let fallback = AccountPermissions::full_no_offline();
                *self.cached_permissions.write().await = Some(fallback.clone());
                Ok(fallback)
            }
            _ => Ok(AccountPermissions::full_no_offline()),
        }
    }

    async fn test_connection(&self) -> CoreResult<()> {
        self.propfind("/", "0").await.map(|_| ())
    }

    async fn storage_space(&self, path: &str) -> CoreResult<Option<StorageSpaceInfo>> {
        let target = normalize_virtual_path(path);
        let url = self.url_for_dir(&target);
        let body = r#"<?xml version="1.0" encoding="utf-8"?>
<D:propfind xmlns:D="DAV:">
  <D:prop>
    <D:quota-available-bytes/>
    <D:quota-used-bytes/>
  </D:prop>
</D:propfind>"#;
        let Ok(method) = custom_method("PROPFIND") else {
            return Ok(None);
        };
        let Ok(resp) = self
            .authorize(
                self.http
                    .request(method, &url)
                    .header("Depth", "0")
                    .header(
                        reqwest::header::CONTENT_TYPE,
                        "application/xml; charset=utf-8",
                    )
                    .body(body),
            )
            .send()
            .await
        else {
            return Ok(None);
        };
        if !resp.status().is_success() {
            return Ok(None);
        }
        let Ok(xml) = resp.text().await else {
            return Ok(None);
        };
        Ok(parse_webdav_quota(&xml))
    }

    async fn list_dir(
        &self,
        path: &str,
        page: i32,
        per_page: i32,
        _refresh: bool,
        _password: Option<&str>,
    ) -> CoreResult<DirPage> {
        let target = normalize_virtual_path(path);
        let dav_entries = self.propfind(&target, "1").await?;
        let entries: Vec<FileEntry> = dav_entries
            .into_iter()
            .filter(|entry| !same_path(&entry.path, &target))
            .map(|entry| {
                let path = if entry.path.is_empty() || entry.path == "/" {
                    join_virtual_path(&target, &entry.display_name)
                } else {
                    normalize_virtual_path(&entry.path)
                };
                let derived_name = file_name_of(&path);
                let name = if !derived_name.is_empty() && derived_name != "/" {
                    derived_name
                } else {
                    entry.display_name.clone()
                };
                FileEntry {
                    name: name.clone(),
                    path,
                    is_dir: entry.is_collection,
                    size: entry.content_length,
                    modified_at: entry.modified_at,
                    file_type: infer_file_type(&name, entry.is_collection),
                    thumb_url: None,
                    etag: entry.etag,
                    sign: None,
                }
            })
            .collect();
        let total = entries.len() as i64;
        Ok(DirPage {
            path: target,
            entries,
            total,
            page: page.max(1),
            per_page,
            has_more: false,
            from_cache: false,
        })
    }

    async fn stat(&self, path: &str, _password: Option<&str>) -> CoreResult<FileEntry> {
        let target = normalize_virtual_path(path);
        let dav_entries = self.propfind(&target, "0").await?;
        let entry = dav_entries
            .into_iter()
            .next()
            .ok_or_else(|| CoreError::NotFound(target.clone()))?;
        let name = if entry.display_name.is_empty() {
            file_name_of(&target)
        } else {
            entry.display_name.clone()
        };
        Ok(FileEntry {
            name: name.clone(),
            path: target,
            is_dir: entry.is_collection,
            size: entry.content_length,
            modified_at: entry.modified_at,
            file_type: infer_file_type(&name, entry.is_collection),
            thumb_url: None,
            etag: entry.etag,
            sign: None,
        })
    }

    async fn resolve_stream(
        &self,
        path: &str,
        _password: Option<&str>,
    ) -> CoreResult<ResolvedStream> {
        let target = normalize_virtual_path(path);
        let url = self.url_for(&target);
        let head = self
            .authorize(
                self.http
                    .head(&url)
                    .header(reqwest::header::ACCEPT_ENCODING, "identity"),
            )
            .send()
            .await?;
        let status = head.status();
        if status.as_u16() == 429 {
            return Err(CoreError::RateLimited {
                retry_after_secs: head
                    .headers()
                    .get(reqwest::header::RETRY_AFTER)
                    .and_then(|v| v.to_str().ok())
                    .and_then(|v| v.trim().parse::<i64>().ok()),
            });
        }
        if matches!(status.as_u16(), 405 | 501) {
            let mut headers = Vec::new();
            if let Some(value) = &self.authorization {
                headers.push(HeaderPair {
                    name: "Authorization".to_string(),
                    value: value.clone(),
                });
            }
            return Ok(ResolvedStream {
                url,
                headers,
                content_length: None,
                accept_ranges: true,
                expires_at: None,
            });
        }
        if !status.is_success() {
            let code = status.as_u16();
            return Err(self.map_status(code, "", &target));
        }
        let content_length = head
            .headers()
            .get(reqwest::header::CONTENT_LENGTH)
            .and_then(|v| v.to_str().ok())
            .and_then(|v| v.trim().parse::<i64>().ok());
        let accept_ranges = head
            .headers()
            .get(reqwest::header::ACCEPT_RANGES)
            .and_then(|v| v.to_str().ok())
            .map(|v| v.to_ascii_lowercase().contains("bytes"))
            .unwrap_or(true);
        let mut headers = Vec::new();
        if let Some(value) = &self.authorization {
            headers.push(HeaderPair {
                name: "Authorization".to_string(),
                value: value.clone(),
            });
        }
        // NOTE: Never inject `If-Match: <ETag>` into GET headers — RFC 9110 §13.1.1
        // requires strong comparison, which returns 412 Precondition Failed on every
        // WebDAV server emitting weak ETags (`W/"..."`, e.g. Apache/Nextcloud/Caddy).
        Ok(ResolvedStream {
            url,
            headers,
            content_length,
            accept_ranges,
            expires_at: None,
        })
    }

    async fn mkdir(&self, path: &str) -> CoreResult<()> {
        let target = normalize_virtual_path(path);
        let url = self.url_for_dir(&target);
        let method = custom_method("MKCOL")?;
        let request = self.authorize(self.http.request(method, &url));
        self.send_checked(request, &target, &[200, 201, 204])
            .await?;
        Ok(())
    }

    async fn rename(&self, path: &str, new_name: &str) -> CoreResult<()> {
        let target = normalize_virtual_path(path);
        let parent = parent_virtual_path(&target);
        let destination = join_virtual_path(&parent, new_name);
        let source_url = self.url_for(&target);
        let destination_url = self.url_for(&destination);
        let method = custom_method("MOVE")?;
        let request = self
            .authorize(self.http.request(method, &source_url))
            .header("Destination", destination_url)
            .header("Overwrite", "F");
        self.send_checked(request, &target, &[201, 204]).await?;
        Ok(())
    }

    async fn delete(&self, dir_path: &str, names: &[String]) -> CoreResult<()> {
        let parent = normalize_virtual_path(dir_path);
        stream::iter(names.iter().cloned())
            .map(|name| {
                let parent = parent.clone();
                async move {
                    let target = join_virtual_path(&parent, &name);
                    self.delete_single_target(&target, 0).await
                }
            })
            .buffer_unordered(4)
            .try_for_each(|_| async { Ok(()) })
            .await
    }

    async fn copy_items(&self, src_dir: &str, dst_dir: &str, names: &[String]) -> CoreResult<()> {
        self.transfer_dav_items("COPY", src_dir, dst_dir, names)
            .await
    }

    async fn move_items(&self, src_dir: &str, dst_dir: &str, names: &[String]) -> CoreResult<()> {
        self.transfer_dav_items("MOVE", src_dir, dst_dir, names)
            .await
    }

    async fn copy_item_resolved(
        &self,
        src_dir: &str,
        dst_dir: &str,
        src_name: &str,
        dst_name: &str,
        overwrite: bool,
    ) -> CoreResult<()> {
        self.transfer_dav_single("COPY", src_dir, dst_dir, src_name, dst_name, overwrite)
            .await
    }

    async fn move_item_resolved(
        &self,
        src_dir: &str,
        dst_dir: &str,
        src_name: &str,
        dst_name: &str,
        overwrite: bool,
    ) -> CoreResult<()> {
        self.transfer_dav_single("MOVE", src_dir, dst_dir, src_name, dst_name, overwrite)
            .await
    }

    async fn upload_stream(
        &self,
        remote_path: &str,
        body: reqwest::Body,
        content_length: u64,
    ) -> CoreResult<()> {
        let url = self.url_for(remote_path);
        let req = self
            .authorize(self.http.put(&url))
            .header(reqwest::header::CONTENT_LENGTH, content_length)
            .body(body);
        let resp = req.send().await?;
        let status = resp.status().as_u16();
        if status == 429 {
            return Err(CoreError::RateLimited {
                retry_after_secs: resp
                    .headers()
                    .get(reqwest::header::RETRY_AFTER)
                    .and_then(|v| v.to_str().ok())
                    .and_then(|v| v.trim().parse::<i64>().ok()),
            });
        }
        if status == 401 {
            return Err(CoreError::Auth(format!("WebDAV PUT rejected ({status})")));
        }
        if status == 403 {
            return Err(CoreError::PermissionDenied(format!(
                "WebDAV PUT forbidden ({status})"
            )));
        }
        if !(200..300).contains(&status) {
            return Err(CoreError::Upstream {
                status,
                message: format!("WebDAV PUT failed with HTTP {status}"),
            });
        }
        Ok(())
    }
}

/// One parsed `<response>` element of a WebDAV multistatus document.
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct DavEntry {
    pub href: String,
    pub path: String,
    pub display_name: String,
    pub content_length: i64,
    pub modified_at: i64,
    pub etag: Option<String>,
    pub is_collection: bool,
}

/// Zero-allocation XML local-name byte slice after the final `:` namespace prefix.
#[inline]
fn local_name_bytes(raw: &[u8]) -> &[u8] {
    match raw.iter().rposition(|&b| b == b':') {
        Some(idx) => &raw[idx + 1..],
        None => raw,
    }
}

/// Normalizes an XML tag name to its lowercased local name.
///
/// `D:response`, `d:response` and `lp1:response` all become `response`.
pub fn local_name(raw: &[u8]) -> String {
    String::from_utf8_lossy(local_name_bytes(raw)).to_ascii_lowercase()
}

/// Properties collected inside one `<propstat>` block until its `<status>` is checked.
#[derive(Debug, Default)]
struct PropstatScratch {
    display_name: Option<String>,
    content_length: Option<i64>,
    modified_at: Option<i64>,
    etag: Option<String>,
    is_collection: bool,
    status_line: String,
}

impl PropstatScratch {
    fn is_ok(&self) -> bool {
        let s = self.status_line.trim();
        // Minimal mocks may omit `<status>`; RFC 4918 responses emit `HTTP/1.1 200 OK`.
        s.is_empty() || s.contains(" 200 ") || s.ends_with(" 200")
    }

    fn apply_to(self, entry: &mut DavEntry) {
        if let Some(name) = self.display_name.filter(|s| !s.is_empty()) {
            entry.display_name = name;
        }
        if let Some(len) = self.content_length {
            entry.content_length = len;
        }
        if let Some(ts) = self.modified_at.filter(|&v| v > 0) {
            entry.modified_at = ts;
        }
        if let Some(et) = self.etag.filter(|s| !s.is_empty()) {
            entry.etag = Some(et);
        }
        if self.is_collection {
            entry.is_collection = true;
        }
    }
}

/// Parses a WebDAV `multistatus` body with a streaming pull reader.
///
/// Only `<propstat>` blocks with a `200 OK` status (or omitted status) merge into
/// the resulting [`DavEntry`], preventing trailing `404 Not Found` propstats from
/// wiping valid properties like `displayname` or `getetag`.
pub fn parse_multistatus(
    xml: &str,
    base_path: &str,
    request_path: &str,
) -> CoreResult<Vec<DavEntry>> {
    let decoded_base = percent_decode_str(base_path)
        .decode_utf8_lossy()
        .to_string();
    parse_multistatus_inner(xml, &decoded_base, Some(request_path))
}

fn parse_multistatus_inner(
    xml: &str,
    base_path: &str,
    exclude_request_path: Option<&str>,
) -> CoreResult<Vec<DavEntry>> {
    let mut reader = Reader::from_str(xml);
    // Do NOT enable `trim_text(true)`: in quick-xml 0.38, XML entities such as `&amp;`
    // are split into `Event::GeneralRef` between adjacent `Event::Text` chunks, so
    // trimming text chunks silently strips spaces around `&` (e.g. `Tom &amp; Jerry`).
    reader.config_mut().trim_text(false);

    let mut entries: Vec<DavEntry> = Vec::new();
    let mut current: Option<DavEntry> = None;
    let mut propstat: Option<PropstatScratch> = None;
    let mut capture: Option<&'static str> = None;
    let mut buffer = String::new();
    let mut buf = Vec::new();

    loop {
        match reader.read_event_into(&mut buf) {
            Ok(Event::Start(event)) => {
                let qname = event.name();
                let tag = local_name_bytes(qname.as_ref());
                if tag.eq_ignore_ascii_case(b"response") {
                    current = Some(DavEntry::default());
                    propstat = None;
                } else if tag.eq_ignore_ascii_case(b"propstat") {
                    propstat = Some(PropstatScratch::default());
                } else if tag.eq_ignore_ascii_case(b"href") {
                    capture = Some("href");
                } else if tag.eq_ignore_ascii_case(b"displayname") {
                    capture = Some("displayname");
                } else if tag.eq_ignore_ascii_case(b"getcontentlength") {
                    capture = Some("getcontentlength");
                } else if tag.eq_ignore_ascii_case(b"getlastmodified") {
                    capture = Some("getlastmodified");
                } else if tag.eq_ignore_ascii_case(b"getetag") {
                    capture = Some("getetag");
                } else if tag.eq_ignore_ascii_case(b"status") {
                    capture = Some("status");
                } else if tag.eq_ignore_ascii_case(b"collection") {
                    if let Some(ps) = propstat.as_mut() {
                        ps.is_collection = true;
                    } else if let Some(entry) = current.as_mut() {
                        entry.is_collection = true;
                    }
                }
                buffer.clear();
            }
            Ok(Event::Empty(event)) => {
                // `<D:collection/>` marks a directory without any text content.
                if local_name_bytes(event.name().as_ref()).eq_ignore_ascii_case(b"collection") {
                    if let Some(ps) = propstat.as_mut() {
                        ps.is_collection = true;
                    } else if let Some(entry) = current.as_mut() {
                        entry.is_collection = true;
                    }
                }
            }
            Ok(Event::Text(event)) => {
                if capture.is_some() {
                    let raw = event.decode().unwrap_or_default();
                    let unescaped =
                        quick_xml::escape::unescape(raw.as_ref()).unwrap_or_else(|_| raw.clone());
                    buffer.push_str(unescaped.as_ref());
                }
            }
            Ok(Event::GeneralRef(event)) => {
                if capture.is_some() {
                    if let Ok(Some(ch)) = event.resolve_char_ref() {
                        buffer.push(ch);
                    } else if let Ok(name) = event.decode() {
                        if let Some(resolved) = quick_xml::escape::resolve_xml_entity(name.as_ref())
                        {
                            buffer.push_str(resolved);
                        } else {
                            buffer.push('&');
                            buffer.push_str(name.as_ref());
                            buffer.push(';');
                        }
                    }
                }
            }
            Ok(Event::CData(event)) => {
                if capture.is_some() {
                    buffer.push_str(&String::from_utf8_lossy(&event));
                }
            }
            Ok(Event::End(event)) => {
                let qname = event.name();
                let tag = local_name_bytes(qname.as_ref());
                if tag.eq_ignore_ascii_case(b"href")
                    || tag.eq_ignore_ascii_case(b"displayname")
                    || tag.eq_ignore_ascii_case(b"getcontentlength")
                    || tag.eq_ignore_ascii_case(b"getlastmodified")
                    || tag.eq_ignore_ascii_case(b"getetag")
                    || tag.eq_ignore_ascii_case(b"status")
                {
                    if let Some(field) = capture {
                        let trimmed = buffer.trim().to_string();
                        match field {
                            "href" => {
                                if let Some(entry) = current.as_mut() {
                                    if entry.href.is_empty() {
                                        entry.href = trimmed;
                                    }
                                }
                            }
                            "status" => {
                                if let Some(ps) = propstat.as_mut() {
                                    ps.status_line = trimmed;
                                }
                            }
                            "displayname" => {
                                // Preserve literal spaces in filenames; only strip XML line breaks.
                                let raw_name = buffer.trim_matches(['\r', '\n']);
                                let decoded =
                                    percent_decode_str(raw_name).decode_utf8_lossy().to_string();
                                if let Some(ps) = propstat.as_mut() {
                                    ps.display_name = Some(decoded);
                                } else if let Some(entry) = current.as_mut() {
                                    entry.display_name = decoded;
                                }
                            }
                            "getcontentlength" => {
                                if let Ok(len) = trimmed.parse::<i64>() {
                                    if let Some(ps) = propstat.as_mut() {
                                        ps.content_length = Some(len);
                                    } else if let Some(entry) = current.as_mut() {
                                        entry.content_length = len;
                                    }
                                }
                            }
                            "getlastmodified" => {
                                let ts = parse_http_date(&trimmed);
                                if let Some(ps) = propstat.as_mut() {
                                    ps.modified_at = Some(ts);
                                } else if let Some(entry) = current.as_mut() {
                                    entry.modified_at = ts;
                                }
                            }
                            "getetag" => {
                                let et = if trimmed.is_empty() {
                                    None
                                } else {
                                    Some(trimmed)
                                };
                                if let Some(ps) = propstat.as_mut() {
                                    ps.etag = et;
                                } else if let Some(entry) = current.as_mut() {
                                    entry.etag = et;
                                }
                            }
                            _ => {}
                        }
                    }
                    capture = None;
                    buffer.clear();
                } else if tag.eq_ignore_ascii_case(b"propstat") {
                    if let (Some(ps), Some(entry)) = (propstat.take(), current.as_mut()) {
                        if ps.is_ok() {
                            ps.apply_to(entry);
                        }
                    }
                } else if tag.eq_ignore_ascii_case(b"response") {
                    if let Some(mut entry) = current.take() {
                        entry.path = href_to_virtual_path(&entry.href, base_path);
                        let is_self = exclude_request_path
                            .is_some_and(|req_path| same_path(&entry.path, req_path));
                        if !is_self {
                            entries.push(entry);
                        }
                    }
                }
            }
            Ok(Event::Eof) => break,
            Ok(_) => {}
            Err(e) => {
                return Err(CoreError::Upstream {
                    status: 0,
                    message: format!("malformed WebDAV multistatus XML: {e}"),
                })
            }
        }
        buf.clear();
    }

    Ok(entries)
}

/// Converts a raw `href` into a normalized virtual path, stripping an already-decoded `base_path`.
fn href_to_virtual_path(href: &str, base_path: &str) -> String {
    let without_scheme = match href.find("://") {
        Some(idx) => match href[idx + 3..].find('/') {
            Some(slash) => &href[idx + 3 + slash..],
            None => "/",
        },
        None => href,
    };
    // Strip URL query/fragment delimiters BEFORE percent-decoding so filenames
    // containing literal `#` or `?` (encoded as `%23` / `%3F` in href) survive intact.
    let raw_path = match without_scheme.find(['?', '#']) {
        Some(idx) => &without_scheme[..idx],
        None => without_scheme,
    };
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

/// Compares two virtual paths ignoring trailing slashes and case of the slash.
fn same_path(a: &str, b: &str) -> bool {
    normalize_virtual_path(a) == normalize_virtual_path(b)
}

/// Parses an RFC 2822/HTTP date, degrading to `0` on failure.
fn parse_http_date(raw: &str) -> i64 {
    let raw = raw.trim();
    if raw.is_empty() {
        return 0;
    }
    if let Ok(dt) = chrono::DateTime::parse_from_rfc2822(raw) {
        return dt.timestamp();
    }
    if let Ok(dt) = chrono::DateTime::parse_from_rfc3339(raw) {
        return dt.timestamp();
    }
    0
}

/// Splits `http://host:port/base/path` into the origin and the base path.
fn split_origin_and_path(url: &str) -> (String, String) {
    let Some(scheme_end) = url.find("://") else {
        return (url.trim_end_matches('/').to_string(), String::new());
    };
    let after_scheme = scheme_end + 3;
    match url[after_scheme..].find('/') {
        Some(offset) => {
            let origin = url[..after_scheme + offset]
                .trim_end_matches('/')
                .to_string();
            let path = url[after_scheme + offset..]
                .trim_end_matches('/')
                .to_string();
            (origin, path)
        }
        None => (url.trim_end_matches('/').to_string(), String::new()),
    }
}

/// Builds a WebDAV verb such as `PROPFIND`, `MKCOL` or `MOVE`.
fn custom_method(verb: &str) -> CoreResult<reqwest::Method> {
    reqwest::Method::from_bytes(verb.as_bytes())
        .map_err(|e| CoreError::InvalidArgument(format!("invalid WebDAV method {verb}: {e}")))
}

/// Parses RFC 4331 `DAV:quota-available-bytes` and `DAV:quota-used-bytes` from a
/// `PROPFIND` `Depth: 0` multistatus XML response (ignoring non-200 propstats).
fn parse_webdav_quota(xml: &str) -> Option<StorageSpaceInfo> {
    let mut reader = Reader::from_str(xml);
    // Do NOT enable `trim_text(true)`: in quick-xml 0.38, XML entities such as `&amp;`
    // are split into `Event::GeneralRef` between adjacent `Event::Text` chunks, so
    // trimming text chunks silently strips spaces around `&` (e.g. `Tom &amp; Jerry`).
    reader.config_mut().trim_text(false);
    let mut buf = Vec::new();
    let mut capture: Option<&'static str> = None;
    let mut buffer = String::new();

    let mut propstat_status = String::new();
    let mut propstat_avail: Option<i64> = None;
    let mut propstat_used: Option<i64> = None;

    let mut available: Option<i64> = None;
    let mut used: Option<i64> = None;

    loop {
        match reader.read_event_into(&mut buf) {
            Ok(Event::Start(event)) => {
                let qname = event.name();
                let tag = local_name_bytes(qname.as_ref());
                if tag.eq_ignore_ascii_case(b"propstat") {
                    propstat_status.clear();
                    propstat_avail = None;
                    propstat_used = None;
                } else if tag.eq_ignore_ascii_case(b"quota-available-bytes") {
                    capture = Some("avail");
                } else if tag.eq_ignore_ascii_case(b"quota-used-bytes") {
                    capture = Some("used");
                } else if tag.eq_ignore_ascii_case(b"status") {
                    capture = Some("status");
                }
                buffer.clear();
            }
            Ok(Event::Text(event)) => {
                if capture.is_some() {
                    let raw = event.decode().unwrap_or_default();
                    buffer.push_str(raw.as_ref());
                }
            }
            Ok(Event::End(event)) => {
                let qname = event.name();
                let tag = local_name_bytes(qname.as_ref());
                if tag.eq_ignore_ascii_case(b"quota-available-bytes")
                    || tag.eq_ignore_ascii_case(b"quota-used-bytes")
                    || tag.eq_ignore_ascii_case(b"status")
                {
                    if let Some(field) = capture.take() {
                        let val = buffer.trim();
                        match field {
                            "avail" => {
                                if let Ok(n) = val.parse::<i64>() {
                                    if n >= 0 {
                                        propstat_avail = Some(n);
                                    }
                                }
                            }
                            "used" => {
                                if let Ok(n) = val.parse::<i64>() {
                                    if n >= 0 {
                                        propstat_used = Some(n);
                                    }
                                }
                            }
                            "status" => propstat_status = val.to_string(),
                            _ => {}
                        }
                    }
                    buffer.clear();
                } else if tag.eq_ignore_ascii_case(b"propstat") {
                    let ok = propstat_status.is_empty()
                        || propstat_status
                            .split_whitespace()
                            .nth(1)
                            .and_then(|s| s.parse::<u16>().ok())
                            .is_some_and(|code| (200..300).contains(&code));
                    if ok {
                        if propstat_avail.is_some() {
                            available = propstat_avail;
                        }
                        if propstat_used.is_some() {
                            used = propstat_used;
                        }
                    }
                }
            }
            Ok(Event::Eof) => break,
            Ok(_) => {}
            Err(_) => return None,
        }
        buf.clear();
    }

    let (free_bytes, used_bytes) = match (available, used) {
        (Some(free), Some(used)) => (free, used),
        _ => return None,
    };
    let total_bytes = used_bytes.saturating_add(free_bytes);
    if total_bytes <= 0 {
        return None;
    }
    Some(StorageSpaceInfo {
        total_bytes,
        used_bytes,
        free_bytes,
        is_aggregated: false,
        mount_count: 1,
    })
}
