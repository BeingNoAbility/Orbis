//! Download, streaming upload, cross-site relay, and transfer queue operations.

use std::sync::Arc;

use crate::api_domain::{core, require_id};
use crate::error::{CoreError, CoreResult};
use crate::models::*;
use crate::transfer::manager::now_ms;

pub async fn enqueue_download(
    server_id: String,
    remote_path: String,
    local_path: String,
) -> CoreResult<TransferTask> {
    require_id(&server_id, "server_id")?;
    if local_path.trim().is_empty() {
        return Err(CoreError::InvalidArgument(
            "local_path must not be empty".into(),
        ));
    }
    let core = core()?;
    let sid = server_id.clone();
    let config = core
        .db
        .run_blocking(move |db| db.get_server(&sid))
        .await?
        .ok_or_else(|| CoreError::NotFound(format!("server {server_id}")))?;
    let provider = core.provider_for(&server_id).await?;
    core.transfers.enqueue_download(
        &core.runtime,
        &config,
        provider,
        normalize_virtual_path(&remote_path),
        local_path,
    )
}

pub async fn enqueue_upload(
    server_id: String,
    local_path: String,
    remote_path: String,
) -> CoreResult<TransferTask> {
    require_id(&server_id, "server_id")?;
    if local_path.trim().is_empty() {
        return Err(CoreError::InvalidArgument(
            "local_path must not be empty".into(),
        ));
    }
    let core = core()?;
    let sid = server_id.clone();
    let config = core
        .db
        .run_blocking(move |db| db.get_server(&sid))
        .await?
        .ok_or_else(|| CoreError::NotFound(format!("server {server_id}")))?;
    let provider = core.provider_for(&server_id).await?;
    core.transfers.enqueue_upload(
        &core.runtime,
        &config,
        provider,
        local_path,
        normalize_virtual_path(&remote_path),
    )
}

pub async fn resume_transfer(task_id: String) -> CoreResult<TransferTask> {
    require_id(&task_id, "task_id")?;
    let core = core()?;
    let tid = task_id.clone();
    let task = core
        .db
        .run_blocking(move |db| db.get_transfer_task(&tid))
        .await?
        .ok_or_else(|| CoreError::NotFound(format!("transfer task {task_id}")))?;
    let sid = task.server_id.clone();
    let config = core
        .db
        .run_blocking(move |db| db.get_server(&sid))
        .await?
        .ok_or_else(|| CoreError::NotFound(format!("server {}", task.server_id)))?;
    let provider = core.provider_for(&task.server_id).await?;
    core.transfers
        .resume_task(&core.runtime, &config, provider, &task_id)
}

pub async fn list_transfers() -> CoreResult<Vec<TransferTask>> {
    let core = core()?;
    core.db.run_blocking(|db| db.list_transfer_tasks()).await
}

pub async fn transfer_items(
    src_server_id: String,
    src_dir: String,
    dst_server_id: String,
    dst_dir: String,
    names: Vec<String>,
    is_move: bool,
) -> CoreResult<Vec<TransferTask>> {
    let items: Vec<ResolvedTransferItem> = names
        .into_iter()
        .map(|name| ResolvedTransferItem {
            dst_name: name.clone(),
            src_name: name,
            overwrite: false,
        })
        .collect();
    transfer_items_resolved(
        src_server_id,
        src_dir,
        dst_server_id,
        dst_dir,
        items,
        is_move,
    )
    .await
}

fn normalize_transfer_dir(server_id: &str, raw_dir: &str) -> String {
    if server_id == LOCAL_SERVER_ID {
        crate::storage::local::normalize_local_virtual_path(raw_dir)
    } else {
        normalize_virtual_path(raw_dir)
    }
}

