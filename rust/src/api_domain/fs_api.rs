//! Directory browsing (SWR cache), search, file mutations, sorting, and cache management.

use std::sync::Arc;

use crate::api_domain::{core, require_id};
use crate::error::{CoreError, CoreResult};
use crate::models::*;
use crate::transfer::manager::now_ms;

/// Freshness window for the first page of a directory listing (60 seconds).
pub(crate) const DIR_CACHE_TTL_MS: i64 = 60_000;

/// Maximum age for serving stale directory cache while revalidating in background (24 hours).
const DIR_CACHE_STALE_TTL_MS: i64 = 24 * 60 * 60 * 1_000;

pub async fn list_directory(
    server_id: String,
    path: String,
    page: i32,
    per_page: i32,
    refresh: bool,
    password: Option<String>,
) -> CoreResult<DirPage> {
    require_id(&server_id, "server_id")?;
    let core = core()?;
    let normalized = normalize_virtual_path(&path);
    let page = page.max(1);
    if server_id == LOCAL_SERVER_ID {
        if refresh {
            core.refresh_local_roots();
            core.invalidate_cover_misses_prefix(LOCAL_SERVER_ID, &normalized)
                .await;
            core.invalidate_archive_cache_prefix(LOCAL_SERVER_ID, &normalized)
                .await;
        }
        let provider = core.provider_for(LOCAL_SERVER_ID).await?;
        return provider
            .list_dir(&normalized, page, per_page, true, None)
            .await;
    }
    if refresh && page == 1 {
        // Manual refresh penetrates negative cover misses, child-folder cover listings,
        // and any cached remote archive indexes under this directory.
        core.bump_dir_cache_generation(&server_id, &normalized)
            .await;
        core.invalidate_cover_misses_prefix(&server_id, &normalized)
            .await;
        core.invalidate_archive_cache_prefix(&server_id, &normalized)
            .await;
        let sid_c = server_id.clone();
        let norm_c = normalized.clone();
        let _ = core
            .db
            .run_blocking(move |db| db.invalidate_direct_children_dir_cache(&sid_c, &norm_c))
            .await;
    }
    let explicit_password = password.filter(|p| !p.is_empty());
    let effective_password = match &explicit_password {
        Some(pwd) => Some(pwd.clone()),
        None => {
            let sid = server_id.clone();
            let norm = normalized.clone();
            core.db
                .run_blocking(move |db| db.get_folder_password_for_path(&sid, &norm))
                .await?
        }
    };

    if !refresh && page == 1 && explicit_password.is_none() {
        let now = now_ms();
        let cache_satisfies = |row: &crate::db::repository::DirCacheRow| -> bool {
            if per_page <= 0 {
                (row.entries.len() as i64) >= row.total
            } else {
                let needed = row.total.min(i64::from(per_page));
                (row.entries.len() as i64) >= needed
            }
        };
        let sid_r = server_id.clone();
        let norm_r = normalized.clone();
        if let Some(row) = core
            .db
            .run_blocking(move |db| {
                db.get_dir_cache(&sid_r, &norm_r, now, Some(DIR_CACHE_STALE_TTL_MS))
            })
            .await?
        {
            if cache_satisfies(&row) {
                let age = now.saturating_sub(row.fetched_at);
                if age <= DIR_CACHE_TTL_MS {
                    return Ok(row.to_dir_page(page, per_page));
                }
                if core.try_start_swr(&server_id, &normalized).await {
                    let swr_start_gen = core
                        .current_dir_cache_generation(&server_id, &normalized)
                        .await;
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
                                // Discard stale SWR results if any mutation or refresh invalidated
                                // this directory while the background fetch was in flight.
                                let current_gen =
                                    core_bg.current_dir_cache_generation(&sid, &dir).await;
                                if current_gen == swr_start_gen {
                                    let updated_at = now_ms();
                                    let sid_w = sid.clone();
                                    let dir_w = dir.clone();
                                    let entries_w = fresh.entries;
                                    let total_w = fresh.total;
                                    if core_bg
                                        .db
                                        .run_blocking(move |db| {
                                            db.put_dir_cache(
                                                &sid_w, &dir_w, &entries_w, total_w, updated_at,
                                            )
                                        })
                                        .await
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
                        }
                        core_bg.finish_swr(&sid, &dir).await;
                    });
                }
                return Ok(row.to_dir_page(page, per_page));
            }
        }
    }

    let fetch_start_gen = core
        .current_dir_cache_generation(&server_id, &normalized)
        .await;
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
                let sid_w = server_id.clone();
                let norm_w = normalized.clone();
                let ts = now_ms();
                let _ = core
                    .db
                    .run_blocking(move |db| db.save_folder_password(&sid_w, &norm_w, &pwd, ts))
                    .await;
            }
            if page == 1
                && core
                    .current_dir_cache_generation(&server_id, &normalized)
                    .await
                    == fetch_start_gen
            {
                let sid_w = server_id.clone();
                let norm_w = normalized.clone();
                let entries_w = dir_page.entries.clone();
                let total_w = dir_page.total;
                let ts = now_ms();
                core.db
                    .run_blocking(move |db| {
                        db.put_dir_cache(&sid_w, &norm_w, &entries_w, total_w, ts)
                    })
                    .await?;
            }
            Ok(dir_page)
        }
        Err(CoreError::PasswordRequired(path)) => {
            let sid_w = server_id.clone();
            let path_w = path.clone();
            let _ = core
                .db
                .run_blocking(move |db| db.invalidate_dir_cache(&sid_w, Some(&path_w)))
                .await;
            Err(CoreError::PasswordRequired(path))
        }
        Err(other) => Err(other),
    }
}

