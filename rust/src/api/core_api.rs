//! The single FFI-facing surface of the Orbis core.
//!
//! Every function returns `Result<T, String>` where the error string carries the
//! structured `[PREFIX]` produced by [`CoreError::to_ffi_string`], so Flutter can
//! branch on error class without parsing prose.

use std::sync::Arc;

use async_trait::async_trait;

use crate::archive::{extract_zip_entry, peek_zip_entries, ArchiveEntry};
use crate::error::{CoreError, CoreResult};
use crate::frb_generated::StreamSink;
use crate::models::*;
use crate::proxy::pairing::PairingServer;
use crate::proxy::StreamResolver;
use crate::state::{AppCore, CachedArchive};
use crate::storage::provider::StorageProvider;
use crate::transfer::manager::now_ms;

/// Freshness window for the first page of a directory listing (60 seconds).
const DIR_CACHE_TTL_MS: i64 = 60_000;

/// Maximum age for serving stale directory cache while revalidating in background (24 hours).
const DIR_CACHE_STALE_TTL_MS: i64 = 24 * 60 * 60 * 1_000;

struct ProviderStreamResolver {
    provider: Arc<dyn StorageProvider>,
    path: String,
    password: Option<String>,
}

#[async_trait]
impl StreamResolver for ProviderStreamResolver {
    async fn resolve(&self) -> CoreResult<ResolvedStream> {
        self.provider
            .resolve_stream(&self.path, self.password.as_deref())
            .await
    }
}

fn ffi<T>(result: CoreResult<T>) -> Result<T, String> {
    result.map_err(|e| e.to_ffi_string())
}

async fn ffi_async<T>(
    future: impl std::future::Future<Output = CoreResult<T>>,
) -> Result<T, String> {
    future.await.map_err(|e| e.to_ffi_string())
}

fn core() -> CoreResult<Arc<AppCore>> {
    AppCore::global()
}

fn core_or_ffi() -> Result<Arc<AppCore>, String> {
    core().map_err(|e| e.to_ffi_string())
}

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

fn detect_lan_ip() -> String {
    if let Ok(sock) = std::net::UdpSocket::bind("0.0.0.0:0") {
        if sock.connect("8.8.8.8:80").is_ok() {
            if let Ok(addr) = sock.local_addr() {
                return addr.ip().to_string();
            }
        }
    }
    "127.0.0.1".to_string()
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
    ffi_async(async move {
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
        core.invalidate_provider(&stored.id).await;
        core.db.invalidate_dir_cache(&stored.id, None)?;
        Ok(stored)
    })
    .await
}

/// Deletes a site and everything cascading from it.
pub async fn delete_server(server_id: String) -> Result<(), String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        let core = core()?;
        core.clear_server_secret(&server_id).await;
        core.db.delete_server(&server_id)
    })
    .await
}

/// Hydrates a site's password into Rust's in-memory secret vault (never stored in SQLite).
pub async fn set_server_secret(server_id: String, password: String) -> Result<(), String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        let core = core()?;
        core.set_server_secret(&server_id, password).await;
        Ok(())
    })
    .await
}

/// Removes a site's password from Rust's in-memory secret vault.
pub async fn clear_server_secret(server_id: String) -> Result<(), String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        let core = core()?;
        core.clear_server_secret(&server_id).await;
        Ok(())
    })
    .await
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

