//! WebDAV streaming driver.
//!
//! `PROPFIND` responses are parsed with `quick_xml`'s pull reader: no DOM tree,
//! no regex, bounded memory. Namespace prefixes (`D:`, `d:`, `lp1:`, ...) are
//! normalized away by [`local_name`].

mod ops;
mod url;
pub mod xml;

use async_trait::async_trait;
use base64::Engine as _;
use futures_util::stream::{self, StreamExt, TryStreamExt};
use percent_encoding::percent_decode_str;

use super::build_http_client;
use super::provider::StorageProvider;
use super::{parse_retry_after, read_bounded_text, MAX_API_RESPONSE_BYTES};
use crate::error::{CoreError, CoreResult};
use crate::models::{
    file_name_of, infer_file_type, join_virtual_path, normalize_base_url, normalize_virtual_path,
    parent_virtual_path, validate_entry_name, AccountPermissions, Capabilities, DirPage, FileEntry,
    HeaderPair, ResolvedStream, ServerConfig, StorageSpaceInfo,
};

pub use xml::{local_name, parse_multistatus, DavEntry};

use self::url::{custom_method, same_path, split_origin_and_path};
use self::xml::parse_webdav_quota;

/// WebDAV driver.
pub struct WebDavProvider {
    pub(super) base_url: String,
    pub(super) base_path: String,
    pub(super) http: reqwest::Client,
    pub(super) authorization: Option<String>,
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

    /// Applies Basic auth when credentials are configured.
    pub(super) fn authorize(&self, builder: reqwest::RequestBuilder) -> reqwest::RequestBuilder {
        match &self.authorization {
            Some(value) => builder.header(reqwest::header::AUTHORIZATION, value),
            None => builder,
        }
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
            // Cache fallback ONLY when server explicitly reports 405 Method Not Allowed.
            Ok(resp) if resp.status() == reqwest::StatusCode::METHOD_NOT_ALLOWED => {
                let fallback = AccountPermissions::full_no_offline();
                *self.cached_permissions.write().await = Some(fallback.clone());
                Ok(fallback)
            }
            // Fail-closed on 401/403/5xx/network errors without caching the transient result.
            _ => Ok(AccountPermissions::read_only()),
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
        let Ok(xml) = read_bounded_text(resp, MAX_API_RESPONSE_BYTES).await else {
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
        let total = i64::try_from(entries.len()).unwrap_or(i64::MAX);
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
                retry_after_secs: parse_retry_after(&head),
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
            .is_none_or(|v| v.to_ascii_lowercase().contains("bytes"));
        let mut headers = Vec::new();
        if let Some(value) = &self.authorization {
            headers.push(HeaderPair {
                name: "Authorization".to_string(),
                value: value.clone(),
            });
        }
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
        validate_entry_name(new_name)?;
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
        for name in names {
            validate_entry_name(name)?;
        }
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
            .try_for_each(|()| async { Ok(()) })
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
                retry_after_secs: parse_retry_after(&resp),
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
