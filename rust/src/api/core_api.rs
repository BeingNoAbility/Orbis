//! Thin FFI facade of the Orbis core.
//!
//! Every fallible function returns `Result<T, CoreFfiError>` carrying a typed
//! [`crate::error::CoreErrorCode`], human-readable message, and optional HTTP
//! status / retry-after metadata. Domain logic lives in
//! `crate::api_domain::{server_api, fs_api, transfer_api, media_api}`.

use std::sync::Arc;

use crate::api_domain::{fs_api, media_api, server_api, transfer_api};
use crate::error::{CoreError, CoreFfiError, CoreResult};
use crate::frb_generated::StreamSink;
use crate::models::{
    AccountPermissions, ArchiveEntryInfo, CacheStats, Capabilities, DirPage, DirUpdatedEvent,
    ExternalLaunchTarget, FileEntry, LocalOpenListConfigPatch, LocalOpenListStartResult,
    LocalOpenListStatus, LocalRootEntry, OfflineDownloadTask, PairingSessionInfo, PlaybackProgress,
    ResolvedTransferItem, ServerConfig, ServerConnectionTestResult, ShareLinkInfo,
    StorageSpaceInfo, TransferConflictInfo, TransferProgressEvent, TransferTask,
};
use crate::state::AppCore;

fn ffi<T>(result: CoreResult<T>) -> Result<T, CoreFfiError> {
    result.map_err(CoreFfiError::from)
}

async fn ffi_async<T>(
    future: impl std::future::Future<Output = CoreResult<T>>,
) -> Result<T, CoreFfiError> {
    future.await.map_err(CoreFfiError::from)
}

fn core_or_ffi() -> Result<Arc<AppCore>, CoreFfiError> {
    AppCore::global().map_err(CoreFfiError::from)
}

fn require_id_ffi(value: &str, label: &str) -> Result<(), CoreFfiError> {
    if value.trim().is_empty() {
        return Err(CoreError::InvalidArgument(format!("{label} must not be empty")).into());
    }
    Ok(())
}

/// Forwards a Tokio broadcast channel into an FRB `StreamSink` with single-active cancellation.
fn forward_broadcast_to_sink<T>(
    runtime: &tokio::runtime::Handle,
    mut receiver: tokio::sync::broadcast::Receiver<T>,
    mut cancel_rx: tokio::sync::watch::Receiver<bool>,
    sink: StreamSink<T>,
) where
    T: Clone + Send + 'static + crate::frb_generated::SseEncode,
{
    runtime.spawn(async move {
        loop {
            tokio::select! {
                biased;
                _ = cancel_rx.changed() => {
                    if *cancel_rx.borrow() {
                        break;
                    }
                }
                recv = receiver.recv() => match recv {
                    Ok(event) => {
                        if sink.add(event).is_err() {
                            break;
                        }
                    }
                    Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
                    Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
                }
            }
        }
    });
}

// ---------------------------------------------------------------- bootstrap

/// Initializes the global core (idempotent).
pub async fn init_core(data_dir: String) -> Result<(), CoreFfiError> {
    ffi(AppCore::init(&data_dir).await)
}

/// Gracefully shuts down the global core, stopping proxy/sidecar/pairing servers and streams.
pub async fn shutdown_core() -> Result<(), CoreFfiError> {
    ffi(AppCore::shutdown().await)
}

// ------------------------------------------------------------------ servers

/// Lists configured sites.
pub async fn list_servers() -> Result<Vec<ServerConfig>, CoreFfiError> {
    ffi_async(server_api::list_servers()).await
}

/// Inserts or updates a site and returns the normalized configuration.
pub async fn upsert_server(config: ServerConfig) -> Result<ServerConfig, CoreFfiError> {
    ffi_async(server_api::upsert_server(config)).await
}

/// Deletes a site and everything cascading from it.
pub async fn delete_server(server_id: String) -> Result<(), CoreFfiError> {
    ffi_async(server_api::delete_server(server_id)).await
}

/// Persists a user-defined display order for configured sites.
pub async fn reorder_servers(ordered_ids: Vec<String>) -> Result<(), CoreFfiError> {
    ffi_async(server_api::reorder_servers(ordered_ids)).await
}

/// Hydrates an OpenList JWT session token into Rust's in-memory vault.
pub async fn set_server_auth_token(server_id: String, token: String) -> Result<(), CoreFfiError> {
    ffi_async(server_api::set_server_auth_token(server_id, token)).await
}

/// Hydrates an optional Base32 / `otpauth://` TOTP secret into Rust's in-memory vault.
pub async fn set_server_totp_secret(
    server_id: String,
    totp_secret: String,
) -> Result<(), CoreFfiError> {
    ffi_async(server_api::set_server_totp_secret(server_id, totp_secret)).await
}

