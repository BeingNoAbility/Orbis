//! OpenList atomic copy/move staging, search, storage quota aggregation, and streaming upload.

use super::client::{
    decode_api_response, map_code, mount_details_to_space, ApiResp, FsGetData, FsListData,
    FsSearchData,
};
use super::OpenListProvider;
use crate::error::{CoreError, CoreResult};
use crate::models::{
    infer_file_type, join_virtual_path, normalize_virtual_path, validate_entry_name, DirPage,
    FileEntry, StorageSpaceInfo,
};
use crate::storage::parse_retry_after;
use crate::storage::provider::StorageProvider;

fn unique_staging_name(prefix: &str) -> String {
    let full = uuid::Uuid::new_v4().simple().to_string();
    let nonce = full.get(..10).unwrap_or(&full);
    format!(".orbis_{prefix}_{nonce}")
}

fn strip_prefix_boundary(path: &str, prefix: &str) -> String {
    if prefix.is_empty() {
        return path.to_string();
    }
    if path == prefix {
        return "/".to_string();
    }
    match path.strip_prefix(prefix) {
        Some(rest) if rest.starts_with('/') => rest.to_string(),
        _ => path.to_string(),
    }
}

impl OpenListProvider {
    /// Checks whether `path` exists, distinguishing genuine `NotFound` from transient/auth errors.
    async fn exists_checked(&self, path: &str) -> CoreResult<bool> {
        match self.stat(path, None).await {
            Ok(_) => Ok(true),
            Err(CoreError::NotFound(_)) => Ok(false),
            Err(other) => Err(other),
        }
    }

    /// Moves an existing destination item into an ephemeral sibling backup directory
    /// if it exists, returning `Some((backup_name, backup_dir))` for atomic rollback.
    async fn backup_existing_if_present(
        &self,
        dst_norm: &str,
        dst_name: &str,
    ) -> CoreResult<Option<(String, String)>> {
        let dst_full = join_virtual_path(dst_norm, dst_name);
        if !self.exists_checked(&dst_full).await? {
            return Ok(None);
        }
        let backup_name = unique_staging_name("bak");
        let backup_dir = join_virtual_path(dst_norm, &backup_name);
        self.mkdir(&backup_dir).await?;
        if let Err(err) = self
            .move_items(dst_norm, &backup_dir, &[dst_name.to_string()])
            .await
        {
            let _ = self.delete(dst_norm, &[backup_name]).await;
            return Err(err);
        }
        Ok(Some((backup_name, backup_dir)))
    }

    /// Restores a previously backed-up destination item after a failed commit.
    async fn restore_backup(
        &self,
        dst_norm: &str,
        dst_name: &str,
        backup: Option<(String, String)>,
    ) {
        if let Some((backup_name, backup_dir)) = backup {
            if self
                .move_items(&backup_dir, dst_norm, &[dst_name.to_string()])
                .await
                .is_ok()
            {
                let _ = self.delete(dst_norm, &[backup_name]).await;
            }
        }
    }

    /// Copies a single item with atomic staging overwrite: the existing destination is
    /// NEVER removed before the new copy has succeeded inside a staging directory.
    pub(super) async fn copy_item_atomic(
        &self,
        src_dir: &str,
        dst_dir: &str,
        src_name: &str,
        dst_name: &str,
        overwrite: bool,
    ) -> CoreResult<()> {
        validate_entry_name(src_name)?;
        validate_entry_name(dst_name)?;
        let src_norm = normalize_virtual_path(src_dir);
        let dst_norm = normalize_virtual_path(dst_dir);
        let src_full = join_virtual_path(&src_norm, src_name);
        let dst_full = join_virtual_path(&dst_norm, dst_name);
        if src_full == dst_full {
            return Ok(());
        }
        if !overwrite && src_name == dst_name {
            return self
                .copy_items(&src_norm, &dst_norm, &[src_name.to_string()])
                .await;
        }

        // Stage into an ephemeral sibling directory inside `dst_norm` FIRST so a copy
        // failure can never destroy a pre-existing destination file.
        let staging_name = unique_staging_name("tmp");
        let staging_dir = join_virtual_path(&dst_norm, &staging_name);
        self.mkdir(&staging_dir).await?;

        let staged_res = async {
            self.copy_items(&src_norm, &staging_dir, &[src_name.to_string()])
                .await?;
            if src_name != dst_name {
                let staged_item = join_virtual_path(&staging_dir, src_name);
                self.rename(&staged_item, dst_name).await?;
            }
            Ok(())
        }
        .await;
        if let Err(err) = staged_res {
            let _ = self.delete(&dst_norm, &[staging_name]).await;
            return Err(err);
        }

        let backup = if overwrite {
            match self.backup_existing_if_present(&dst_norm, dst_name).await {
                Ok(bak) => bak,
                Err(err) => {
                    let _ = self.delete(&dst_norm, &[staging_name]).await;
                    return Err(err);
                }
            }
        } else {
            None
        };

        match self
            .move_items(&staging_dir, &dst_norm, &[dst_name.to_string()])
            .await
        {
            Ok(()) => {
                if let Some((backup_name, _)) = backup {
                    let _ = self.delete(&dst_norm, &[backup_name]).await;
                }
                let _ = self.delete(&dst_norm, &[staging_name]).await;
                Ok(())
            }
            Err(err) => {
                self.restore_backup(&dst_norm, dst_name, backup).await;
                let _ = self.delete(&dst_norm, &[staging_name]).await;
                Err(err)
            }
        }
    }

