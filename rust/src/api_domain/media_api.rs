//! Media proxy URLs, archive peeking/extraction, folder cover resolution, playback progress,
//! and smart external-app launch targets.

use std::sync::Arc;
use std::time::Instant;

use crate::api_domain::fs_api::DIR_CACHE_TTL_MS;
use crate::api_domain::{core, require_id, ProviderStreamResolver};
use crate::archive::{extract_zip_entry, peek_zip_entries, ArchiveEntry};
use crate::error::{CoreError, CoreResult};
use crate::models::{
    detect_folder_cover, infer_mime_type, join_virtual_path, validate_virtual_path,
    ArchiveEntryInfo, ExternalLaunchTarget, FileEntry, PlaybackProgress, ResolvedStream,
    ServerType, LOCAL_SERVER_ID,
};
use crate::state::{AppCore, CachedArchive};
use crate::storage::local::validate_local_virtual_path;
use crate::transfer::manager::now_ms;

fn validate_media_path(server_id: &str, raw: &str) -> CoreResult<String> {
    if server_id == LOCAL_SERVER_ID {
        validate_local_virtual_path(raw)
    } else {
        validate_virtual_path(raw)
    }
}

pub(crate) async fn resolve_proxied_url(
    server_id: String,
    path: String,
    password: Option<String>,
    passthrough: bool,
) -> CoreResult<String> {
    require_id(&server_id, "server_id")?;
    let core = core()?;
    let normalized = validate_media_path(&server_id, &path)?;
    let sid_r = server_id.clone();
    let norm_r = normalized.clone();
    let explicit_pwd = password.filter(|p| !p.is_empty());
    let (effective_password, allow_insecure_tls) = core
        .db
        .run_blocking(move |db| {
            let pwd = match explicit_pwd {
                Some(p) => Some(p),
                None => db.get_folder_password_for_path(&sid_r, &norm_r)?,
            };
            let insecure = db.get_server(&sid_r)?.is_some_and(|s| s.allow_insecure_tls);
            Ok((pwd, insecure))
        })
        .await?;
    let provider = core.provider_for(&server_id).await?;
    let resolved = provider
        .resolve_stream(&normalized, effective_password.as_deref())
        .await?;
    let is_text_sub = passthrough && crate::proxy::is_text_subtitle_path(&normalized);
    let resolver = Arc::new(ProviderStreamResolver {
        provider,
        path: normalized,
        password: effective_password,
    });
    if is_text_sub {
        Ok(core
            .proxy
            .register_subtitle_text_stream(resolved, Some(resolver), allow_insecure_tls)
            .await)
    } else if passthrough {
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

async fn get_or_peek_archive(
    core: &Arc<AppCore>,
    server_id: &str,
    normalized: &str,
    password: Option<String>,
) -> CoreResult<CachedArchive> {
    if let Some(cached) = core.get_cached_archive(server_id, normalized).await {
        return Ok(cached);
    }
    let sid_r = server_id.to_string();
    let norm_r = normalized.to_string();
    let explicit_pwd = password.filter(|p| !p.is_empty());
    let (effective_password, allow_insecure_tls) = core
        .db
        .run_blocking(move |db| {
            let pwd = match explicit_pwd {
                Some(p) => Some(p),
                None => db.get_folder_password_for_path(&sid_r, &norm_r)?,
            };
            let insecure = db.get_server(&sid_r)?.is_some_and(|s| s.allow_insecure_tls);
            Ok((pwd, insecure))
        })
        .await?;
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
        cached_at: Instant::now(),
    };
    core.put_cached_archive(server_id, normalized, cached.clone())
        .await;
    Ok(cached)
}

pub(crate) async fn peek_archive(
    server_id: String,
    remote_path: String,
    password: Option<String>,
) -> CoreResult<Vec<ArchiveEntryInfo>> {
    require_id(&server_id, "server_id")?;
    let core = core()?;
    let normalized = validate_media_path(&server_id, &remote_path)?;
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
}

pub(crate) async fn extract_archive_entry(
    server_id: String,
    remote_path: String,
    entry_name: String,
    password: Option<String>,
) -> CoreResult<Vec<u8>> {
    require_id(&server_id, "server_id")?;
    let core = core()?;
    let normalized = validate_media_path(&server_id, &remote_path)?;
    let was_cached = core
        .get_cached_archive(&server_id, &normalized)
        .await
        .is_some();
    let cached = get_or_peek_archive(&core, &server_id, &normalized, password.clone()).await?;
    let target: ArchiveEntry = cached
        .entries
        .into_iter()
        .find(|e| e.name == entry_name)
        .ok_or_else(|| CoreError::NotFound(format!("archive entry {entry_name}")))?;
    match extract_zip_entry(&core.http, &cached.proxied_stream, &target).await {
        Ok(bytes) => Ok(bytes),
        Err(first_err) if was_cached => {
            core.invalidate_archive_cache_prefix(&server_id, &normalized)
                .await;
            let fresh = get_or_peek_archive(&core, &server_id, &normalized, password).await?;
            let fresh_target: ArchiveEntry = fresh
                .entries
                .into_iter()
                .find(|e| e.name == entry_name)
                .ok_or_else(|| CoreError::NotFound(format!("archive entry {entry_name}")))?;
            extract_zip_entry(&core.http, &fresh.proxied_stream, &fresh_target)
                .await
                .map_err(|_| first_err)
        }
        Err(err) => Err(err),
    }
}

pub(crate) async fn save_playback_progress(mut progress: PlaybackProgress) -> CoreResult<()> {
    require_id(&progress.server_id, "server_id")?;
    progress.remote_path = validate_media_path(&progress.server_id, &progress.remote_path)?;
    progress.cover_path = crate::db::repository::normalize_playback_cover_path(
        &progress.server_id,
        progress.cover_path.as_deref(),
    )?;
    if progress.updated_at <= 0 {
        progress.updated_at = now_ms();
    }
    let core = core()?;
    core.db
        .run_blocking(move |db| db.save_playback_progress(&progress))
        .await
}

pub(crate) async fn get_playback_progress(
    server_id: String,
    remote_path: String,
) -> CoreResult<Option<PlaybackProgress>> {
    require_id(&server_id, "server_id")?;
    let normalized = validate_media_path(&server_id, &remote_path)?;
    let core = core()?;
    core.db
        .run_blocking(move |db| db.get_playback_progress(&server_id, &normalized))
        .await
}

pub(crate) async fn list_recent_playback_progress(
    server_id: String,
    limit: i32,
) -> CoreResult<Vec<PlaybackProgress>> {
    require_id(&server_id, "server_id")?;
    let core = core()?;
    let cap = usize::try_from(limit.clamp(1, 50)).unwrap_or(50);
    core.db
        .run_blocking(move |db| db.list_recent_playback_progress(&server_id, cap))
        .await
}

pub(crate) async fn resolve_folder_cover(
    server_id: String,
    dir_path: String,
) -> CoreResult<Option<String>> {
    require_id(&server_id, "server_id")?;
    let norm_path = validate_media_path(&server_id, &dir_path)?;
    let core = core()?;
    if core.has_recent_cover_miss(&server_id, &norm_path).await {
        return Ok(None);
    }

    let provider = core.provider_for(&server_id).await?;
    let (folder_pw, cached_opt, allow_insecure_tls) = if server_id == LOCAL_SERVER_ID {
        (None, None, false)
    } else {
        let sid = server_id.clone();
        let np = norm_path.clone();
        let ts = now_ms();
        core.db
            .run_blocking(move |db| {
                let pw = db.get_folder_password_for_path(&sid, &np)?;
                let cached = db.get_dir_cache(&sid, &np, ts, Some(DIR_CACHE_TTL_MS))?;
                let insecure = db.get_server(&sid)?.is_some_and(|s| s.allow_insecure_tls);
                Ok((pw, cached, insecure))
            })
            .await?
    };

    let mut cover_entry: Option<FileEntry> = None;
    let mut needs_scan = true;
    let mut truncated = false;

    if let Some(cached) = cached_opt {
        let cached_len = i64::try_from(cached.entries.len()).unwrap_or(i64::MAX);
        if let Some(found) = detect_folder_cover(&cached.entries) {
            cover_entry = Some(found.clone());
            needs_scan = false;
        } else if cached_len >= cached.total && cached.total >= 0 {
            needs_scan = false;
        } else {
            truncated = true;
        }
    }

    if needs_scan {
        // Capture directory invalidation generation BEFORE fetching so a concurrent
        // delete/rename/refresh cannot have its cache invalidated and then clobbered.
        let fetch_start_gen = core
            .current_dir_cache_generation(&server_id, &norm_path)
            .await;
        let page = provider
            .list_dir(&norm_path, 1, 200, false, folder_pw.as_deref())
            .await?;
        let entries_len = i64::try_from(page.entries.len()).unwrap_or(i64::MAX);
        let is_complete = !page.has_more && entries_len >= page.total;
        if server_id != LOCAL_SERVER_ID
            && is_complete
            && core
                .current_dir_cache_generation(&server_id, &norm_path)
                .await
                == fetch_start_gen
        {
            let sid = server_id.clone();
            let np = norm_path.clone();
            let entries_w = page.entries.clone();
            let total_w = page.total;
            let ts = now_ms();
            let _ = core
                .db
                .run_blocking(move |db| db.put_dir_cache(&sid, &np, &entries_w, total_w, ts))
                .await;
        }
        if let Some(found) = detect_folder_cover(&page.entries) {
            cover_entry = Some(found.clone());
        } else if !is_complete {
            truncated = true;
        }
    }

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
            let candidate_path = join_virtual_path(&norm_path, candidate);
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
    if !allow_insecure_tls {
        if let Some(thumb) = cover
            .thumb_url
            .as_ref()
            .filter(|u| u.starts_with("http://") || u.starts_with("https://"))
        {
            return Ok(Some(thumb.clone()));
        }
    }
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
}

pub(crate) async fn resolve_external_launch_target(
    server_id: String,
    path: String,
    password: Option<String>,
) -> CoreResult<ExternalLaunchTarget> {
    require_id(&server_id, "server_id")?;
    let normalized = validate_media_path(&server_id, &path)?;
    let mime_type = infer_mime_type(&normalized);

    if server_id == LOCAL_SERVER_ID {
        let fs_path = crate::storage::local::local_virtual_to_fs_path(&normalized);
        let size = tokio::fs::metadata(&fs_path)
            .await
            .ok()
            .and_then(|m| i64::try_from(m.len()).ok())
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
    let sid_r = server_id.clone();
    let norm_r = normalized.clone();
    let explicit_pwd = password.filter(|p| !p.is_empty());
    let (server_cfg, effective_password) = core
        .db
        .run_blocking(move |db| {
            let cfg = db.get_server(&sid_r)?;
            let pwd = match explicit_pwd {
                Some(p) => Some(p),
                None => db.get_folder_password_for_path(&sid_r, &norm_r)?,
            };
            Ok((cfg, pwd))
        })
        .await?;
    let allow_insecure_tls = server_cfg.as_ref().is_some_and(|s| s.allow_insecure_tls);
    let provider_label = match server_cfg.as_ref().map(|s| s.server_type) {
        Some(ServerType::WebDav) => "WebDAV".to_string(),
        _ => "OpenList".to_string(),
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
}