/// Lists a directory page using Stale-While-Revalidate caching and automatic
/// longest-prefix folder password lookup.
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
        let explicit_password = password.filter(|p| !p.is_empty());
        let effective_password = match &explicit_password {
            Some(pwd) => Some(pwd.clone()),
            None => core
                .db
                .get_folder_password_for_path(&server_id, &normalized)?,
        };

        if !refresh && page == 1 && explicit_password.is_none() {
            let now = now_ms();
            if let Some(row) =
                core.db
                    .get_dir_cache(&server_id, &normalized, now, Some(DIR_CACHE_TTL_MS))?
            {
                return Ok(row.to_dir_page(page, per_page));
            }
            if let Some(stale) =
                core.db
                    .get_dir_cache(&server_id, &normalized, now, Some(DIR_CACHE_STALE_TTL_MS))?
            {
                if core.try_start_swr(&server_id, &normalized).await {
                    let core_bg = Arc::clone(&core);
                    let sid = server_id.clone();
                    let dir = normalized.clone();
                    let pwd = effective_password.clone();
                    core.runtime.spawn(async move {
                        if let Ok(provider) = core_bg.provider_for(&sid).await {
                            if let Ok(fresh) = provider
                                .list_dir(&dir, 1, per_page, true, pwd.as_deref())
                                .await
                            {
                                let updated_at = now_ms();
                                if core_bg
                                    .db
                                    .put_dir_cache(
                                        &sid,
                                        &dir,
                                        &fresh.entries,
                                        fresh.total,
                                        updated_at,
                                    )
                                    .is_ok()
                                {
                                    core_bg.notify_dir_updated(DirUpdatedEvent {
                                        server_id: sid.clone(),
                                        path: dir.clone(),
                                        total: fresh.total,
                                        updated_at,
                                    });
                                }
                            }
                        }
                        core_bg.finish_swr(&sid, &dir).await;
                    });
                }
                return Ok(stale.to_dir_page(page, per_page));
            }
        }

        let provider = core.provider_for(&server_id).await?;
        let result = provider
            .list_dir(
                &normalized,
                page,
                per_page,
                refresh,
                effective_password.as_deref(),
            )
            .await;

        match result {
            Ok(dir_page) => {
                if let Some(pwd) = explicit_password {
                    let _ = core
                        .db
                        .save_folder_password(&server_id, &normalized, &pwd, now_ms());
                }
                if page == 1 {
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
                let _ = core.db.invalidate_dir_cache(&server_id, Some(&path));
                Err(CoreError::PasswordRequired(path))
            }
            Err(other) => Err(other),
        }
    })
    .await
}

/// Streams SWR background directory refresh events to Flutter.
pub fn subscribe_dir_updates(sink: StreamSink<DirUpdatedEvent>) -> Result<(), String> {
    let core = core_or_ffi()?;
    let mut receiver = core.subscribe_dir_updates();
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

/// Copies one or more items (files or folders) server-side into `dst_dir`.
pub async fn copy_items(
    server_id: String,
    src_dir: String,
    dst_dir: String,
    names: Vec<String>,
) -> Result<(), String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        if names.is_empty() {
            return Ok(());
        }
        let core = core()?;
        let provider = core.provider_for(&server_id).await?;
        let src = normalize_virtual_path(&src_dir);
        let dst = normalize_virtual_path(&dst_dir);
        provider.copy_items(&src, &dst, &names).await?;
        core.db.invalidate_dir_cache(&server_id, Some(&dst))?;
        Ok(())
    })
    .await
}

/// Moves one or more items (files or folders) server-side from `src_dir` into `dst_dir`.
pub async fn move_items(
    server_id: String,
    src_dir: String,
    dst_dir: String,
    names: Vec<String>,
) -> Result<(), String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        if names.is_empty() {
            return Ok(());
        }
        let core = core()?;
        let provider = core.provider_for(&server_id).await?;
        let src = normalize_virtual_path(&src_dir);
        let dst = normalize_virtual_path(&dst_dir);
        provider.move_items(&src, &dst, &names).await?;
        core.db.invalidate_dir_cache(&server_id, Some(&src))?;
        core.db.invalidate_dir_cache(&server_id, Some(&dst))?;
        Ok(())
    })
    .await
}

// ---------------------------------------------------------------- playback & proxy