    /// Moves a single item with backup/rollback overwrite protection and strict
    /// `NotFound` discrimination on conflict checks.
    pub(super) async fn move_item_atomic(
        &self,
        src_dir: &str,
        dst_dir: &str,
        src_name: &str,
        dst_name: &str,
        overwrite: bool,
    ) -> CoreResult<()> {
        validate_entry_name(src_name)?;
        validate_entry_name(dst_name)?;
        let src_norm = normalize_virtual_path(src_dir);
        let dst_norm = normalize_virtual_path(dst_dir);
        let src_full = join_virtual_path(&src_norm, src_name);
        let dst_full = join_virtual_path(&dst_norm, dst_name);
        if src_full == dst_full {
            return Ok(());
        }
        if !overwrite && src_name == dst_name {
            return self
                .move_items(&src_norm, &dst_norm, &[src_name.to_string()])
                .await;
        }
        if !overwrite && src_norm == dst_norm {
            return self.rename(&src_full, dst_name).await;
        }

        // Fast same-name overwrite or same-dir rename overwrite: back up existing dst first,
        // execute the move/rename, and restore backup if the server rejects the move.
        if src_name == dst_name || src_norm == dst_norm {
            let backup = if overwrite {
                self.backup_existing_if_present(&dst_norm, dst_name).await?
            } else {
                None
            };
            let op_res = if src_norm == dst_norm {
                self.rename(&src_full, dst_name).await
            } else {
                self.move_items(&src_norm, &dst_norm, &[src_name.to_string()])
                    .await
            };
            match op_res {
                Ok(()) => {
                    if let Some((backup_name, _)) = backup {
                        let _ = self.delete(&dst_norm, &[backup_name]).await;
                    }
                    return Ok(());
                }
                Err(err) => {
                    self.restore_backup(&dst_norm, dst_name, backup).await;
                    return Err(err);
                }
            }
        }

        // Cross-directory move + rename: if `dst_name` is confirmed absent in `src_dir`
        // (strictly `NotFound`), rename in place then move; otherwise stage in `dst_dir`.
        let src_target_candidate = join_virtual_path(&src_norm, dst_name);
        if !self.exists_checked(&src_target_candidate).await? {
            let backup = if overwrite {
                self.backup_existing_if_present(&dst_norm, dst_name).await?
            } else {
                None
            };
            if let Err(err) = self.rename(&src_full, dst_name).await {
                self.restore_backup(&dst_norm, dst_name, backup).await;
                return Err(err);
            }
            if let Err(err) = self
                .move_items(&src_norm, &dst_norm, &[dst_name.to_string()])
                .await
            {
                let _ = self.rename(&src_target_candidate, src_name).await;
                self.restore_backup(&dst_norm, dst_name, backup).await;
                return Err(err);
            }
            if let Some((backup_name, _)) = backup {
                let _ = self.delete(&dst_norm, &[backup_name]).await;
            }
            return Ok(());
        }

        let staging_name = unique_staging_name("tmp");
        let staging_dir = join_virtual_path(&dst_norm, &staging_name);
        self.mkdir(&staging_dir).await?;
        let mut moved_to_staging = false;
        let mut renamed_in_staging = false;
        let mut backup: Option<(String, String)> = None;
        let res = async {
            self.move_items(&src_norm, &staging_dir, &[src_name.to_string()])
                .await?;
            moved_to_staging = true;
            let staged_item = join_virtual_path(&staging_dir, src_name);
            self.rename(&staged_item, dst_name).await?;
            renamed_in_staging = true;
            if overwrite {
                backup = self.backup_existing_if_present(&dst_norm, dst_name).await?;
            }
            self.move_items(&staging_dir, &dst_norm, &[dst_name.to_string()])
                .await
        }
        .await;
        match res {
            Ok(()) => {
                if let Some((backup_name, _)) = backup {
                    let _ = self.delete(&dst_norm, &[backup_name]).await;
                }
                let _ = self.delete(&dst_norm, &[staging_name]).await;
                Ok(())
            }
            Err(err) => {
                self.restore_backup(&dst_norm, dst_name, backup).await;
                if !moved_to_staging {
                    let confirmed_empty = self
                        .list_dir(&staging_dir, 1, 1, true, None)
                        .await
                        .is_ok_and(|page| page.entries.is_empty());
                    if confirmed_empty {
                        let _ = self.delete(&dst_norm, &[staging_name]).await;
                        return Err(err);
                    }
                    return Err(CoreError::Io(format!(
                        "{err} (staging directory '{staging_dir}' was preserved because its state could not be confirmed empty)"
                    )));
                }
                let mut rollback_ok = true;
                if renamed_in_staging {
                    let staged_renamed = join_virtual_path(&staging_dir, dst_name);
                    if self.rename(&staged_renamed, src_name).await.is_err() {
                        rollback_ok = false;
                    }
                }
                if rollback_ok
                    && self
                        .move_items(&staging_dir, &src_norm, &[src_name.to_string()])
                        .await
                        .is_err()
                {
                    rollback_ok = false;
                }
                if rollback_ok {
                    let _ = self.delete(&dst_norm, &[staging_name]).await;
                    Err(err)
                } else {
                    Err(CoreError::Io(format!(
                        "{err} (source file was preserved in staging directory '{staging_dir}' to prevent data loss)"
                    )))
                }
            }
        }
    }

