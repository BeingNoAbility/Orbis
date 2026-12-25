//! WebDAV HTTP operations (`PROPFIND`, `COPY`, `MOVE`, recursive collection `DELETE`).

use futures_util::stream::{self, StreamExt, TryStreamExt};

use super::url::custom_method;
use super::xml::{parse_multistatus_inner, DavEntry};
use super::WebDavProvider;
use crate::error::{CoreError, CoreResult};
use crate::models::{join_virtual_path, normalize_virtual_path, validate_entry_name};
use crate::storage::provider::StorageProvider;
use crate::storage::{parse_retry_after, read_bounded_text, MAX_API_RESPONSE_BYTES};

impl WebDavProvider {
    pub(super) fn map_status(&self, status: u16, message: &str, path: &str) -> CoreError {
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

    pub(super) async fn send_checked(
        &self,
        builder: reqwest::RequestBuilder,
        path: &str,
        accept: &[u16],
    ) -> CoreResult<reqwest::Response> {
        let resp = builder.send().await?;
        let status = resp.status();
        if status.as_u16() == 429 {
            return Err(CoreError::RateLimited {
                retry_after_secs: parse_retry_after(&resp),
            });
        }
        if accept.contains(&status.as_u16()) || status.is_success() {
            return Ok(resp);
        }
        let code = status.as_u16();
        let body = read_bounded_text(resp, 64 * 1024).await.unwrap_or_default();
        Err(self.map_status(code, &body, path))
    }

    pub(super) async fn propfind(&self, path: &str, depth: &str) -> CoreResult<Vec<DavEntry>> {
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
                    .request(custom_method("PROPFIND")?, &url)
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
                retry_after_secs: parse_retry_after(&resp),
            });
        }
        if !status.is_success() {
            let code = status.as_u16();
            let text = read_bounded_text(resp, 64 * 1024).await.unwrap_or_default();
            return Err(self.map_status(code, &text, path));
        }
        let body_text = read_bounded_text(resp, MAX_API_RESPONSE_BYTES).await?;
        if body_text.trim().is_empty() {
            return Ok(Vec::new());
        }
        let exclude_self = if depth == "0" { None } else { Some(path) };
        parse_multistatus_inner(&body_text, &self.base_path, exclude_self)
    }

    pub(super) async fn transfer_dav_single(
        &self,
        verb: &str,
        src_dir: &str,
        dst_dir: &str,
        src_name: &str,
        dst_name: &str,
        overwrite: bool,
    ) -> CoreResult<()> {
        validate_entry_name(src_name)?;
        validate_entry_name(dst_name)?;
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

    pub(super) async fn transfer_dav_items(
        &self,
        verb: &str,
        src_dir: &str,
        dst_dir: &str,
        names: &[String],
    ) -> CoreResult<()> {
        for name in names {
            validate_entry_name(name)?;
        }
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

    /// Deletes a single WebDAV target with RFC 4918 collection compatibility.
    pub(super) fn delete_single_target<'a>(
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

            let is_dir = self.stat(target, None).await.is_ok_and(|e| e.is_dir);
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