/// Resolves a playable loopback URL for a media file with transparent 401/403/410
/// link re-resolution and sliding-window read-ahead caching.
pub async fn resolve_playback_url(
    server_id: String,
    path: String,
    password: Option<String>,
) -> Result<String, String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        let core = core()?;
        let normalized = normalize_virtual_path(&path);
        let effective_password = match password.filter(|p| !p.is_empty()) {
            Some(pwd) => Some(pwd),
            None => core
                .db
                .get_folder_password_for_path(&server_id, &normalized)?,
        };
        let allow_insecure_tls = core
            .db
            .get_server(&server_id)?
            .map(|s| s.allow_insecure_tls)
            .unwrap_or(false);
        let provider = core.provider_for(&server_id).await?;
        let resolved = provider
            .resolve_stream(&normalized, effective_password.as_deref())
            .await?;
        let resolver = Arc::new(ProviderStreamResolver {
            provider,
            path: normalized,
            password: effective_password,
        });
        Ok(core
            .proxy
            .register_resolvable_stream_with_tls(resolved, resolver, allow_insecure_tls)
            .await)
    })
    .await
}

/// Resolves a lightweight zero-cache loopback URL for thumbnails, inline gallery
/// previews, or sidecar subtitles. Uses the isolated Passthrough session pool so
/// browsing images can never evict an active video/audio Media playback session.
pub async fn resolve_passthrough_url(
    server_id: String,
    path: String,
    password: Option<String>,
) -> Result<String, String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        let core = core()?;
        let normalized = normalize_virtual_path(&path);
        let effective_password = match password.filter(|p| !p.is_empty()) {
            Some(pwd) => Some(pwd),
            None => core
                .db
                .get_folder_password_for_path(&server_id, &normalized)?,
        };
        let allow_insecure_tls = core
            .db
            .get_server(&server_id)?
            .map(|s| s.allow_insecure_tls)
            .unwrap_or(false);
        let provider = core.provider_for(&server_id).await?;
        let resolved = provider
            .resolve_stream(&normalized, effective_password.as_deref())
            .await?;
        let resolver = Arc::new(ProviderStreamResolver {
            provider,
            path: normalized,
            password: effective_password,
        });
        Ok(core
            .proxy
            .register_passthrough_stream(resolved, Some(resolver), allow_insecure_tls)
            .await)
    })
    .await
}

/// Configures the local proxy's per-session RingBuffer memory cap (e.g. 16 MiB on TV).
pub async fn set_proxy_memory_cap(max_cache_bytes: i64) -> Result<(), String> {
    let core = core_or_ffi()?;
    core.proxy
        .set_max_cache_bytes(max_cache_bytes.max(1024 * 1024) as usize);
    Ok(())
}

// ---------------------------------------------------------------- archive peeking

async fn get_or_peek_archive(
    core: &Arc<AppCore>,
    server_id: &str,
    normalized: &str,
    password: Option<String>,
) -> CoreResult<CachedArchive> {
    if let Some(cached) = core.get_cached_archive(server_id, normalized).await {
        return Ok(cached);
    }
    let effective_password = match password.filter(|p| !p.is_empty()) {
        Some(pwd) => Some(pwd),
        None => core
            .db
            .get_folder_password_for_path(server_id, normalized)?,
    };
    let allow_insecure_tls = core
        .db
        .get_server(server_id)?
        .map(|s| s.allow_insecure_tls)
        .unwrap_or(false);
    let provider = core.provider_for(server_id).await?;
    let resolved = provider
        .resolve_stream(normalized, effective_password.as_deref())
        .await?;
    let content_length = resolved.content_length;
    let resolver = Arc::new(ProviderStreamResolver {
        provider,
        path: normalized.to_string(),
        password: effective_password,
    });
    let proxy_url = core
        .proxy
        .register_passthrough_stream(resolved, Some(resolver), allow_insecure_tls)
        .await;
    let proxied_stream = ResolvedStream {
        url: proxy_url,
        headers: Vec::new(),
        content_length,
        accept_ranges: true,
        expires_at: None,
    };
    let entries = peek_zip_entries(&core.http, &proxied_stream).await?;
    let cached = CachedArchive {
        proxied_stream,
        entries,
    };
    core.put_cached_archive(server_id, normalized, cached.clone())
        .await;
    Ok(cached)
}