    pub(super) async fn query_storage_space(
        &self,
        path: &str,
    ) -> CoreResult<Option<StorageSpaceInfo>> {
        if self.anonymous() {
            return Ok(None);
        }
        {
            let guard = self.token.read().await;
            if guard.needs_2fa && self.totp_secret.is_none() {
                return Ok(None);
            }
        }
        let target = normalize_virtual_path(path);
        let remote = self.remote_path(&target);

        let get_body = serde_json::json!({
            "path": remote,
            "password": "",
        });
        if let Ok(data) = self
            .post::<FsGetData>("/api/fs/get", get_body, &target)
            .await
        {
            if let Some(space) = data.mount_details.and_then(mount_details_to_space) {
                return Ok(Some(space));
            }
        }

        let list_body = serde_json::json!({
            "path": remote,
            "password": "",
            "page": 1,
            "per_page": 0,
            "refresh": false,
        });
        let Ok(list_data) = self
            .post::<FsListData>("/api/fs/list", list_body, &target)
            .await
        else {
            return Ok(None);
        };
        let items = list_data.content.unwrap_or_default();
        let mut seen_volumes = std::collections::HashSet::<(i64, i64)>::new();
        let mut total_bytes: i64 = 0;
        let mut used_bytes: i64 = 0;
        let mut free_bytes: i64 = 0;
        let mut mount_count: i32 = 0;
        for item in items {
            let Some(details) = item.mount_details else {
                continue;
            };
            let Some(space) = mount_details_to_space(details) else {
                continue;
            };
            if !seen_volumes.insert((space.total_bytes, space.free_bytes)) {
                continue;
            }
            total_bytes = total_bytes.saturating_add(space.total_bytes);
            used_bytes = used_bytes.saturating_add(space.used_bytes);
            free_bytes = free_bytes.saturating_add(space.free_bytes);
            mount_count += 1;
        }
        if mount_count == 0 || total_bytes <= 0 {
            return Ok(None);
        }
        Ok(Some(StorageSpaceInfo {
            total_bytes,
            used_bytes,
            free_bytes,
            is_aggregated: mount_count > 1,
            mount_count,
        }))
    }

