//! Unified 4-way transfer orchestrator (same-site, download, upload, cross-site relay)
//! with bounded recursion depth (`MAX_RECURSION_DEPTH = 64`) and symlink-cycle protection.

use std::collections::HashSet;
use std::sync::Arc;

use super::normalize_transfer_dir;
use crate::api_domain::{core, require_id};
use crate::error::{CoreError, CoreResult};
use crate::models::{
    file_name_of, join_virtual_path, parent_virtual_path, validate_entry_name, DirUpdatedEvent,
    ResolvedTransferItem, TransferStatus, TransferTask, LOCAL_SERVER_ID,
};
use crate::transfer::context::RelayParams;
use crate::transfer::manager::now_ms;

/// Maximum nested directory depth walked during cross-storage transfers.
const MAX_RECURSION_DEPTH: usize = 64;

/// Resolves a canonical cycle-detection key for a source directory.
async fn dir_visit_key(src_server_id: &str, cur_src: &str) -> String {
    if src_server_id == LOCAL_SERVER_ID {
        let fs_path = crate::storage::local::local_virtual_to_fs_path(cur_src);
        let fallback = cur_src.to_string();
        tokio::task::spawn_blocking(move || {
            std::fs::canonicalize(&fs_path)
                .map(|p| p.to_string_lossy().into_owned())
                .unwrap_or(fallback)
        })
        .await
        .unwrap_or_else(|_| cur_src.to_string())
    } else {
        cur_src.to_string()
    }
}

/// Executes a unified 4-way copy / move with per-item conflict resolutions
/// (`src_name`, target `dst_name`, and `overwrite` flag).
pub(crate) async fn transfer_items_resolved(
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
        validate_entry_name(&item.src_name)?;
        validate_entry_name(&item.dst_name)?;
    }
    let core = core()?;
    let src_norm = normalize_transfer_dir(&src_server_id, &src_dir)?;
    let dst_norm = normalize_transfer_dir(&dst_server_id, &dst_dir)?;

    // 1. Same-site (including Local <-> Local): native conflict-aware copy/move.
    if src_server_id == dst_server_id {
        return execute_same_site_transfer(
            &core,
            src_server_id,
            src_norm,
            dst_norm,
            items,
            is_move,
        )
        .await;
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
    let mut stack: Vec<(String, String, Option<bool>, usize)> = Vec::with_capacity(items.len());
    let mut visited_dirs: HashSet<String> = HashSet::new();

    // Validate top-level conflicts and walk the source tree before mutating destination.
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
        stack.push((cur_src, cur_dst, Some(src_is_dir), 0));
    }

    while let Some((cur_src, cur_dst, known_is_dir, depth)) = stack.pop() {
        if depth > MAX_RECURSION_DEPTH {
            return Err(CoreError::InvalidArgument(format!(
                "directory nesting exceeds maximum supported depth ({MAX_RECURSION_DEPTH})"
            )));
        }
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
            let visit_key = dir_visit_key(&src_server_id, &cur_src).await;
            if !visited_dirs.insert(visit_key) {
                // Skip cyclic symlink / repeated directory alias without looping forever.
                continue;
            }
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
                        depth.saturating_add(1),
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

    // Clear replaced destination folders and create all destination directories.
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
                RelayParams {
                    src_server: src_cfg.clone(),
                    dst_server: dst_cfg.clone(),
                    src_provider: Arc::clone(&src_provider),
                    dst_provider: Arc::clone(&dst_provider),
                    src_path: s_vpath,
                    dst_path: d_vpath,
                    move_source: is_move,
                },
            )?;
            tasks.push(t);
        }
    }

    // Clean up moved source directories (deepest-first) only after all child transfers complete.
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
        } else if let Some(rx) = cleanup_rx.take() {
            spawn_move_cleanup_watcher(
                Arc::clone(&core),
                Arc::clone(&src_provider),
                src_server_id,
                src_norm,
                source_dirs_to_cleanup,
                tasks.iter().map(|t| t.id.clone()).collect(),
                rx,
            );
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

async fn execute_same_site_transfer(
    core: &Arc<crate::state::AppCore>,
    server_id: String,
    src_norm: String,
    dst_norm: String,
    items: Vec<ResolvedTransferItem>,
    is_move: bool,
) -> CoreResult<Vec<TransferTask>> {
    let provider = core.provider_for(&server_id).await?;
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
        core.bump_dir_cache_generation(&server_id, &src_norm).await;
        core.invalidate_cover_misses_prefix(&server_id, &src_norm)
            .await;
        core.invalidate_archive_cache_prefix(&server_id, &src_norm)
            .await;
    }
    core.bump_dir_cache_generation(&server_id, &dst_norm).await;
    core.invalidate_cover_misses_prefix(&server_id, &dst_norm)
        .await;
    core.invalidate_archive_cache_prefix(&server_id, &dst_norm)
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
    let sid_m = server_id.clone();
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
        server_id: server_id.clone(),
        path: dst_norm.clone(),
        total: -1,
        updated_at,
    });
    if is_move && src_norm != dst_norm {
        core.notify_dir_updated(DirUpdatedEvent {
            server_id,
            path: src_norm,
            total: -1,
            updated_at,
        });
    }
    Ok(Vec::new())
}

fn spawn_move_cleanup_watcher(
    core_bg: Arc<crate::state::AppCore>,
    src_prov_bg: Arc<dyn crate::storage::provider::StorageProvider>,
    src_sid_bg: String,
    src_norm_bg: String,
    source_dirs_to_cleanup: Vec<String>,
    pending_ids: HashSet<String>,
    mut rx: tokio::sync::broadcast::Receiver<crate::models::TransferProgressEvent>,
) {
    let runtime = core_bg.runtime.clone();
    runtime.spawn(async move {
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
