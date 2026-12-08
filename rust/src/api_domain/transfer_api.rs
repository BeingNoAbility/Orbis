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
    require_id(&src_server_id, "src_server_id")?;
    require_id(&dst_server_id, "dst_server_id")?;
    if names.is_empty() {
        return Ok(Vec::new());
    }
    let core = core()?;
    let src_norm = normalize_virtual_path(&src_dir);
    let dst_norm = normalize_virtual_path(&dst_dir);

    // 1. Same-site (including Local <-> Local): native copy/move.
    if src_server_id == dst_server_id {
        let provider = core.provider_for(&src_server_id).await?;
        if is_move {
            if src_norm == dst_norm {
                return Ok(Vec::new());
            }
            provider.move_items(&src_norm, &dst_norm, &names).await?;
            if src_server_id != LOCAL_SERVER_ID {
                let sid = src_server_id.clone();
                let s = src_norm.clone();
                let d = dst_norm.clone();
                let _ = core
                    .db
                    .run_blocking(move |db| {
                        let _ = db.invalidate_dir_cache(&sid, Some(&s));
                        let _ = db.invalidate_dir_cache(&sid, Some(&d));
                        Ok(())
                    })
                    .await;
            }
        } else {
            provider.copy_items(&src_norm, &dst_norm, &names).await?;
            if src_server_id != LOCAL_SERVER_ID {
                let sid = src_server_id.clone();
                let d = dst_norm.clone();
                let _ = core
                    .db
                    .run_blocking(move |db| db.invalidate_dir_cache(&sid, Some(&d)))
                    .await;
            }
        }
        let updated_at = now_ms();
        core.notify_dir_updated(DirUpdatedEvent {
            server_id: dst_server_id,
            path: dst_norm,
            total: -1,
            updated_at,
        });
        return Ok(Vec::new());
    }

    let src_provider = core.provider_for(&src_server_id).await?;
    let dst_provider = core.provider_for(&dst_server_id).await?;
    let mut file_pairs: Vec<(String, String)> = Vec::new();
    let mut stack: Vec<(String, String, Option<bool>)> = names
        .iter()
        .map(|n| {
            (
                join_virtual_path(&src_norm, n),
                join_virtual_path(&dst_norm, n),
                None,
            )
        })
        .collect();

    while let Some((cur_src, cur_dst, known_is_dir)) = stack.pop() {
        let is_dir = match known_is_dir {
            Some(flag) => flag,
            None => src_provider.stat(&cur_src, None).await?.is_dir,
        };
        if is_dir {
            let _ = dst_provider.mkdir(&cur_dst).await;
            let mut page = 1;
            loop {
                let listing = src_provider
                    .list_dir(&cur_src, page, 200, false, None)
                    .await?;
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
        return Ok(tasks);
    }

    // 3. Local -> Remote: zero-copy streaming uploads.
    if src_server_id == LOCAL_SERVER_ID && dst_server_id != LOCAL_SERVER_ID {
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
        return Ok(tasks);
    }

    // 4. Remote A -> Remote B: zero-disk streaming cross-site relay.
    let sid = src_server_id.clone();
    let did = dst_server_id.clone();
    let (src_cfg, dst_cfg) = core
        .db
        .run_blocking(move |db| Ok((db.get_server(&sid)?, db.get_server(&did)?)))
        .await?;
    let src_cfg = src_cfg.ok_or_else(|| CoreError::NotFound(format!("server {src_server_id}")))?;
    let dst_cfg = dst_cfg.ok_or_else(|| CoreError::NotFound(format!("server {dst_server_id}")))?;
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
    Ok(tasks)
}
