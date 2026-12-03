//! The single FFI-facing surface of the Orbis core.
//!
//! Every function returns `Result<T, String>` where the error string carries the
//! structured `[PREFIX]` produced by [`CoreError::to_ffi_string`], so Flutter can
//! branch on error class without parsing prose.

use std::sync::Arc;

use crate::error::{CoreError, CoreResult};
use crate::frb_generated::StreamSink;
use crate::models::*;
use crate::state::AppCore;
use crate::transfer::manager::now_ms;

/// Cache freshness window for the first page of a directory listing.
const DIR_CACHE_TTL_MS: i64 = 60_000;

fn ffi<T>(result: CoreResult<T>) -> Result<T, String> {
    result.map_err(|e| e.to_ffi_string())
}

/// Awaits a `CoreResult` future and maps the error to its FFI string.
async fn ffi_async<T>(
    future: impl std::future::Future<Output = CoreResult<T>>,
) -> Result<T, String> {
    future.await.map_err(|e| e.to_ffi_string())
}

fn core() -> CoreResult<Arc<AppCore>> {
    AppCore::global()
}

/// Same as [`core`] but already mapped to the FFI error string.
fn core_or_ffi() -> Result<Arc<AppCore>, String> {
    core().map_err(|e| e.to_ffi_string())
}

/// Maps a `CoreResult` into the FFI string error, for use inside sync blocks.
fn to_ffi<T>(result: CoreResult<T>) -> Result<T, String> {
    result.map_err(|e| e.to_ffi_string())
}

fn require_id(value: &str, label: &str) -> CoreResult<()> {
    if value.trim().is_empty() {
        return Err(CoreError::InvalidArgument(format!(
            "{label} must not be empty"
        )));
    }
    Ok(())
}

// ---------------------------------------------------------------- bootstrap

/// Initializes the global core (idempotent).
pub async fn init_core(data_dir: String) -> Result<(), String> {
    ffi(AppCore::init(&data_dir).await)
}

// ------------------------------------------------------------------ servers

/// Lists configured sites.
pub async fn list_servers() -> Result<Vec<ServerConfig>, String> {
    ffi(core_or_ffi()?.db.list_servers())
}

/// Inserts or updates a site and returns the normalized configuration.
pub async fn upsert_server(config: ServerConfig) -> Result<ServerConfig, String> {
    ffi((|| -> CoreResult<ServerConfig> {
        let core = core()?;
        let mut config = config;
        if config.created_at <= 0 {
            config.created_at = now_ms();
        }
        config.updated_at = now_ms();
        if config.id.trim().is_empty() {
            config.id = uuid::Uuid::new_v4().to_string();
        }
        let stored = core.db.upsert_server(&config)?;
        // Credentials or base URL may have changed; cached listings are stale.
        core.db.invalidate_dir_cache(&stored.id, None)?;
        Ok(stored)
    })())
}

/// Deletes a site and everything cascading from it.
pub async fn delete_server(server_id: String) -> Result<(), String> {
    to_ffi(require_id(&server_id, "server_id"))?;
    to_ffi(core_or_ffi()?.db.delete_server(&server_id))
}

/// Verifies connectivity/credentials of a candidate configuration.
pub async fn test_server_connection(config: ServerConfig) -> Result<Capabilities, String> {
    let provider = ffi(AppCore::build_provider(&config))?;
    ffi_async(async move {
        provider.test_connection().await?;
        Ok(provider.capabilities())
    })
    .await
}

// ----------------------------------------------------------------- browsing

/// Lists a directory page, serving from cache when fresh and `refresh` is false.
pub async fn list_directory(
    server_id: String,
    path: String,
    page: i32,
    per_page: i32,
    refresh: bool,
    password: Option<String>,
) -> Result<DirPage, String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        let core = core()?;
        let normalized = normalize_virtual_path(&path);
        let page = page.max(1);

        if !refresh && page == 1 {
            if let Some(row) =
                core.db
                    .get_dir_cache(&server_id, &normalized, now_ms(), Some(DIR_CACHE_TTL_MS))?
            {
                return Ok(row.to_dir_page(page, per_page));
            }
        }

        let provider = core.provider_for(&server_id).await?;
        let result = provider
            .list_dir(&normalized, page, per_page, refresh, password.as_deref())
            .await;

        match result {
            Ok(dir_page) => {
                if page == 1 {
                    // TODO(STAGE2-ARCHITECT): Implement Stale-While-Revalidate background diff refresh
                    core.db.put_dir_cache(
                        &server_id,
                        &normalized,
                        &dir_page.entries,
                        dir_page.total,
                        now_ms(),
                    )?;
                }
                Ok(dir_page)
            }
            Err(CoreError::PasswordRequired(path)) => {
                // Never cache a password-protected listing that we could not read.
                let _ = core.db.invalidate_dir_cache(&server_id, Some(&path));
                Err(CoreError::PasswordRequired(path))
            }
            Err(other) => Err(other),
        }
    })
    .await
}