    pub(super) async fn search_files(
        &self,
        parent: &str,
        keyword: &str,
        page: i32,
        per_page: i32,
    ) -> CoreResult<DirPage> {
        let remote = self.remote_path(parent);
        let body = serde_json::json!({
            "parent": remote,
            "keywords": keyword,
            "scope": 0,
            "page": page.max(1),
            "per_page": per_page.max(1),
            "password": "",
        });
        let data: FsSearchData = self.post("/api/fs/search", body, parent).await?;
        let user_base = self.user_base_path().await;
        let items = data.content.unwrap_or_default();
        let entries: Vec<FileEntry> = items
            .iter()
            .map(|item| {
                let normalized_parent = normalize_virtual_path(&item.parent);
                let scoped_parent = strip_prefix_boundary(&normalized_parent, &user_base);
                let parent_virtual = self.virtual_path(&scoped_parent);
                let path = join_virtual_path(&parent_virtual, &item.name);
                FileEntry {
                    name: item.name.clone(),
                    path,
                    is_dir: item.is_dir,
                    size: item.size,
                    modified_at: 0,
                    file_type: infer_file_type(&item.name, item.is_dir),
                    thumb_url: None,
                    etag: None,
                    sign: None,
                }
            })
            .collect();
        let total = if data.total > 0 {
            data.total
        } else {
            i64::try_from(entries.len()).unwrap_or(i64::MAX)
        };
        let has_more = per_page > 0 && i64::from(page.max(1)) * i64::from(per_page) < total;
        Ok(DirPage {
            path: normalize_virtual_path(parent),
            entries,
            total,
            page: page.max(1),
            per_page,
            has_more,
            from_cache: false,
        })
    }

    pub(super) async fn upload_stream_impl(
        &self,
        remote_path: &str,
        body: reqwest::Body,
        content_length: u64,
    ) -> CoreResult<()> {
        let (token, token_epoch) = self.ensure_token().await?;
        let remote = self.remote_path(remote_path);
        const FILE_PATH_ENCODE_SET: &percent_encoding::AsciiSet = &percent_encoding::CONTROLS
            .add(b' ')
            .add(b'"')
            .add(b'#')
            .add(b'%')
            .add(b'<')
            .add(b'>')
            .add(b'?')
            .add(b'`')
            .add(b'{')
            .add(b'}')
            .add(b'+');
        let encoded_path =
            percent_encoding::utf8_percent_encode(&remote, FILE_PATH_ENCODE_SET).to_string();
        let mut req = self
            .http
            .put(self.endpoint("/api/fs/put"))
            .header("File-Path", encoded_path)
            .header("As-Task", "false")
            .header(reqwest::header::CONTENT_LENGTH, content_length)
            .header(reqwest::header::CONTENT_TYPE, "application/octet-stream")
            .body(body);
        if let Some(token) = token {
            req = req.header(reqwest::header::AUTHORIZATION, token);
        }
        let resp = req.send().await?;
        let status = resp.status().as_u16();
        if status == 401 {
            let mut guard = self.token.write().await;
            if guard.epoch == token_epoch {
                guard.token = None;
            }
            return Err(CoreError::Auth(
                "OpenList upload session expired (HTTP 401)".to_string(),
            ));
        }
        if status == 429 {
            return Err(CoreError::RateLimited {
                retry_after_secs: parse_retry_after(&resp),
            });
        }
        if status == 413 {
            return Err(CoreError::Upstream {
                status: 413,
                message: "upload rejected (413 Payload Too Large — check Nginx client_max_body_size or Cloudflare 100MB limit)".to_string(),
            });
        }
        if status == 524 {
            return Err(CoreError::Upstream {
                status: 524,
                message: "upload timed out at reverse proxy (524 Cloudflare proxy timeout)"
                    .to_string(),
            });
        }
        if !(200..300).contains(&status) {
            return Err(CoreError::Upstream {
                status,
                message: format!("OpenList upload failed with HTTP {status}"),
            });
        }
        let parsed: ApiResp<serde_json::Value> = decode_api_response(resp, remote_path).await?;
        if parsed.code == 200 {
            return Ok(());
        }
        if parsed.code == 401 {
            let mut guard = self.token.write().await;
            if guard.epoch == token_epoch {
                guard.token = None;
            }
        }
        Err(map_code(parsed.code, &parsed.message, remote_path))
    }
}