pub async fn search_files(
    server_id: String,
    parent: String,
    keyword: String,
    page: i32,
    per_page: i32,
) -> CoreResult<DirPage> {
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
}

pub async fn create_folder(server_id: String, path: String) -> CoreResult<()> {
    require_id(&server_id, "server_id")?;
    if path
        .replace('\\', "/")
        .split('/')
        .any(|seg| seg == "." || seg == "..")
    {
        return Err(CoreError::InvalidArgument(
            "folder path must not contain '.' or '..' segments".into(),
        ));
    }
    let target = normalize_virtual_path(&path);
    if target == "/" {
        return Err(CoreError::InvalidArgument(
            "folder path must not be root '/'".into(),
        ));
    }
    let core = core()?;
    let provider = core.provider_for(&server_id).await?;
    provider.mkdir(&target).await?;
    let parent = parent_virtual_path(&target);
    core.bump_dir_cache_generation(&server_id, &parent).await;
    core.invalidate_cover_misses_prefix(&server_id, &parent)
        .await;
    core.db
        .run_blocking(move |db| db.invalidate_dir_cache(&server_id, Some(&parent)))
        .await
}

pub async fn rename_item(server_id: String, path: String, new_name: String) -> CoreResult<()> {
    require_id(&server_id, "server_id")?;
    let cleaned_name = new_name.trim();
    crate::storage::local::validate_entry_name(cleaned_name)?;
    let core = core()?;
    let provider = core.provider_for(&server_id).await?;
    let target = normalize_virtual_path(&path);
    provider.rename(&target, cleaned_name).await?;
    let parent = parent_virtual_path(&target);
    let renamed = join_virtual_path(&parent, cleaned_name);
    core.bump_dir_cache_generation(&server_id, &parent).await;
    core.bump_dir_cache_generation(&server_id, &target).await;
    core.bump_dir_cache_generation(&server_id, &renamed).await;
    core.invalidate_cover_misses_prefix(&server_id, &parent)
        .await;
    core.invalidate_archive_cache_prefix(&server_id, &target)
        .await;
    core.invalidate_archive_cache_prefix(&server_id, &renamed)
        .await;
    core.db
        .run_blocking(move |db| {
            let _ = db.migrate_playback_progress_subtree(&server_id, &target, &renamed);
            db.invalidate_dir_cache(&server_id, Some(&parent))?;
            db.invalidate_dir_cache_subtree(&server_id, &target)?;
            db.invalidate_dir_cache_subtree(&server_id, &renamed)
        })
        .await
}

pub async fn delete_items(
    server_id: String,
    dir_path: String,
    names: Vec<String>,
) -> CoreResult<()> {
    require_id(&server_id, "server_id")?;
    if names.is_empty() {
        return Ok(());
    }
    for name in &names {
        crate::storage::local::validate_entry_name(name)?;
    }
    let core = core()?;
    let provider = core.provider_for(&server_id).await?;
    let dir = normalize_virtual_path(&dir_path);
    provider.delete(&dir, &names).await?;
    core.bump_dir_cache_generation(&server_id, &dir).await;
    core.invalidate_cover_misses_prefix(&server_id, &dir).await;
    let deleted_paths: Vec<String> = names
        .iter()
        .map(|name| join_virtual_path(&dir, name))
        .collect();
    for p in &deleted_paths {
        core.bump_dir_cache_generation(&server_id, p).await;
        core.invalidate_archive_cache_prefix(&server_id, p).await;
    }
    core.db
        .run_blocking(move |db| {
            db.invalidate_dir_cache(&server_id, Some(&dir))?;
            for p in &deleted_paths {
                let _ = db.delete_playback_progress_subtree(&server_id, p);
                db.invalidate_dir_cache_subtree(&server_id, p)?;
            }
            Ok(())
        })
        .await
}