/// Probes destination collisions before executing a copy, move, paste,
/// split-pane transfer, or upload. Returns metadata for every colliding item
/// together with a guaranteed-unused `suggested_rename` for "Keep both".
pub async fn probe_transfer_conflicts(
    src_server_id: String,
    src_dir: String,
    dst_server_id: String,
    dst_dir: String,
    names: Vec<String>,
) -> CoreResult<Vec<TransferConflictInfo>> {
    require_id(&src_server_id, "src_server_id")?;
    require_id(&dst_server_id, "dst_server_id")?;
    if names.is_empty() {
        return Ok(Vec::new());
    }
    let core = core()?;
    let src_norm = normalize_transfer_dir(&src_server_id, &src_dir);
    let dst_norm = normalize_transfer_dir(&dst_server_id, &dst_dir);
    let is_same_location = src_server_id == dst_server_id && src_norm == dst_norm;
    let src_provider = core.provider_for(&src_server_id).await?;
    let dst_provider = core.provider_for(&dst_server_id).await?;

    let src_pwd = if src_server_id == LOCAL_SERVER_ID {
        None
    } else {
        let sid = src_server_id.clone();
        let sn = src_norm.clone();
        core.db
            .run_blocking(move |db| db.get_folder_password_for_path(&sid, &sn))
            .await
            .ok()
            .flatten()
    };
    let dst_pwd = if dst_server_id == LOCAL_SERVER_ID {
        None
    } else {
        let did = dst_server_id.clone();
        let dn = dst_norm.clone();
        core.db
            .run_blocking(move |db| db.get_folder_password_for_path(&did, &dn))
            .await
            .ok()
            .flatten()
    };

    // Fast path for Local destination: direct `symlink_metadata` per name is O(k)
    // even inside huge directories and automatically follows OS case-sensitivity.
    if dst_server_id == LOCAL_SERVER_ID {
        let dst_norm_c = dst_norm.clone();
        let names_c = names.clone();
        let local_hits: Vec<(String, bool, i64, i64, String)> =
            tokio::task::spawn_blocking(move || {
                let dst_dir_fs = crate::storage::local::local_virtual_to_fs_path(&dst_norm_c);
                let case_insensitive = cfg!(any(windows, target_os = "macos", target_os = "ios"))
                    || (cfg!(target_os = "android") && dst_norm_c.starts_with("/storage/"));
                let key_of = |n: &str| {
                    if case_insensitive {
                        n.to_lowercase()
                    } else {
                        n.to_string()
                    }
                };
                let mut reserved = std::collections::HashSet::<String>::new();
                for n in &names_c {
                    reserved.insert(key_of(n));
                }
                let mut hits = Vec::new();
                for name in names_c {
                    let dst_path = dst_dir_fs.join(&name);
                    let Ok(meta) = std::fs::symlink_metadata(&dst_path) else {
                        continue;
                    };
                    let dst_is_dir = meta.is_dir();
                    let dst_size = if dst_is_dir { 0 } else { meta.len() as i64 };
                    let dst_modified_at = meta
                        .modified()
                        .ok()
                        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
                        .map(|d| d.as_secs() as i64)
                        .unwrap_or(0);
                    let suggested = suggest_unique_name(&name, dst_is_dir, |cand| {
                        reserved.contains(&key_of(cand))
                            || std::fs::symlink_metadata(dst_dir_fs.join(cand)).is_ok()
                    });
                    reserved.insert(key_of(&suggested));
                    hits.push((name, dst_is_dir, dst_size, dst_modified_at, suggested));
                }
                hits
            })
            .await
            .map_err(|e| CoreError::Io(format!("probe local conflicts failed: {e}")))?;

        let mut out = Vec::with_capacity(local_hits.len());
        for (name, dst_is_dir, dst_size, dst_modified_at, suggested_rename) in local_hits {
            let src_entry = src_provider
                .stat(&join_virtual_path(&src_norm, &name), src_pwd.as_deref())
                .await
                .ok();
            let (src_is_dir, src_size, src_modified_at) = match src_entry {
                Some(e) => (e.is_dir, e.size, e.modified_at),
                None => (dst_is_dir, 0, 0),
            };
            out.push(TransferConflictInfo {
                name,
                is_same_location,
                src_is_dir,
                src_size,
                src_modified_at,
                dst_is_dir,
                dst_size,
                dst_modified_at,
                suggested_rename,
            });
        }
        return Ok(out);
    }

    // Remote destination (WebDAV / OpenList): fetch one directory listing to build
    // an existing-name set for both collision detection and unique rename generation.
    let mut existing = std::collections::HashMap::<String, FileEntry>::new();
    let mut listing_complete = false;
    if let Ok(page) = dst_provider
        .list_dir(&dst_norm, 1, 500, true, dst_pwd.as_deref())
        .await
    {
        listing_complete = !page.has_more;
        for entry in page.entries {
            existing.insert(entry.name.clone(), entry);
        }
    }

    let mut reserved: std::collections::HashSet<String> = existing.keys().cloned().collect();
    for n in &names {
        reserved.insert(n.clone());
    }

    let mut out = Vec::new();
    for name in names {
        let dst_entry = match existing.get(&name).cloned() {
            Some(entry) => Some(entry),
            None if !listing_complete => dst_provider
                .stat(&join_virtual_path(&dst_norm, &name), dst_pwd.as_deref())
                .await
                .ok(),
            None => None,
        };
        let Some(dst) = dst_entry else {
            continue;
        };
        let src_entry = src_provider
            .stat(&join_virtual_path(&src_norm, &name), src_pwd.as_deref())
            .await
            .ok();
        let (src_is_dir, src_size, src_modified_at) = match src_entry {
            Some(e) => (e.is_dir, e.size, e.modified_at),
            None => (dst.is_dir, 0, 0),
        };
        let mut suggested = suggest_unique_name(&name, src_is_dir, |cand| reserved.contains(cand));
        if !listing_complete {
            // Destination has >500 entries: verify the candidate rename via `stat` so we
            // never suggest a name that already exists past page 1.
            let mut probes = 0usize;
            while probes < 64
                && dst_provider
                    .stat(
                        &join_virtual_path(&dst_norm, &suggested),
                        dst_pwd.as_deref(),
                    )
                    .await
                    .is_ok()
            {
                reserved.insert(suggested.clone());
                suggested = suggest_unique_name(&name, src_is_dir, |cand| reserved.contains(cand));
                probes += 1;
            }
        }
        reserved.insert(suggested.clone());
        out.push(TransferConflictInfo {
            name,
            is_same_location,
            src_is_dir,
            src_size,
            src_modified_at,
            dst_is_dir: dst.is_dir,
            dst_size: dst.size,
            dst_modified_at: dst.modified_at,
            suggested_rename: suggested,
        });
    }
    Ok(out)
}