/// Peeks a remote ZIP/CBZ archive's Central Directory over HTTP Range without downloading the file.
pub async fn peek_archive(
    server_id: String,
    remote_path: String,
    password: Option<String>,
) -> Result<Vec<ArchiveEntryInfo>, String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        let core = core()?;
        let normalized = normalize_virtual_path(&remote_path);
        let cached = get_or_peek_archive(&core, &server_id, &normalized, password).await?;
        Ok(cached
            .entries
            .into_iter()
            .map(|e| ArchiveEntryInfo {
                name: e.name,
                is_dir: e.is_dir,
                compressed_size: e.compressed_size,
                uncompressed_size: e.uncompressed_size,
                compression_method: e.compression_method,
                local_header_offset: e.local_header_offset,
            })
            .collect())
    })
    .await
}

/// Extracts one file from a remote ZIP/CBZ archive via a targeted HTTP Range request,
/// reusing the cached Central Directory and passthrough proxy session across comic pages.
pub async fn extract_archive_entry(
    server_id: String,
    remote_path: String,
    entry_name: String,
    password: Option<String>,
) -> Result<Vec<u8>, String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        let core = core()?;
        let normalized = normalize_virtual_path(&remote_path);
        let cached = get_or_peek_archive(&core, &server_id, &normalized, password).await?;
        let target: ArchiveEntry = cached
            .entries
            .into_iter()
            .find(|e| e.name == entry_name)
            .ok_or_else(|| CoreError::NotFound(format!("archive entry {entry_name}")))?;
        extract_zip_entry(&core.http, &cached.proxied_stream, &target).await
    })
    .await
}

// ---------------------------------------------------------------- tv qr pairing