pub async fn copy_items(
    server_id: String,
    src_dir: String,
    dst_dir: String,
    names: Vec<String>,
) -> CoreResult<()> {
    require_id(&server_id, "server_id")?;
    if names.is_empty() {
        return Ok(());
    }
    for name in &names {
        crate::storage::local::validate_entry_name(name)?;
    }
    let core = core()?;
    let provider = core.provider_for(&server_id).await?;
    let src = normalize_virtual_path(&src_dir);
    let dst = normalize_virtual_path(&dst_dir);
    provider.copy_items(&src, &dst, &names).await?;
    core.bump_dir_cache_generation(&server_id, &dst).await;
    core.invalidate_cover_misses_prefix(&server_id, &dst).await;
    let dst_paths: Vec<String> = names
        .iter()
        .map(|name| join_virtual_path(&dst, name))
        .collect();
    for p in &dst_paths {
        core.bump_dir_cache_generation(&server_id, p).await;
        core.invalidate_archive_cache_prefix(&server_id, p).await;
    }
    core.db
        .run_blocking(move |db| {
            db.invalidate_dir_cache(&server_id, Some(&dst))?;
            for p in &dst_paths {
                db.invalidate_dir_cache_subtree(&server_id, p)?;
            }
            Ok(())
        })
        .await
}

pub async fn move_items(
    server_id: String,
    src_dir: String,
    dst_dir: String,
    names: Vec<String>,
) -> CoreResult<()> {
    require_id(&server_id, "server_id")?;
    if names.is_empty() {
        return Ok(());
    }
    for name in &names {
        crate::storage::local::validate_entry_name(name)?;
    }
    let core = core()?;
    let provider = core.provider_for(&server_id).await?;
    let src = normalize_virtual_path(&src_dir);
    let dst = normalize_virtual_path(&dst_dir);
    provider.move_items(&src, &dst, &names).await?;
    core.bump_dir_cache_generation(&server_id, &src).await;
    core.bump_dir_cache_generation(&server_id, &dst).await;
    core.invalidate_cover_misses_prefix(&server_id, &src).await;
    core.invalidate_cover_misses_prefix(&server_id, &dst).await;
    let pairs: Vec<(String, String)> = names
        .iter()
        .map(|name| (join_virtual_path(&src, name), join_virtual_path(&dst, name)))
        .collect();
    for (s, d) in &pairs {
        core.bump_dir_cache_generation(&server_id, s).await;
        core.bump_dir_cache_generation(&server_id, d).await;
        core.invalidate_archive_cache_prefix(&server_id, s).await;
        core.invalidate_archive_cache_prefix(&server_id, d).await;
    }
    core.db
        .run_blocking(move |db| {
            db.invalidate_dir_cache(&server_id, Some(&src))?;
            db.invalidate_dir_cache(&server_id, Some(&dst))?;
            for (s, d) in &pairs {
                let _ = db.migrate_playback_progress_subtree(&server_id, s, d);
                db.invalidate_dir_cache_subtree(&server_id, s)?;
                db.invalidate_dir_cache_subtree(&server_id, d)?;
            }
            Ok(())
        })
        .await
}

pub async fn get_cache_stats() -> CoreResult<CacheStats> {
    let core = core()?;
    let (dir_cache_entries, dir_cache_bytes) =
        core.db.run_blocking(|db| db.dir_cache_stats()).await?;
    let archive_cache_entries = core.archive_cache_len().await;
    Ok(CacheStats {
        dir_cache_entries,
        dir_cache_bytes,
        archive_cache_entries,
    })
}

pub async fn clear_dir_cache() -> CoreResult<i64> {
    let core = core()?;
    core.bump_all_dir_cache_generations().await;
    core.clear_all_cover_misses().await;
    core.db.run_blocking(|db| db.clear_all_dir_cache()).await
}

pub async fn clear_archive_cache() -> CoreResult<i64> {
    let core = core()?;
    Ok(core.clear_archive_cache().await)
}