/// Submits an explicit 6-digit OpenList 2FA OTP code and returns the freshly minted JWT.
pub async fn submit_server_2fa(
    server_id: String,
    otp_code: String,
) -> Result<String, CoreFfiError> {
    ffi_async(server_api::submit_server_2fa(server_id, otp_code)).await
}

/// Hydrates a site's password into Rust's in-memory secret vault (never stored in SQLite).
pub async fn set_server_secret(server_id: String, password: String) -> Result<(), CoreFfiError> {
    ffi_async(server_api::set_server_secret(server_id, password)).await
}

/// Hydrates the 32-byte (64-hex) OS-Keychain-backed encryption key used to seal
/// `folder_passwords` rows at rest in SQLite and transparently upgrades legacy rows.
pub async fn set_folder_vault_key(hex_key: String) -> Result<(), CoreFfiError> {
    ffi_async(server_api::set_folder_vault_key(hex_key)).await
}

/// Removes a site's password from Rust's in-memory secret vault.
pub async fn clear_server_secret(server_id: String) -> Result<(), CoreFfiError> {
    ffi_async(server_api::clear_server_secret(server_id)).await
}

/// Verifies connectivity/credentials of a candidate configuration.
pub async fn test_server_connection(config: ServerConfig) -> Result<Capabilities, CoreFfiError> {
    ffi_async(server_api::test_server_connection(config)).await
}

/// Verifies connectivity/credentials with optional 6-digit 2FA OTP code or TOTP secret,
/// returning capabilities plus any newly minted OpenList JWT for immediate Keychain persistence.
pub async fn test_server_connection_with_otp(
    config: ServerConfig,
    otp_code: Option<String>,
    totp_secret: Option<String>,
) -> Result<ServerConnectionTestResult, CoreFfiError> {
    ffi_async(server_api::test_server_connection_with_otp(
        config,
        otp_code,
        totp_secret,
    ))
    .await
}

/// Queries total/used/free storage capacity for a local volume, OpenList site, or WebDAV quota.
pub async fn get_storage_space(
    server_id: String,
    path: Option<String>,
) -> Result<Option<StorageSpaceInfo>, CoreFfiError> {
    ffi_async(server_api::get_storage_space(server_id, path)).await
}

/// Returns effective permissions for a configured site or host local path.
pub async fn get_server_permissions(
    server_id: String,
    path: Option<String>,
) -> Result<AccountPermissions, CoreFfiError> {
    ffi_async(server_api::get_server_permissions(server_id, path)).await
}

/// Resolves a shareable remote link (e.g. OpenList signed `raw_url`).
pub async fn resolve_share_link(
    server_id: String,
    path: String,
    password: Option<String>,
) -> Result<ShareLinkInfo, CoreFfiError> {
    ffi_async(server_api::resolve_share_link(server_id, path, password)).await
}

// ------------------------------------------------------------ offline download

pub async fn list_offline_download_tools(server_id: String) -> Result<Vec<String>, CoreFfiError> {
    ffi_async(server_api::list_offline_download_tools(server_id)).await
}

pub async fn add_offline_download(
    server_id: String,
    path: String,
    urls: Vec<String>,
    tool: String,
    delete_policy: String,
) -> Result<Vec<OfflineDownloadTask>, CoreFfiError> {
    ffi_async(server_api::add_offline_download(
        server_id,
        path,
        urls,
        tool,
        delete_policy,
    ))
    .await
}

pub async fn list_offline_tasks(
    server_id: String,
) -> Result<Vec<OfflineDownloadTask>, CoreFfiError> {
    ffi_async(server_api::list_offline_tasks(server_id)).await
}

pub async fn cancel_offline_task(server_id: String, tid: String) -> Result<(), CoreFfiError> {
    ffi_async(server_api::cancel_offline_task(server_id, tid)).await
}

pub async fn delete_offline_task(server_id: String, tid: String) -> Result<(), CoreFfiError> {
    ffi_async(server_api::delete_offline_task(server_id, tid)).await
}

pub async fn retry_offline_task(server_id: String, tid: String) -> Result<(), CoreFfiError> {
    ffi_async(server_api::retry_offline_task(server_id, tid)).await
}

pub async fn clear_done_offline_tasks(server_id: String) -> Result<(), CoreFfiError> {
    ffi_async(server_api::clear_done_offline_tasks(server_id)).await
}

// ----------------------------------------------------------------- browsing