/// Starts an ephemeral LAN QR pairing server for Android TV and persists any paired site.
pub async fn start_tv_pairing() -> Result<PairingSessionInfo, String> {
    ffi_async(async move {
        let core = core()?;
        let server = Arc::new(PairingServer::start(&core.runtime, "0.0.0.0:0").await?);
        let lan_ip = detect_lan_ip();
        let info = PairingSessionInfo {
            url: server.pairing_url(&lan_ip),
            pin: server.pin().to_string(),
            port: i32::from(server.port()),
        };
        core.set_pairing_server(Arc::clone(&server)).await;

        let core_bg = Arc::clone(&core);
        core.runtime.spawn(async move {
            if let Some(paired) = server.wait_for_config().await {
                let _ = core_bg.db.upsert_server(&paired);
                core_bg.invalidate_provider(&paired.id).await;
            }
        });

        Ok(info)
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

/// Queues a zero-copy streaming upload and returns the pending task.
pub async fn enqueue_upload(
    server_id: String,
    local_path: String,
    remote_path: String,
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
        core.transfers.enqueue_upload(
            &core.runtime,
            &config,
            provider,
            local_path,
            normalize_virtual_path(&remote_path),
        )
    })
    .await
}

/// Pauses an active transfer while preserving `.part` and SQLite chunk checkpoints.
pub async fn pause_transfer(task_id: String) -> Result<(), String> {
    to_ffi(require_id(&task_id, "task_id"))?;
    to_ffi(core_or_ffi()?.transfers.pause_task(&task_id))
}

/// Resumes a paused or failed transfer respecting its direction (download or upload).
pub async fn resume_transfer(task_id: String) -> Result<TransferTask, String> {
    ffi_async(async move {
        require_id(&task_id, "task_id")?;
        let core = core()?;
        let task = core
            .db
            .get_transfer_task(&task_id)?
            .ok_or_else(|| CoreError::NotFound(format!("transfer task {task_id}")))?;
        let config = core
            .db
            .get_server(&task.server_id)?
            .ok_or_else(|| CoreError::NotFound(format!("server {}", task.server_id)))?;
        let provider = core.provider_for(&task.server_id).await?;
        core.transfers
            .resume_task(&core.runtime, &config, provider, &task_id)
    })
    .await
}

/// Sets a global transfer speed limit in bytes/second (`0` = unlimited).
pub async fn set_transfer_speed_limit(bytes_per_sec: i64) -> Result<(), String> {
    core_or_ffi()?
        .transfers
        .set_speed_limit_bytes_per_sec(bytes_per_sec);
    Ok(())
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

/// Deletes one transfer record from the queue/history (cancelling if active).
pub async fn remove_transfer(task_id: String) -> Result<(), String> {
    to_ffi(require_id(&task_id, "task_id"))?;
    to_ffi(core_or_ffi()?.transfers.remove_task(&task_id))
}

/// Clears all completed, failed, and cancelled transfer records.
pub async fn clear_transfers() -> Result<(), String> {
    to_ffi(core_or_ffi()?.transfers.clear_terminal_tasks())
}

/// Streams progress events to Dart.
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

/// Sorts file entries using Windows Explorer-style natural + locale-aware
/// collation (ICU4X: numeric ordering + Chinese Pinyin / native locale rules).
#[flutter_rust_bridge::frb(sync)]
pub fn sort_file_entries(
    mut entries: Vec<FileEntry>,
    sort_by: String,
    ascending: bool,
    locale: Option<String>,
) -> Vec<FileEntry> {
    crate::models::sorter::sort_entries_in_place(
        &mut entries,
        &sort_by,
        ascending,
        locale.as_deref(),
    );
    entries
}

/// Resolves a lightweight local cover image (`folder.jpg`, `poster.jpg`,
/// `cover.png`, `backdrop.jpg`, `fanart.jpg`) inside `dir_path` without any
/// external scraping. Checks SQLite `dir_cache` first; falls back to one
/// cached `list_dir` peek if unseen.
pub async fn resolve_folder_cover(
    server_id: String,
    dir_path: String,
) -> Result<Option<String>, String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        let norm_path = normalize_virtual_path(&dir_path);
        let core = core()?;

        let entries = match core
            .db
            .get_dir_cache(&server_id, &norm_path, now_ms(), None)?
        {
            Some(cached) => cached.entries,
            None => {
                let provider = core.provider_for(&server_id).await?;
                let folder_pw = core
                    .db
                    .get_folder_password_for_path(&server_id, &norm_path)?;
                let page = provider
                    .list_dir(&norm_path, 1, 50, false, folder_pw.as_deref())
                    .await?;
                let _ = core.db.put_dir_cache(
                    &server_id,
                    &norm_path,
                    &page.entries,
                    page.total,
                    now_ms(),
                );
                page.entries
            }
        };

        let Some(cover) = crate::models::detect_folder_cover(&entries) else {
            return Ok(None);
        };
        if let Some(thumb) = cover.thumb_url.as_ref().filter(|u| !u.is_empty()) {
            return Ok(Some(thumb.clone()));
        }
        let allow_insecure_tls = core
            .db
            .get_server(&server_id)?
            .map(|s| s.allow_insecure_tls)
            .unwrap_or(false);
        let provider = core.provider_for(&server_id).await?;
        let folder_pw = core
            .db
            .get_folder_password_for_path(&server_id, &cover.path)?;
        let resolved = provider
            .resolve_stream(&cover.path, folder_pw.as_deref())
            .await?;
        let resolver = Arc::new(ProviderStreamResolver {
            provider,
            path: cover.path.clone(),
            password: folder_pw,
        });
        let url = core
            .proxy
            .register_passthrough_stream(resolved, Some(resolver), allow_insecure_tls)
            .await;
        Ok(Some(url))
    })
    .await
}
