//! Destination collision probing and unique rename suggestion.

use super::normalize_transfer_dir;
use crate::api_domain::{core, require_id};
use crate::error::{CoreError, CoreResult};
use crate::models::{
    join_virtual_path, suggest_unique_name, validate_entry_name, FileEntry, TransferConflictInfo,
    LOCAL_SERVER_ID,
};

/// Probes destination collisions before executing a copy, move, paste,
/// split-pane transfer, or upload.
pub(crate) async fn probe_transfer_conflicts(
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
    for name in &names {
        validate_entry_name(name)?;
    }
    let core = core()?;
    let src_norm = normalize_transfer_dir(&src_server_id, &src_dir)?;
    let dst_norm = normalize_transfer_dir(&dst_server_id, &dst_dir)?;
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
                    let dst_size = if dst_is_dir {
                        0
                    } else {
                        i64::try_from(meta.len()).unwrap_or(i64::MAX)
                    };
                    let dst_modified_at = meta
                        .modified()
                        .ok()
                        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
                        .and_then(|d| i64::try_from(d.as_secs()).ok())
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
