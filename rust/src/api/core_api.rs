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

fn require_id(value: &str, label: &str) -> CoreResult<()> {
    if value.trim().is_empty() {
        return Err(CoreError::InvalidArgument(format!(
            "{label} must not be empty"
        )));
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
    ffi_async(async move {
        let provider = match AppCore::global() {
            Ok(c) => c.build_provider(&config)?,
            Err(_) => crate::storage::build_provider(&config)?,
        };
        provider.test_connection().await?;
        Ok(provider.capabilities())
    })
    .await
}

/// Returns effective permissions for a configured site (e.g. OpenList `/api/me`,
/// WebDAV `OPTIONS Allow`), or host directory writability for local storage when
/// `path` is supplied.
pub async fn get_server_permissions(
    server_id: String,
    path: Option<String>,
) -> Result<AccountPermissions, String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        let core = core()?;
        let provider = core.provider_for(&server_id).await?;
        match path.map(|p| p.trim().to_string()).filter(|p| !p.is_empty()) {
            Some(p) => {
                let normalized = normalize_virtual_path(&p);
                provider.path_permissions(&normalized).await
            }
            None => provider.permissions().await,
        }
    })
    .await
}

/// Resolves a shareable remote link (e.g. OpenList signed `raw_url`).
pub async fn resolve_share_link(
    server_id: String,
    path: String,
    password: Option<String>,
) -> Result<ShareLinkInfo, String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        let core = core()?;
        let normalized = normalize_virtual_path(&path);
        let provider = core.provider_for(&server_id).await?;
        let pwd = match password.filter(|p| !p.is_empty()) {
            Some(p) => Some(p),
            None => core
                .db
                .get_folder_password_for_path(&server_id, &normalized)?,
        };
        provider
            .resolve_share_link(&normalized, pwd.as_deref())
            .await
    })
    .await
}

// ------------------------------------------------------------ offline download

/// Lists server-side offline download tools available on an OpenList site.
pub async fn list_offline_download_tools(server_id: String) -> Result<Vec<String>, String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        let core = core()?;
        let provider = core.provider_for(&server_id).await?;
        provider.list_offline_download_tools().await
    })
    .await
}

/// Submits one or more URLs to server-side OpenList offline download.
pub async fn add_offline_download(
    server_id: String,
    path: String,
    urls: Vec<String>,
    tool: String,
    delete_policy: String,
) -> Result<Vec<OfflineDownloadTask>, String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        let core = core()?;
        let normalized = normalize_virtual_path(&path);
        let provider = core.provider_for(&server_id).await?;
        provider
            .add_offline_download(&normalized, &urls, &tool, &delete_policy)
            .await
    })
    .await
}

/// Lists active (`undone`) and completed (`done`) OpenList offline download tasks.
pub async fn list_offline_tasks(server_id: String) -> Result<Vec<OfflineDownloadTask>, String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        let core = core()?;
        let provider = core.provider_for(&server_id).await?;
        provider.list_offline_tasks().await
    })
    .await
}

/// Cancels an active OpenList offline download task.
pub async fn cancel_offline_task(server_id: String, tid: String) -> Result<(), String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        require_id(&tid, "tid")?;
        let core = core()?;
        let provider = core.provider_for(&server_id).await?;
        provider.cancel_offline_task(&tid).await
    })
    .await
}

/// Deletes a finished OpenList offline download task record.
pub async fn delete_offline_task(server_id: String, tid: String) -> Result<(), String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        require_id(&tid, "tid")?;
        let core = core()?;
        let provider = core.provider_for(&server_id).await?;
        provider.delete_offline_task(&tid).await
    })
    .await
}

/// Retries a failed OpenList offline download task.
pub async fn retry_offline_task(server_id: String, tid: String) -> Result<(), String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        require_id(&tid, "tid")?;
        let core = core()?;
        let provider = core.provider_for(&server_id).await?;
        provider.retry_offline_task(&tid).await
    })
    .await
}