/// Server-side search inside a parent directory.
pub async fn search_files(
    server_id: String,
    parent: String,
    keyword: String,
    page: i32,
    per_page: i32,
) -> Result<DirPage, String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        if keyword.trim().is_empty() {
            return Err(CoreError::InvalidArgument(
                "keyword must not be empty".into(),
            ));
        }
        let core = core()?;
        let provider = core.provider_for(&server_id).await?;
        provider
            .search(
                &normalize_virtual_path(&parent),
                keyword.trim(),
                page.max(1),
                per_page.max(1),
            )
            .await
    })
    .await
}

/// Creates a folder and invalidates its parent listing.
pub async fn create_folder(server_id: String, path: String) -> Result<(), String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        let core = core()?;
        let provider = core.provider_for(&server_id).await?;
        let target = normalize_virtual_path(&path);
        provider.mkdir(&target).await?;
        core.db
            .invalidate_dir_cache(&server_id, Some(&parent_virtual_path(&target)))?;
        Ok(())
    })
    .await
}

/// Renames an item inside its parent directory.
pub async fn rename_item(server_id: String, path: String, new_name: String) -> Result<(), String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        if new_name.trim().is_empty() {
            return Err(CoreError::InvalidArgument(
                "new_name must not be empty".into(),
            ));
        }
        let core = core()?;
        let provider = core.provider_for(&server_id).await?;
        let target = normalize_virtual_path(&path);
        provider.rename(&target, new_name.trim()).await?;
        core.db
            .invalidate_dir_cache(&server_id, Some(&parent_virtual_path(&target)))?;
        Ok(())
    })
    .await
}

/// Deletes several items from one directory.
pub async fn delete_items(
    server_id: String,
    dir_path: String,
    names: Vec<String>,
) -> Result<(), String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        if names.is_empty() {
            return Ok(());
        }
        let core = core()?;
        let provider = core.provider_for(&server_id).await?;
        let dir = normalize_virtual_path(&dir_path);
        provider.delete(&dir, &names).await?;
        core.db.invalidate_dir_cache(&server_id, Some(&dir))?;
        Ok(())
    })
    .await
}

// ---------------------------------------------------------------- playback

/// Resolves a playable loopback URL for a media file.
pub async fn resolve_playback_url(
    server_id: String,
    path: String,
    password: Option<String>,
) -> Result<String, String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        let core = core()?;
        let provider = core.provider_for(&server_id).await?;
        let resolved = provider
            .resolve_stream(&normalize_virtual_path(&path), password.as_deref())
            .await?;
        Ok(core.proxy.register_stream(resolved).await)
    })
    .await
}

// --------------------------------------------------------------- transfers

/// Queues a download and returns the pending task.
pub async fn enqueue_download(
    server_id: String,
    remote_path: String,
    local_path: String,
) -> Result<TransferTask, String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        if local_path.trim().is_empty() {
            return Err(CoreError::InvalidArgument(
                "local_path must not be empty".into(),
            ));
        }
        let core = core()?;
        let config = core
            .db
            .get_server(&server_id)?
            .ok_or_else(|| CoreError::NotFound(format!("server {server_id}")))?;
        let provider = core.provider_for(&server_id).await?;
        core.transfers.enqueue_download(
            &core.runtime,
            &config,
            provider,
            normalize_virtual_path(&remote_path),
            local_path,
        )
    })
    .await
}

/// Lists the transfer queue.
pub async fn list_transfers() -> Result<Vec<TransferTask>, String> {
    ffi(core_or_ffi()?.transfers.list_tasks())
}

/// Cancels a queued or running transfer.
pub async fn cancel_transfer(task_id: String) -> Result<(), String> {
    to_ffi(require_id(&task_id, "task_id"))?;
    to_ffi(core_or_ffi()?.transfers.cancel_task(&task_id))
}

/// Streams progress events to Dart.
///
/// This function is intentionally **synchronous**: it only needs to `spawn` the
/// forwarding task onto the runtime captured during `init_core`.
pub fn subscribe_transfer_progress(sink: StreamSink<TransferProgressEvent>) -> Result<(), String> {
    let core = core_or_ffi()?;
    let mut receiver = core.transfers.subscribe();
    core.runtime.spawn(async move {
        loop {
            match receiver.recv().await {
                Ok(event) => {
                    if sink.add(event).is_err() {
                        break;
                    }
                }
                Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
                Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
            }
        }
    });
    Ok(())
}

// -------------------------------------------------------- playback progress

/// Persists the resume position of a file.
pub async fn save_playback_progress(progress: PlaybackProgress) -> Result<(), String> {
    to_ffi(require_id(&progress.server_id, "server_id"))?;
    let mut progress = progress;
    if progress.updated_at <= 0 {
        progress.updated_at = now_ms();
    }
    to_ffi(core_or_ffi()?.db.save_playback_progress(&progress))
}

/// Reads the resume position of a file.
pub async fn get_playback_progress(
    server_id: String,
    remote_path: String,
) -> Result<Option<PlaybackProgress>, String> {
    to_ffi(require_id(&server_id, "server_id"))?;
    to_ffi(
        core_or_ffi()?
            .db
            .get_playback_progress(&server_id, &normalize_virtual_path(&remote_path)),
    )
}