pub async fn list_directory(
    server_id: String,
    path: String,
    page: i32,
    per_page: i32,
    refresh: bool,
    password: Option<String>,
) -> Result<DirPage, CoreFfiError> {
    ffi_async(fs_api::list_directory(
        server_id, path, page, per_page, refresh, password,
    ))
    .await
}

pub fn subscribe_dir_updates(sink: StreamSink<DirUpdatedEvent>) -> Result<(), CoreFfiError> {
    let core = core_or_ffi()?;
    forward_broadcast_to_sink(
        &core.runtime,
        core.subscribe_dir_updates(),
        core.reset_dir_stream_cancel(),
        sink,
    );
    Ok(())
}

pub async fn search_files(
    server_id: String,
    parent: String,
    keyword: String,
    page: i32,
    per_page: i32,
) -> Result<DirPage, CoreFfiError> {
    ffi_async(fs_api::search_files(
        server_id, parent, keyword, page, per_page,
    ))
    .await
}

pub async fn create_folder(server_id: String, path: String) -> Result<(), CoreFfiError> {
    ffi_async(fs_api::create_folder(server_id, path)).await
}

pub async fn rename_item(
    server_id: String,
    path: String,
    new_name: String,
) -> Result<(), CoreFfiError> {
    ffi_async(fs_api::rename_item(server_id, path, new_name)).await
}

pub async fn delete_items(
    server_id: String,
    dir_path: String,
    names: Vec<String>,
) -> Result<(), CoreFfiError> {
    ffi_async(fs_api::delete_items(server_id, dir_path, names)).await
}

pub async fn copy_items(
    server_id: String,
    src_dir: String,
    dst_dir: String,
    names: Vec<String>,
) -> Result<(), CoreFfiError> {
    ffi_async(fs_api::copy_items(server_id, src_dir, dst_dir, names)).await
}

pub async fn move_items(
    server_id: String,
    src_dir: String,
    dst_dir: String,
    names: Vec<String>,
) -> Result<(), CoreFfiError> {
    ffi_async(fs_api::move_items(server_id, src_dir, dst_dir, names)).await
}

// ---------------------------------------------------------------- playback & archive

pub async fn resolve_playback_url(
    server_id: String,
    path: String,
    password: Option<String>,
) -> Result<String, CoreFfiError> {
    ffi_async(media_api::resolve_proxied_url(
        server_id, path, password, false,
    ))
    .await
}

pub async fn resolve_passthrough_url(
    server_id: String,
    path: String,
    password: Option<String>,
) -> Result<String, CoreFfiError> {
    ffi_async(media_api::resolve_proxied_url(
        server_id, path, password, true,
    ))
    .await
}

pub async fn set_proxy_memory_cap(max_cache_bytes: i64) -> Result<(), CoreFfiError> {
    let core = core_or_ffi()?;
    let clamped = max_cache_bytes.clamp(1024 * 1024, 256 * 1024 * 1024);
    let cap = usize::try_from(clamped).unwrap_or(32 * 1024 * 1024);
    core.proxy.set_max_cache_bytes(cap);
    Ok(())
}

pub async fn peek_archive(
    server_id: String,
    remote_path: String,
    password: Option<String>,
) -> Result<Vec<ArchiveEntryInfo>, CoreFfiError> {
    ffi_async(media_api::peek_archive(server_id, remote_path, password)).await
}

pub async fn extract_archive_entry(
    server_id: String,
    remote_path: String,
    entry_name: String,
    password: Option<String>,
) -> Result<Vec<u8>, CoreFfiError> {
    ffi_async(media_api::extract_archive_entry(
        server_id,
        remote_path,
        entry_name,
        password,
    ))
    .await
}

// ---------------------------------------------------------------- tv qr pairing

pub async fn start_tv_pairing() -> Result<PairingSessionInfo, CoreFfiError> {
    ffi_async(server_api::start_tv_pairing()).await
}

pub async fn stop_tv_pairing() -> Result<(), CoreFfiError> {
    ffi_async(server_api::stop_tv_pairing()).await
}

pub async fn take_paired_tv_server() -> Result<Option<ServerConfig>, CoreFfiError> {
    ffi_async(server_api::take_paired_tv_server()).await
}

// --------------------------------------------------------------- transfers

pub async fn enqueue_download(
    server_id: String,
    remote_path: String,
    local_path: String,
) -> Result<TransferTask, CoreFfiError> {
    ffi_async(transfer_api::enqueue_download(
        server_id,
        remote_path,
        local_path,
    ))
    .await
}

pub async fn enqueue_upload(
    server_id: String,
    local_path: String,
    remote_path: String,
) -> Result<TransferTask, CoreFfiError> {
    ffi_async(transfer_api::enqueue_upload(
        server_id,
        local_path,
        remote_path,
    ))
    .await
}

