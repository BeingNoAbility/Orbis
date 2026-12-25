//! Download, streaming upload, cross-site relay, conflict probing, and queue operations.

mod conflicts;
mod orchestrator;

use crate::api_domain::{core, require_id};
use crate::error::{CoreError, CoreResult};
use crate::models::{validate_virtual_path, ResolvedTransferItem, TransferTask, LOCAL_SERVER_ID};
use crate::storage::local::validate_local_virtual_path;

pub(crate) use conflicts::probe_transfer_conflicts;
pub(crate) use orchestrator::transfer_items_resolved;

pub(super) fn normalize_transfer_dir(server_id: &str, raw_dir: &str) -> CoreResult<String> {
    if server_id == LOCAL_SERVER_ID {
        validate_local_virtual_path(raw_dir)
    } else {
        validate_virtual_path(raw_dir)
    }
}

pub(crate) async fn enqueue_download(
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
    let norm_remote = validate_virtual_path(&remote_path)?;
    let core = core()?;
    let sid = server_id.clone();
    let config = core
        .db
        .run_blocking(move |db| db.get_server(&sid))
        .await?
        .ok_or_else(|| CoreError::NotFound(format!("server {server_id}")))?;
    let provider = core.provider_for(&server_id).await?;
    core.transfers
        .enqueue_download(&core.runtime, &config, provider, norm_remote, local_path)
}

pub(crate) async fn enqueue_upload(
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
    let norm_remote = validate_virtual_path(&remote_path)?;
    let core = core()?;
    let sid = server_id.clone();
    let config = core
        .db
        .run_blocking(move |db| db.get_server(&sid))
        .await?
        .ok_or_else(|| CoreError::NotFound(format!("server {server_id}")))?;
    let provider = core.provider_for(&server_id).await?;
    core.transfers
        .enqueue_upload(&core.runtime, &config, provider, local_path, norm_remote)
}

pub(crate) async fn resume_transfer(task_id: String) -> CoreResult<TransferTask> {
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

pub(crate) async fn list_transfers() -> CoreResult<Vec<TransferTask>> {
    let core = core()?;
    core.db.run_blocking(|db| db.list_transfer_tasks()).await
}

pub(crate) async fn transfer_items(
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