/// Clears all completed OpenList offline download task records.
pub async fn clear_done_offline_tasks(server_id: String) -> Result<(), String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        let core = core()?;
        let provider = core.provider_for(&server_id).await?;
        provider.clear_done_offline_tasks().await
    })
    .await
}

// ----------------------------------------------------------------- browsing

/// Lists a directory page using Stale-While-Revalidate caching and automatic
/// longest-prefix folder password lookup. Local storage (`__local__`) always
/// reads directly from the host OS filesystem without SQLite dir caching.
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
        if server_id == LOCAL_SERVER_ID {
            let provider = core.provider_for(LOCAL_SERVER_ID).await?;
            return provider
                .list_dir(&normalized, page, per_page, true, None)
                .await;
        }
        let explicit_password = password.filter(|p| !p.is_empty());
        let effective_password = match &explicit_password {
            Some(pwd) => Some(pwd.clone()),
            None => core
                .db
                .get_folder_password_for_path(&server_id, &normalized)?,
        };

        if !refresh && page == 1 && explicit_password.is_none() {
            let now = now_ms();
            let cache_satisfies = |row: &crate::db::repository::DirCacheRow| -> bool {
                per_page > 0 || (row.entries.len() as i64) >= row.total
            };
            // Single SQLite read (avoids double-reading large JSON payloads on stale cache hits).
            if let Some(row) =
                core.db
                    .get_dir_cache(&server_id, &normalized, now, Some(DIR_CACHE_STALE_TTL_MS))?
            {
                if cache_satisfies(&row) {
                    let age = now.saturating_sub(row.fetched_at);
                    if age <= DIR_CACHE_TTL_MS {
                        return Ok(row.to_dir_page(page, per_page));
                    }
                    if core.try_start_swr(&server_id, &normalized).await {
                        let core_bg = Arc::clone(&core);
                        let sid = server_id.clone();
                        let dir = normalized.clone();
                        let pwd = effective_password.clone();
                        let swr_per_page = if (row.entries.len() as i64) >= row.total
                            && row.total > i64::from(per_page.max(1))
                        {
                            0
                        } else {
                            per_page
                        };
                        core.runtime.spawn(async move {
                            if let Ok(provider) = core_bg.provider_for(&sid).await {
                                if let Ok(fresh) = provider
                                    .list_dir(&dir, 1, swr_per_page, true, pwd.as_deref())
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
                    return Ok(row.to_dir_page(page, per_page));
                }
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
    forward_broadcast_to_sink(
        &core.runtime,
        core.subscribe_dir_updates(),
        core.reset_dir_stream_cancel(),
        sink,
    );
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

async fn resolve_proxied_url_inner(
    server_id: String,
    path: String,
    password: Option<String>,
    passthrough: bool,
) -> CoreResult<String> {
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
    if passthrough {
        Ok(core
            .proxy
            .register_passthrough_stream(resolved, Some(resolver), allow_insecure_tls)
            .await)
    } else {
        Ok(core
            .proxy
            .register_resolvable_stream_with_tls(resolved, resolver, allow_insecure_tls)
            .await)
    }
}

/// Resolves a playable loopback URL for a media file with transparent 401/403/410
/// link re-resolution and sliding-window read-ahead caching.
pub async fn resolve_playback_url(
    server_id: String,
    path: String,
    password: Option<String>,
) -> Result<String, String> {
    ffi_async(resolve_proxied_url_inner(server_id, path, password, false)).await
}

/// Resolves a lightweight zero-cache loopback URL for thumbnails, inline gallery
/// previews, or sidecar subtitles. Uses the isolated Passthrough session pool so
/// browsing images can never evict an active video/audio Media playback session.
pub async fn resolve_passthrough_url(
    server_id: String,
    path: String,
    password: Option<String>,
) -> Result<String, String> {
    ffi_async(resolve_proxied_url_inner(server_id, path, password, true)).await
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
        let lan_ip = crate::storage::detect_lan_ip();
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
    ffi(require_id(&task_id, "task_id"))?;
    ffi(core_or_ffi()?.transfers.pause_task(&task_id))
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
    ffi(require_id(&task_id, "task_id"))?;
    ffi(core_or_ffi()?.transfers.cancel_task(&task_id))
}

/// Deletes one transfer record from the queue/history (cancelling if active).
pub async fn remove_transfer(task_id: String) -> Result<(), String> {
    ffi(require_id(&task_id, "task_id"))?;
    ffi(core_or_ffi()?.transfers.remove_task(&task_id))
}

/// Clears all completed, failed, and cancelled transfer records.
pub async fn clear_transfers() -> Result<(), String> {
    ffi(core_or_ffi()?.transfers.clear_terminal_tasks())
}

/// Streams progress events to Dart.
pub fn subscribe_transfer_progress(sink: StreamSink<TransferProgressEvent>) -> Result<(), String> {
    let core = core_or_ffi()?;
    forward_broadcast_to_sink(
        &core.runtime,
        core.transfers.subscribe(),
        core.reset_transfer_stream_cancel(),
        sink,
    );
    Ok(())
}

// -------------------------------------------------------- playback progress

/// Discovers quick-access local folders and mounted drives/volumes on the host OS.
/// Returns the background-warmed cache from `AppCore` so the Flutter UI thread never blocks.
#[flutter_rust_bridge::frb(sync)]
pub fn list_local_roots() -> Vec<LocalRootEntry> {
    match AppCore::global() {
        Ok(c) => c.local_roots(),
        Err(_) => crate::storage::local::list_local_roots(),
    }
}

/// Unified 4-way Copy / Move router across Local, Same-Site, and Cross-Site storage:
/// - Same-site (`src == dst`): native server/local copy or move (returns empty task list).
/// - Remote -> Local: enqueues concurrent downloads (expanding folders recursively).
/// - Local -> Remote: enqueues zero-copy streaming uploads (expanding folders recursively).
/// - Remote A -> Remote B: enqueues zero-disk streaming relays (expanding folders recursively).
///
/// Cross-storage moves (`is_move == true`) strictly preserve source files until
/// destination writes succeed.
pub async fn transfer_items(
    src_server_id: String,
    src_dir: String,
    dst_server_id: String,
    dst_dir: String,
    names: Vec<String>,
    is_move: bool,
) -> Result<Vec<TransferTask>, String> {
    ffi_async(async move {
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
                    let _ = core
                        .db
                        .invalidate_dir_cache(&src_server_id, Some(&src_norm));
                    let _ = core
                        .db
                        .invalidate_dir_cache(&src_server_id, Some(&dst_norm));
                }
            } else {
                provider.copy_items(&src_norm, &dst_norm, &names).await?;
                if src_server_id != LOCAL_SERVER_ID {
                    let _ = core
                        .db
                        .invalidate_dir_cache(&src_server_id, Some(&dst_norm));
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

        // Collect flattened (src_file_vpath, dst_file_vpath) pairs while creating
        // any mirrored destination directories first. Track `known_is_dir` from
        // `list_dir` children so recursive folder expansion avoids N+1 `stat()` calls.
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
            let src_cfg = core
                .db
                .get_server(&src_server_id)?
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
            let dst_cfg = core
                .db
                .get_server(&dst_server_id)?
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
        let src_cfg = core
            .db
            .get_server(&src_server_id)?
            .ok_or_else(|| CoreError::NotFound(format!("server {src_server_id}")))?;
        let dst_cfg = core
            .db
            .get_server(&dst_server_id)?
            .ok_or_else(|| CoreError::NotFound(format!("server {dst_server_id}")))?;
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
    })
    .await
}

/// Persists the resume position of a file.
pub async fn save_playback_progress(progress: PlaybackProgress) -> Result<(), String> {
    ffi(require_id(&progress.server_id, "server_id"))?;
    if progress.server_id == LOCAL_SERVER_ID {
        return Ok(());
    }
    let mut progress = progress;
    if progress.updated_at <= 0 {
        progress.updated_at = now_ms();
    }
    ffi(core_or_ffi()?.db.save_playback_progress(&progress))
}

/// Reads the resume position of a file.
pub async fn get_playback_progress(
    server_id: String,
    remote_path: String,
) -> Result<Option<PlaybackProgress>, String> {
    ffi(require_id(&server_id, "server_id"))?;
    if server_id == LOCAL_SERVER_ID {
        return Ok(None);
    }
    ffi(core_or_ffi()?
        .db
        .get_playback_progress(&server_id, &normalize_virtual_path(&remote_path)))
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

/// Batch-classifies file/folder names into natural A–Z initial buckets
/// (Latin, Chinese Pinyin via ICU4X, Japanese Kana Romaji) or `#`.
#[flutter_rust_bridge::frb(sync)]
pub fn classify_entry_buckets(names: Vec<String>) -> Vec<String> {
    crate::models::sorter::classify_entry_buckets(&names)
}

/// Resolves a lightweight local cover image (`folder.jpg`, `poster.jpg`,
/// `cover.png`, `backdrop.jpg`, `fanart.jpg`) inside `dir_path` without any
/// external scraping. Checks SQLite `dir_cache` first; never pollutes `dir_cache`
/// with partial pages, and probes high-priority cover filenames directly via
/// `stat` when a directory listing is paginated behind subdirectories.
pub async fn resolve_folder_cover(
    server_id: String,
    dir_path: String,
) -> Result<Option<String>, String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        let norm_path = normalize_virtual_path(&dir_path);
        let core = core()?;
        if core.has_recent_cover_miss(&server_id, &norm_path).await {
            return Ok(None);
        }

        let provider = core.provider_for(&server_id).await?;
        let folder_pw = if server_id == LOCAL_SERVER_ID {
            None
        } else {
            core.db
                .get_folder_password_for_path(&server_id, &norm_path)?
        };

        let mut cover_entry: Option<FileEntry> = None;
        let mut needs_scan = true;
        let mut truncated = false;

        if server_id != LOCAL_SERVER_ID {
            if let Some(cached) = core
                .db
                .get_dir_cache(&server_id, &norm_path, now_ms(), None)?
            {
                if let Some(found) = crate::models::detect_folder_cover(&cached.entries) {
                    cover_entry = Some(found.clone());
                    needs_scan = false;
                } else if cached.entries.len() as i64 >= cached.total && cached.total >= 0 {
                    // Complete cached directory without any cover image.
                    needs_scan = false;
                } else {
                    truncated = true;
                }
            }
        }

        if needs_scan {
            let page = provider
                .list_dir(&norm_path, 1, 200, false, folder_pw.as_deref())
                .await?;
            let is_complete = !page.has_more && (page.entries.len() as i64 >= page.total);
            if server_id != LOCAL_SERVER_ID && is_complete {
                let _ = core.db.put_dir_cache(
                    &server_id,
                    &norm_path,
                    &page.entries,
                    page.total,
                    now_ms(),
                );
            }
            if let Some(found) = crate::models::detect_folder_cover(&page.entries) {
                cover_entry = Some(found.clone());
            } else if !is_complete {
                truncated = true;
            }
        }

        // If the directory listing was truncated (e.g. >200 subdirectories ahead of files),
        // directly probe standard cover filenames via lightweight `stat`.
        if cover_entry.is_none() && truncated {
            const DIRECT_PROBE_COVERS: &[&str] = &[
                "folder.jpg",
                "poster.jpg",
                "cover.jpg",
                "folder.png",
                "poster.png",
                "cover.png",
                "folder.webp",
                "poster.webp",
                "backdrop.jpg",
                "fanart.jpg",
            ];
            for candidate in DIRECT_PROBE_COVERS {
                let candidate_path = crate::models::join_virtual_path(&norm_path, candidate);
                if let Ok(entry) = provider.stat(&candidate_path, folder_pw.as_deref()).await {
                    if !entry.is_dir {
                        cover_entry = Some(entry);
                        break;
                    }
                }
            }
        }

        let Some(cover) = cover_entry else {
            core.record_cover_miss(&server_id, &norm_path).await;
            return Ok(None);
        };
        let allow_insecure_tls = if server_id == LOCAL_SERVER_ID {
            false
        } else {
            core.db
                .get_server(&server_id)?
                .map(|s| s.allow_insecure_tls)
                .unwrap_or(false)
        };
        if !allow_insecure_tls {
            if let Some(thumb) = cover
                .thumb_url
                .as_ref()
                .filter(|u| u.starts_with("http://") || u.starts_with("https://"))
            {
                return Ok(Some(thumb.clone()));
            }
        }
        // Cover lives directly inside `norm_path`, so reuse `folder_pw` without a 2nd DB query.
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

/// Returns current occupancy statistics for SQLite directory cache and in-RAM archive index cache.
pub async fn get_cache_stats() -> Result<crate::models::CacheStats, String> {
    ffi_async(async move {
        let core = core()?;
        let (dir_cache_entries, dir_cache_bytes) = core.db.dir_cache_stats()?;
        let archive_cache_entries = core.archive_cache_len().await;
        Ok(crate::models::CacheStats {
            dir_cache_entries,
            dir_cache_bytes,
            archive_cache_entries,
        })
    })
    .await
}

/// Clears all cached directory listings from SQLite `dir_cache` (preserves sites, passwords,
/// playback progress, and transfer history).
pub async fn clear_dir_cache() -> Result<i64, String> {
    ffi_async(async move {
        let core = core()?;
        core.db.clear_all_dir_cache()
    })
    .await
}

/// Clears all cached remote archive central-directory entries from RAM.
pub async fn clear_archive_cache() -> Result<i64, String> {
    ffi_async(async move {
        let core = core()?;
        Ok(core.clear_archive_cache().await)
    })
    .await
}

// -------------------------------------------------- smart external app launch

/// Resolves the optimal external-app launch strategy for `(server_id, path)`:
/// - Local files (`LOCAL_SERVER_ID`) return the native OS filesystem path directly.
/// - Remote OpenList / WebDAV items resolve the upstream stream URL + required headers,
///   marking `is_direct_passthrough = headers.is_empty()` so external video/audio players
///   can stream directly without downloading or fragile background proxying.
/// - Registers an on-demand `fallback_proxy_url` ONLY when headers/auth are required
///   (safe for Desktop external players where the OS does not freeze background processes).
pub async fn resolve_external_launch_target(
    server_id: String,
    path: String,
    password: Option<String>,
) -> Result<ExternalLaunchTarget, String> {
    ffi_async(async move {
        require_id(&server_id, "server_id")?;
        let normalized = normalize_virtual_path(&path);
        let mime_type = infer_mime_type(&normalized);

        if server_id == LOCAL_SERVER_ID {
            let fs_path = crate::storage::local::local_virtual_to_fs_path(&normalized);
            let size = tokio::fs::metadata(&fs_path)
                .await
                .map(|m| m.len() as i64)
                .unwrap_or(0);
            return Ok(ExternalLaunchTarget {
                url: fs_path.to_string_lossy().to_string(),
                headers: Vec::new(),
                is_local: true,
                is_direct_passthrough: true,
                requires_auth: false,
                mime_type,
                fallback_proxy_url: None,
                size,
                provider_label: "Local".to_string(),
            });
        }

        let core = core()?;
        let server_cfg = core.db.get_server(&server_id)?;
        let allow_insecure_tls = server_cfg
            .as_ref()
            .map(|s| s.allow_insecure_tls)
            .unwrap_or(false);
        let provider_label = match server_cfg.as_ref().map(|s| s.server_type) {
            Some(ServerType::WebDav) => "WebDAV".to_string(),
            _ => "OpenList".to_string(),
        };
        let effective_password = match password.filter(|p| !p.is_empty()) {
            Some(pwd) => Some(pwd),
            None => core
                .db
                .get_folder_password_for_path(&server_id, &normalized)?,
        };
        let provider = core.provider_for(&server_id).await?;
        let resolved = provider
            .resolve_stream(&normalized, effective_password.as_deref())
            .await?;
        let requires_auth = resolved
            .headers
            .iter()
            .any(|h| h.name.eq_ignore_ascii_case("authorization"));
        let is_direct_passthrough = resolved.headers.is_empty() && !allow_insecure_tls;
        let size = resolved.content_length.unwrap_or(0).max(0);
        let url = resolved.url.clone();
        let headers = resolved.headers.clone();

        let fallback_proxy_url = if is_direct_passthrough {
            None
        } else {
            let resolver = Arc::new(ProviderStreamResolver {
                provider,
                path: normalized,
                password: effective_password,
            });
            Some(
                core.proxy
                    .register_resolvable_stream_with_tls(resolved, resolver, allow_insecure_tls)
                    .await,
            )
        };

        Ok(ExternalLaunchTarget {
            url,
            headers,
            is_local: false,
            is_direct_passthrough,
            requires_auth,
            mime_type,
            fallback_proxy_url,
            size,
            provider_label,
        })
    })
    .await
}

// ----------------------------------------- desktop local openlist sidecar api

/// Returns the live status of the Desktop on-demand Local OpenList sidecar engine.
pub async fn get_local_openlist_status() -> Result<LocalOpenListStatus, String> {
    ffi_async(async move {
        let core = core()?;
        Ok(core.sidecar.status().await)
    })
    .await
}

/// Downloads, verifies (MD5), and installs the official OpenList binary for this Desktop host.
pub async fn install_local_openlist(
    mirror_prefix: Option<String>,
) -> Result<LocalOpenListStatus, String> {
    ffi_async(async move {
        let core = core()?;
        core.sidecar.install(mirror_prefix).await
    })
    .await
}

/// Imports a user-supplied local `openlist` executable or `.tar.gz`/`.zip` release archive.
pub async fn import_local_openlist_binary(
    source_path: String,
) -> Result<LocalOpenListStatus, String> {
    ffi_async(async move {
        let core = core()?;
        core.sidecar.import_binary(&source_path).await
    })
    .await
}

/// Starts the managed Local OpenList sidecar (bootstrapping a random admin password on first run).
pub async fn start_local_openlist() -> Result<LocalOpenListStartResult, String> {
    ffi_async(async move {
        let core = core()?;
        core.sidecar.start().await
    })
    .await
}

/// Gracefully stops the running Local OpenList sidecar process.
pub async fn stop_local_openlist() -> Result<LocalOpenListStatus, String> {
    ffi_async(async move {
        let core = core()?;
        core.sidecar.stop().await
    })
    .await
}

/// Updates sidecar preferences (`preferred_port`, `bind_lan`, `auto_start`, `mirror_prefix`),
/// smoothly restarting when network binding changes while running.
pub async fn update_local_openlist_config(
    patch: LocalOpenListConfigPatch,
) -> Result<LocalOpenListStatus, String> {
    ffi_async(async move {
        let core = core()?;
        core.sidecar.update_config(patch).await
    })
    .await
}

/// Resets the managed Local OpenList `admin` password and returns the fresh secret for OS Keychain.
pub async fn reset_local_openlist_admin_password() -> Result<String, String> {
    ffi_async(async move {
        let core = core()?;
        core.sidecar.reset_admin_password().await
    })
    .await
}

/// Stops and removes the managed Local OpenList binary (optionally clearing `data/`).
pub async fn uninstall_local_openlist(remove_data: bool) -> Result<LocalOpenListStatus, String> {
    ffi_async(async move {
        let core = core()?;
        core.sidecar.uninstall(remove_data).await
    })
    .await
}

/// Streams real-time sidecar lifecycle & download progress updates to Flutter.
pub fn subscribe_local_openlist_events(
    sink: StreamSink<LocalOpenListStatus>,
) -> Result<(), String> {
    let core = core_or_ffi()?;
    forward_broadcast_to_sink(
        &core.runtime,
        core.sidecar.subscribe(),
        core.reset_sidecar_stream_cancel(),
        sink,
    );
    Ok(())
}