pub async fn pause_transfer(task_id: String) -> Result<(), CoreFfiError> {
    require_id_ffi(&task_id, "task_id")?;
    let transfers = Arc::clone(&core_or_ffi()?.transfers);
    let res = tokio::task::spawn_blocking(move || transfers.pause_task(&task_id))
        .await
        .map_err(|e| CoreError::Io(format!("pause_transfer task failed: {e}")))?;
    ffi(res)
}

pub async fn resume_transfer(task_id: String) -> Result<TransferTask, CoreFfiError> {
    ffi_async(transfer_api::resume_transfer(task_id)).await
}

pub async fn set_transfer_speed_limit(bytes_per_sec: i64) -> Result<(), CoreFfiError> {
    core_or_ffi()?
        .transfers
        .set_speed_limit_bytes_per_sec(bytes_per_sec);
    Ok(())
}

pub async fn list_transfers() -> Result<Vec<TransferTask>, CoreFfiError> {
    ffi_async(transfer_api::list_transfers()).await
}

pub async fn cancel_transfer(task_id: String) -> Result<(), CoreFfiError> {
    require_id_ffi(&task_id, "task_id")?;
    let transfers = Arc::clone(&core_or_ffi()?.transfers);
    let res = tokio::task::spawn_blocking(move || transfers.cancel_task(&task_id))
        .await
        .map_err(|e| CoreError::Io(format!("cancel_transfer task failed: {e}")))?;
    ffi(res)
}

pub async fn remove_transfer(task_id: String) -> Result<(), CoreFfiError> {
    require_id_ffi(&task_id, "task_id")?;
    let transfers = Arc::clone(&core_or_ffi()?.transfers);
    let res = tokio::task::spawn_blocking(move || transfers.remove_task(&task_id))
        .await
        .map_err(|e| CoreError::Io(format!("remove_transfer task failed: {e}")))?;
    ffi(res)
}

pub async fn clear_transfers() -> Result<(), CoreFfiError> {
    let transfers = Arc::clone(&core_or_ffi()?.transfers);
    let res = tokio::task::spawn_blocking(move || transfers.clear_terminal_tasks())
        .await
        .map_err(|e| CoreError::Io(format!("clear_transfers task failed: {e}")))?;
    ffi(res)
}

pub fn subscribe_transfer_progress(
    sink: StreamSink<TransferProgressEvent>,
) -> Result<(), CoreFfiError> {
    let core = core_or_ffi()?;
    forward_broadcast_to_sink(
        &core.runtime,
        core.transfers.subscribe(),
        core.reset_transfer_stream_cancel(),
        sink,
    );
    Ok(())
}

/// Discovers quick-access host local roots asynchronously without blocking the UI thread.
pub async fn list_local_roots() -> Result<Vec<LocalRootEntry>, CoreFfiError> {
    if let Ok(core) = AppCore::global() {
        return Ok(core.local_roots_async().await);
    }
    tokio::task::spawn_blocking(crate::storage::local::list_local_roots)
        .await
        .map_err(|e| CoreError::Io(format!("list_local_roots task failed: {e}")).into())
}

pub async fn transfer_items(
    src_server_id: String,
    src_dir: String,
    dst_server_id: String,
    dst_dir: String,
    names: Vec<String>,
    is_move: bool,
) -> Result<Vec<TransferTask>, CoreFfiError> {
    ffi_async(transfer_api::transfer_items(
        src_server_id,
        src_dir,
        dst_server_id,
        dst_dir,
        names,
        is_move,
    ))
    .await
}

pub async fn probe_transfer_conflicts(
    src_server_id: String,
    src_dir: String,
    dst_server_id: String,
    dst_dir: String,
    names: Vec<String>,
) -> Result<Vec<TransferConflictInfo>, CoreFfiError> {
    ffi_async(transfer_api::probe_transfer_conflicts(
        src_server_id,
        src_dir,
        dst_server_id,
        dst_dir,
        names,
    ))
    .await
}

pub async fn transfer_items_resolved(
    src_server_id: String,
    src_dir: String,
    dst_server_id: String,
    dst_dir: String,
    items: Vec<ResolvedTransferItem>,
    is_move: bool,
) -> Result<Vec<TransferTask>, CoreFfiError> {
    ffi_async(transfer_api::transfer_items_resolved(
        src_server_id,
        src_dir,
        dst_server_id,
        dst_dir,
        items,
        is_move,
    ))
    .await
}

// -------------------------------------------------------- playback progress & sorting