/// Executes a unified 4-way copy / move with per-item conflict resolutions
/// (`src_name`, target `dst_name`, and `overwrite` flag).
pub async fn transfer_items_resolved(
    src_server_id: String,
    src_dir: String,
    dst_server_id: String,
    dst_dir: String,
    items: Vec<ResolvedTransferItem>,
    is_move: bool,
) -> CoreResult<Vec<TransferTask>> {
    require_id(&src_server_id, "src_server_id")?;
    require_id(&dst_server_id, "dst_server_id")?;
    if items.is_empty() {
        return Ok(Vec::new());
    }
    for item in &items {
        crate::storage::local::validate_entry_name(&item.src_name)?;
        crate::storage::local::validate_entry_name(&item.dst_name)?;
    }
    let core = core()?;
    let src_norm = normalize_transfer_dir(&src_server_id, &src_dir);
    let dst_norm = normalize_transfer_dir(&dst_server_id, &dst_dir);

    // 1. Same-site (including Local <-> Local): native conflict-aware copy/move.
    if src_server_id == dst_server_id {
        let provider = core.provider_for(&src_server_id).await?;
        let all_plain_same_name = items
            .iter()
            .all(|it| !it.overwrite && it.src_name == it.dst_name);
        if all_plain_same_name {
            let names: Vec<String> = items.iter().map(|it| it.src_name.clone()).collect();
            if is_move {
                if src_norm == dst_norm {
                    return Ok(Vec::new());
                }
                provider.move_items(&src_norm, &dst_norm, &names).await?;
            } else {
                provider.copy_items(&src_norm, &dst_norm, &names).await?;
            }
        } else {
            for item in &items {
                if is_move {
                    if src_norm == dst_norm && item.src_name == item.dst_name {
                        continue;
                    }
                    provider
                        .move_item_resolved(
                            &src_norm,
                            &dst_norm,
                            &item.src_name,
                            &item.dst_name,
                            item.overwrite,
                        )
                        .await?;
                } else {
                    provider
                        .copy_item_resolved(
                            &src_norm,
                            &dst_norm,
                            &item.src_name,
                            &item.dst_name,
                            item.overwrite,
                        )
                        .await?;
                }
            }
        }
        if is_move {
            core.bump_dir_cache_generation(&src_server_id, &src_norm)
                .await;
            core.invalidate_cover_misses_prefix(&src_server_id, &src_norm)
                .await;
            core.invalidate_archive_cache_prefix(&src_server_id, &src_norm)
                .await;
        }
        core.bump_dir_cache_generation(&dst_server_id, &dst_norm)
            .await;
        core.invalidate_cover_misses_prefix(&dst_server_id, &dst_norm)
            .await;
        core.invalidate_archive_cache_prefix(&dst_server_id, &dst_norm)
            .await;
        let move_pairs: Vec<(String, String)> = if is_move {
            items
                .iter()
                .map(|it| {
                    (
                        join_virtual_path(&src_norm, &it.src_name),
                        join_virtual_path(&dst_norm, &it.dst_name),
                    )
                })
                .collect()
        } else {
            Vec::new()
        };
        let sid_m = src_server_id.clone();
        let s = src_norm.clone();
        let d = dst_norm.clone();
        let affected_subtrees: Vec<String> = items
            .iter()
            .flat_map(|it| {
                let mut paths = vec![join_virtual_path(&d, &it.dst_name)];
                if is_move {
                    paths.push(join_virtual_path(&s, &it.src_name));
                }
                paths
            })
            .collect();
        let _ = core
            .db
            .run_blocking(move |db| {
                if is_move {
                    for (old_p, new_p) in &move_pairs {
                        let _ = db.migrate_playback_progress_subtree(&sid_m, old_p, new_p);
                    }
                }
                if sid_m != LOCAL_SERVER_ID {
                    if is_move {
                        let _ = db.invalidate_dir_cache(&sid_m, Some(&s));
                    }
                    let _ = db.invalidate_dir_cache(&sid_m, Some(&d));
                    for sub in &affected_subtrees {
                        let _ = db.invalidate_dir_cache_subtree(&sid_m, sub);
                    }
                }
                Ok(())
            })
            .await;
        let updated_at = now_ms();
        core.notify_dir_updated(DirUpdatedEvent {
            server_id: dst_server_id.clone(),
            path: dst_norm.clone(),
            total: -1,
            updated_at,
        });
        if is_move && src_norm != dst_norm {
            core.notify_dir_updated(DirUpdatedEvent {
                server_id: src_server_id,
                path: src_norm,
                total: -1,
                updated_at,
            });
        }
        return Ok(Vec::new());
    }

    let src_provider = core.provider_for(&src_server_id).await?;
    let dst_provider = core.provider_for(&dst_server_id).await?;
    let src_pwd = if src_server_id == LOCAL_SERVER_ID {
        None
    } else {
        let sid = src_server_id.clone();
        let sn = src_norm.clone();
        core.db
            .run_blocking(move |db| db.get_folder_password_for_path(&sid, &sn))
            .await
            .ok()
            .flatten()
    };
    let dst_pwd = if dst_server_id == LOCAL_SERVER_ID {
        None
    } else {
        let did = dst_server_id.clone();
        let dn = dst_norm.clone();
        core.db
            .run_blocking(move |db| db.get_folder_password_for_path(&did, &dn))
            .await
            .ok()
            .flatten()
    };

    let mut file_pairs: Vec<(String, String)> = Vec::new();
    let mut dirs_to_create: Vec<String> = Vec::new();
    let mut source_dirs_to_cleanup: Vec<String> = Vec::new();
    let mut deferred_dst_deletes: Vec<String> = Vec::new();
    let mut stack: Vec<(String, String, Option<bool>)> = Vec::with_capacity(items.len());

    // Phase 1: Validate every top-level item, enforce `overwrite == false` conflicts,
    // and walk the full source tree BEFORE mutating destination (never delete dst
    // before verifying source can be listed!).
    for item in items {
        let cur_src = join_virtual_path(&src_norm, &item.src_name);
        let cur_dst = join_virtual_path(&dst_norm, &item.dst_name);
        let src_is_dir = src_provider
            .stat(&cur_src, src_pwd.as_deref())
            .await?
            .is_dir;
        let dst_stat = dst_provider.stat(&cur_dst, dst_pwd.as_deref()).await.ok();
        if let Some(dst_entry) = dst_stat {
            if !item.overwrite {
                return Err(CoreError::Conflict(format!(
                    "file [{}] exists",
                    item.dst_name
                )));
            }
            if src_is_dir || dst_entry.is_dir {
                deferred_dst_deletes.push(item.dst_name.clone());
            }
        }
        stack.push((cur_src, cur_dst, Some(src_is_dir)));
    }

    while let Some((cur_src, cur_dst, known_is_dir)) = stack.pop() {
        let is_dir = match known_is_dir {
            Some(flag) => flag,
            None => {
                let pwd = if src_server_id == LOCAL_SERVER_ID {
                    None
                } else {
                    let sid = src_server_id.clone();
                    let p = cur_src.clone();
                    core.db
                        .run_blocking(move |db| db.get_folder_password_for_path(&sid, &p))
                        .await
                        .ok()
                        .flatten()
                        .or_else(|| src_pwd.clone())
                };
                src_provider.stat(&cur_src, pwd.as_deref()).await?.is_dir
            }
        };
        if is_dir {
            dirs_to_create.push(cur_dst.clone());
            if is_move {
                source_dirs_to_cleanup.push(cur_src.clone());
            }
            let dir_pwd = if src_server_id == LOCAL_SERVER_ID {
                None
            } else {
                let sid = src_server_id.clone();
                let p = cur_src.clone();
                core.db
                    .run_blocking(move |db| db.get_folder_password_for_path(&sid, &p))
                    .await
                    .ok()
                    .flatten()
                    .or_else(|| src_pwd.clone())
            };
            let mut page = 1;
            loop {
                let listing = src_provider
                    .list_dir(&cur_src, page, 200, false, dir_pwd.as_deref())
                    .await?;
                if listing.entries.is_empty() {
                    break;
                }
                for child in listing.entries {
                    stack.push((
                        child.path,
                        join_virtual_path(&cur_dst, &child.name),
                        Some(child.is_dir),
                    ));
                }
                if !listing.has_more {
                    break;
                }
                page += 1;
            }
        } else {
            file_pairs.push((cur_src, cur_dst));
        }
    }

    // Phase 2: Now that source traversal succeeded completely, clear any replaced
    // destination folders and create all target directories (propagating real errors).
    for old_dst_name in &deferred_dst_deletes {
        dst_provider
            .delete(&dst_norm, std::slice::from_ref(old_dst_name))
            .await?;
    }
    for dir_to_make in &dirs_to_create {
        match dst_provider.mkdir(dir_to_make).await {
            Ok(()) | Err(CoreError::Conflict(_)) => {}
            Err(err) => return Err(err),
        }
    }
    if !dirs_to_create.is_empty() {
        core.bump_dir_cache_generation(&dst_server_id, &dst_norm)
            .await;
        if dst_server_id != LOCAL_SERVER_ID {
            let did = dst_server_id.clone();
            let dn = dst_norm.clone();
            let _ = core
                .db
                .run_blocking(move |db| db.invalidate_dir_cache(&did, Some(&dn)))
                .await;
        }
    }

    // Subscribe BEFORE enqueueing tasks so fast completions are never missed when
    // coordinating cross-site Cut+Paste source directory cleanup.
    let mut cleanup_rx = if is_move && !source_dirs_to_cleanup.is_empty() && !file_pairs.is_empty()
    {
        Some(core.transfers.subscribe())
    } else {
        None
    };

    let mut tasks = Vec::with_capacity(file_pairs.len());

    // 2. Remote -> Local: concurrent downloads.
    if src_server_id != LOCAL_SERVER_ID && dst_server_id == LOCAL_SERVER_ID {
        let sid = src_server_id.clone();
        let src_cfg = core
            .db
            .run_blocking(move |db| db.get_server(&sid))
            .await?
            .ok_or_else(|| CoreError::NotFound(format!("server {src_server_id}")))?;
        for (s_vpath, d_vpath) in file_pairs {
            let local_os = crate::storage::local::local_virtual_to_fs_path(&d_vpath)
                .to_string_lossy()
                .to_string();
            let t = core.transfers.enqueue_download_with_options(
                &core.runtime,
                &src_cfg,
                Arc::clone(&src_provider),
                s_vpath,
                local_os,
                is_move,
            )?;
            tasks.push(t);
        }
    } else if src_server_id == LOCAL_SERVER_ID && dst_server_id != LOCAL_SERVER_ID {
        // 3. Local -> Remote: zero-copy streaming uploads.
        let did = dst_server_id.clone();
        let dst_cfg = core
            .db
            .run_blocking(move |db| db.get_server(&did))
            .await?
            .ok_or_else(|| CoreError::NotFound(format!("server {dst_server_id}")))?;
        for (s_vpath, d_vpath) in file_pairs {
            let local_os = crate::storage::local::local_virtual_to_fs_path(&s_vpath)
                .to_string_lossy()
                .to_string();
            let t = core.transfers.enqueue_upload_with_options(
                &core.runtime,
                &dst_cfg,
                Arc::clone(&dst_provider),
                local_os,
                d_vpath,
                is_move,
            )?;
            tasks.push(t);
        }
    } else {
        // 4. Remote A -> Remote B: zero-disk streaming cross-site relay.
        let sid = src_server_id.clone();
        let did = dst_server_id.clone();
        let (src_cfg, dst_cfg) = core
            .db
            .run_blocking(move |db| Ok((db.get_server(&sid)?, db.get_server(&did)?)))
            .await?;
        let src_cfg =
            src_cfg.ok_or_else(|| CoreError::NotFound(format!("server {src_server_id}")))?;
        let dst_cfg =
            dst_cfg.ok_or_else(|| CoreError::NotFound(format!("server {dst_server_id}")))?;
        for (s_vpath, d_vpath) in file_pairs {
            let t = core.transfers.enqueue_relay(
                &core.runtime,
                &src_cfg,
                &dst_cfg,
                Arc::clone(&src_provider),
                Arc::clone(&dst_provider),
                s_vpath,
                d_vpath,
                is_move,
            )?;
            tasks.push(t);
        }
    }

    // Phase 3: Clean up moved source directories (deepest-first) ONLY after all child
    // transfers complete 100% (or immediately when moving an empty directory tree).
    if is_move && !source_dirs_to_cleanup.is_empty() {
        source_dirs_to_cleanup.sort_by_key(|p| std::cmp::Reverse(p.matches('/').count()));
        if tasks.is_empty() {
            for dir_path in &source_dirs_to_cleanup {
                let p = parent_virtual_path(dir_path);
                let n = file_name_of(dir_path);
                if n != "/" {
                    let _ = src_provider.delete(&p, &[n]).await;
                }
            }
            core.bump_dir_cache_generation(&src_server_id, &src_norm)
                .await;
            if src_server_id != LOCAL_SERVER_ID {
                let sid = src_server_id.clone();
                let sn = src_norm.clone();
                let _ = core
                    .db
                    .run_blocking(move |db| db.invalidate_dir_cache(&sid, Some(&sn)))
                    .await;
            }
            core.notify_dir_updated(DirUpdatedEvent {
                server_id: src_server_id.clone(),
                path: src_norm.clone(),
                total: -1,
                updated_at: now_ms(),
            });
        } else if let Some(mut rx) = cleanup_rx.take() {
            let pending_ids: std::collections::HashSet<String> =
                tasks.iter().map(|t| t.id.clone()).collect();
            let core_bg = Arc::clone(&core);
            let src_prov_bg = Arc::clone(&src_provider);
            let src_sid_bg = src_server_id.clone();
            let src_norm_bg = src_norm.clone();
            core.runtime.spawn(async move {
                let mut remaining = pending_ids;
                let mut any_failed = false;
                while !remaining.is_empty() {
                    match rx.recv().await {
                        Ok(ev) => {
                            if !remaining.contains(&ev.task_id) {
                                continue;
                            }
                            match ev.status {
                                TransferStatus::Completed => {
                                    remaining.remove(&ev.task_id);
                                }
                                TransferStatus::Failed | TransferStatus::Cancelled => {
                                    any_failed = true;
                                    break;
                                }
                                _ => {}
                            }
                        }
                        Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {
                            let ids: Vec<String> = remaining.iter().cloned().collect();
                            let db = Arc::clone(&core_bg.db);
                            if let Ok(statuses) = db
                                .run_blocking(move |db| {
                                    let mut out = Vec::with_capacity(ids.len());
                                    for id in ids {
                                        let st = db.get_transfer_task(&id)?.map(|t| t.status);
                                        out.push((id, st));
                                    }
                                    Ok(out)
                                })
                                .await
                            {
                                for (id, st) in statuses {
                                    match st {
                                        Some(TransferStatus::Completed) => {
                                            remaining.remove(&id);
                                        }
                                        Some(TransferStatus::Failed)
                                        | Some(TransferStatus::Cancelled)
                                        | None => {
                                            any_failed = true;
                                            break;
                                        }
                                        _ => {}
                                    }
                                }
                                if any_failed {
                                    break;
                                }
                            }
                        }
                        Err(tokio::sync::broadcast::error::RecvError::Closed) => {
                            any_failed = true;
                            break;
                        }
                    }
                }
                if !any_failed {
                    for dir_path in &source_dirs_to_cleanup {
                        // Only remove moved source directories once a fresh listing
                        // confirms they are empty, avoiding accidental deletion of
                        // newly added files or items whose per-file delete_source failed.
                        let dir_pwd = if src_sid_bg == LOCAL_SERVER_ID {
                            None
                        } else {
                            let sid = src_sid_bg.clone();
                            let dp = dir_path.clone();
                            core_bg
                                .db
                                .run_blocking(move |db| db.get_folder_password_for_path(&sid, &dp))
                                .await
                                .ok()
                                .flatten()
                        };
                        let is_empty = src_prov_bg
                            .list_dir(dir_path, 1, 1, true, dir_pwd.as_deref())
                            .await
                            .is_ok_and(|page| page.entries.is_empty());
                        if !is_empty {
                            continue;
                        }
                        let p = parent_virtual_path(dir_path);
                        let n = file_name_of(dir_path);
                        if n != "/" {
                            let _ = src_prov_bg.delete(&p, &[n]).await;
                        }
                    }
                    core_bg
                        .bump_dir_cache_generation(&src_sid_bg, &src_norm_bg)
                        .await;
                    if src_sid_bg != LOCAL_SERVER_ID {
                        let sid = src_sid_bg.clone();
                        let sn = src_norm_bg.clone();
                        let _ = core_bg
                            .db
                            .run_blocking(move |db| db.invalidate_dir_cache(&sid, Some(&sn)))
                            .await;
                    }
                    core_bg.notify_dir_updated(DirUpdatedEvent {
                        server_id: src_sid_bg,
                        path: src_norm_bg,
                        total: -1,
                        updated_at: now_ms(),
                    });
                }
            });
        }
    }

    if tasks.is_empty() && !dirs_to_create.is_empty() {
        core.notify_dir_updated(DirUpdatedEvent {
            server_id: dst_server_id,
            path: dst_norm,
            total: -1,
            updated_at: now_ms(),
        });
    }

    Ok(tasks)
}