pub async fn save_playback_progress(progress: PlaybackProgress) -> Result<(), CoreFfiError> {
    ffi_async(media_api::save_playback_progress(progress)).await
}

pub async fn get_playback_progress(
    server_id: String,
    remote_path: String,
) -> Result<Option<PlaybackProgress>, CoreFfiError> {
    ffi_async(media_api::get_playback_progress(server_id, remote_path)).await
}

pub async fn list_recent_playback_progress(
    server_id: String,
    limit: i32,
) -> Result<Vec<PlaybackProgress>, CoreFfiError> {
    ffi_async(media_api::list_recent_playback_progress(server_id, limit)).await
}

pub async fn sort_file_entries_async(
    mut entries: Vec<FileEntry>,
    sort_by: String,
    ascending: bool,
    locale: Option<String>,
) -> Result<Vec<FileEntry>, CoreFfiError> {
    tokio::task::spawn_blocking(move || {
        crate::models::sorter::sort_entries_in_place(
            &mut entries,
            &sort_by,
            ascending,
            locale.as_deref(),
        );
        entries
    })
    .await
    .map_err(|e| CoreError::Io(format!("sort worker failed: {e}")).into())
}

pub async fn classify_entry_buckets_async(names: Vec<String>) -> Result<Vec<String>, CoreFfiError> {
    tokio::task::spawn_blocking(move || crate::models::sorter::classify_entry_buckets(&names))
        .await
        .map_err(|e| CoreError::Io(format!("bucket worker failed: {e}")).into())
}

pub async fn resolve_folder_cover(
    server_id: String,
    dir_path: String,
) -> Result<Option<String>, CoreFfiError> {
    ffi_async(media_api::resolve_folder_cover(server_id, dir_path)).await
}

pub async fn get_cache_stats() -> Result<CacheStats, CoreFfiError> {
    ffi_async(fs_api::get_cache_stats()).await
}

pub async fn clear_dir_cache() -> Result<i64, CoreFfiError> {
    ffi_async(fs_api::clear_dir_cache()).await
}

pub async fn clear_archive_cache() -> Result<i64, CoreFfiError> {
    ffi_async(fs_api::clear_archive_cache()).await
}

pub async fn resolve_external_launch_target(
    server_id: String,
    path: String,
    password: Option<String>,
) -> Result<ExternalLaunchTarget, CoreFfiError> {
    ffi_async(media_api::resolve_external_launch_target(
        server_id, path, password,
    ))
    .await
}

// ----------------------------------------- desktop local openlist sidecar api

pub async fn get_local_openlist_status() -> Result<LocalOpenListStatus, CoreFfiError> {
    ffi_async(async move { Ok(AppCore::global()?.sidecar.status().await) }).await
}

pub async fn install_local_openlist(
    mirror_prefix: Option<String>,
) -> Result<LocalOpenListStatus, CoreFfiError> {
    ffi_async(async move { AppCore::global()?.sidecar.install(mirror_prefix).await }).await
}

pub async fn import_local_openlist_binary(
    source_path: String,
) -> Result<LocalOpenListStatus, CoreFfiError> {
    ffi_async(async move { AppCore::global()?.sidecar.import_binary(&source_path).await }).await
}

pub async fn start_local_openlist() -> Result<LocalOpenListStartResult, CoreFfiError> {
    ffi_async(async move { AppCore::global()?.sidecar.start().await }).await
}

pub async fn stop_local_openlist() -> Result<LocalOpenListStatus, CoreFfiError> {
    ffi_async(async move { AppCore::global()?.sidecar.stop().await }).await
}

pub async fn update_local_openlist_config(
    patch: LocalOpenListConfigPatch,
) -> Result<LocalOpenListStatus, CoreFfiError> {
    ffi_async(async move { AppCore::global()?.sidecar.update_config(patch).await }).await
}

pub async fn reset_local_openlist_admin_password() -> Result<String, CoreFfiError> {
    ffi_async(async move { AppCore::global()?.sidecar.reset_admin_password().await }).await
}

pub async fn uninstall_local_openlist(
    remove_data: bool,
) -> Result<LocalOpenListStatus, CoreFfiError> {
    ffi_async(async move { AppCore::global()?.sidecar.uninstall(remove_data).await }).await
}

pub fn subscribe_local_openlist_events(
    sink: StreamSink<LocalOpenListStatus>,
) -> Result<(), CoreFfiError> {
    let core = core_or_ffi()?;
    forward_broadcast_to_sink(
        &core.runtime,
        core.sidecar.subscribe(),
        core.reset_sidecar_stream_cancel(),
        sink,
    );
    Ok(())
}
