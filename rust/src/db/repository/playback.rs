use rusqlite::{params, OptionalExtension};

use super::escape_like;
use crate::db::Database;
use crate::error::{CoreError, CoreResult};
use crate::models::{
    normalize_virtual_path, validate_virtual_path, PlaybackProgress, LOCAL_SERVER_ID,
};
use crate::storage::local::{normalize_local_virtual_path, validate_local_virtual_path};

/// Returns `true` if `trimmed` looks like an HTTP/URI scheme (such as an expiring
/// signed `thumb_url`, loopback proxy URL, or `data:` URI) rather than a virtual path.
fn looks_like_uri_or_url(trimmed: &str) -> bool {
    let lower = trimmed.to_ascii_lowercase();
    if lower.starts_with("http://")
        || lower.starts_with("https://")
        || lower.starts_with("file://")
        || lower.starts_with("local://")
        || lower.starts_with("content://")
        || lower.starts_with("data:")
        || lower.starts_with("blob:")
    {
        return true;
    }
    if let Some((scheme, _)) = trimmed.split_once("://") {
        let mut chars = scheme.chars();
        if let Some(first) = chars.next() {
            if first.is_ascii_alphabetic()
                && scheme.len() >= 2
                && chars.all(|c| c.is_ascii_alphanumeric() || matches!(c, '+' | '-' | '.'))
            {
                return true;
            }
        }
    }
    false
}

/// Validates and normalizes an optional playback `cover_path`.
///
/// Rejects NUL bytes, root `"/"`, and URL/URI values (`http://`, `https://`,
/// loopback proxy URLs, `local://`, `file://`, `data:`, etc.) so ephemeral
/// signed thumbnails can never be persisted in SQLite.
pub fn normalize_playback_cover_path(
    server_id: &str,
    raw: Option<&str>,
) -> CoreResult<Option<String>> {
    let Some(candidate) = raw else {
        return Ok(None);
    };
    if candidate.contains('\0') {
        return Err(CoreError::InvalidArgument(
            "cover_path must not contain NUL bytes".to_string(),
        ));
    }
    let trimmed = candidate.trim();
    if trimmed.is_empty() {
        return Ok(None);
    }
    if looks_like_uri_or_url(trimmed) {
        return Err(CoreError::InvalidArgument(
            "cover_path must be a virtual path, not a URL".to_string(),
        ));
    }
    let normalized = if server_id == LOCAL_SERVER_ID {
        validate_local_virtual_path(candidate)?
    } else {
        validate_virtual_path(candidate)?
    };
    if normalized == "/" {
        return Err(CoreError::InvalidArgument(
            "cover_path must point to a file, not '/'".to_string(),
        ));
    }
    Ok(Some(normalized))
}

fn normalize_subtree_path(server_id: &str, path: &str) -> String {
    if server_id == LOCAL_SERVER_ID {
        normalize_local_virtual_path(path)
    } else {
        normalize_virtual_path(path)
    }
}

fn rewrite_subtree_path(path: &str, old_norm: &str, new_norm: &str) -> Option<String> {
    if path == old_norm {
        return Some(new_norm.to_string());
    }
    let rest = path.strip_prefix(old_norm)?;
    if rest.starts_with('/') {
        Some(format!("{new_norm}{rest}"))
    } else {
        None
    }
}

impl Database {
    /// Upserts the resume position of a played file (supports both remote sites and `__local__`).
    pub fn save_playback_progress(&self, progress: &PlaybackProgress) -> CoreResult<()> {
        let normalized_cover =
            normalize_playback_cover_path(&progress.server_id, progress.cover_path.as_deref())?;
        if progress.server_id == LOCAL_SERVER_ID {
            return self.with_conn(|conn| {
                conn.execute(
                    "INSERT INTO local_playback_progress
                        (remote_path, position_ms, duration_ms, updated_at, cover_path)
                     VALUES (?1, ?2, ?3, ?4, ?5)
                     ON CONFLICT(remote_path) DO UPDATE SET
                        position_ms = excluded.position_ms,
                        duration_ms = excluded.duration_ms,
                        updated_at = excluded.updated_at,
                        cover_path = COALESCE(excluded.cover_path, local_playback_progress.cover_path)",
                    params![
                        progress.remote_path,
                        progress.position_ms,
                        progress.duration_ms,
                        progress.updated_at,
                        normalized_cover,
                    ],
                )?;
                Ok(())
            });
        }
        self.with_conn(|conn| {
            conn.execute(
                "INSERT INTO playback_progress
                    (server_id, remote_path, position_ms, duration_ms, updated_at, cover_path)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                 ON CONFLICT(server_id, remote_path) DO UPDATE SET
                    position_ms = excluded.position_ms,
                    duration_ms = excluded.duration_ms,
                    updated_at = excluded.updated_at,
                    cover_path = COALESCE(excluded.cover_path, playback_progress.cover_path)",
                params![
                    progress.server_id,
                    progress.remote_path,
                    progress.position_ms,
                    progress.duration_ms,
                    progress.updated_at,
                    normalized_cover,
                ],
            )?;
            Ok(())
        })
    }

    /// Reads the resume position of a file (supports both remote sites and `__local__`).
    pub fn get_playback_progress(
        &self,
        server_id: &str,
        remote_path: &str,
    ) -> CoreResult<Option<PlaybackProgress>> {
        if server_id == LOCAL_SERVER_ID {
            return self.with_read_conn(|conn| {
                let found = conn
                    .query_row(
                        "SELECT remote_path, position_ms, duration_ms, updated_at, cover_path
                         FROM local_playback_progress WHERE remote_path = ?1",
                        params![remote_path],
                        |row| {
                            Ok(PlaybackProgress {
                                server_id: LOCAL_SERVER_ID.to_string(),
                                remote_path: row.get(0)?,
                                position_ms: row.get(1)?,
                                duration_ms: row.get(2)?,
                                updated_at: row.get(3)?,
                                cover_path: row.get(4)?,
                            })
                        },
                    )
                    .optional()?;
                Ok(found)
            });
        }
        self.with_read_conn(|conn| {
            let found = conn
                .query_row(
                    "SELECT server_id, remote_path, position_ms, duration_ms, updated_at, cover_path
                     FROM playback_progress WHERE server_id = ?1 AND remote_path = ?2",
                    params![server_id, remote_path],
                    |row| {
                        Ok(PlaybackProgress {
                            server_id: row.get(0)?,
                            remote_path: row.get(1)?,
                            position_ms: row.get(2)?,
                            duration_ms: row.get(3)?,
                            updated_at: row.get(4)?,
                            cover_path: row.get(5)?,
                        })
                    },
                )
                .optional()?;
            Ok(found)
        })
    }

    /// Removes saved playback progress rows for `path` and any descendant paths
    /// (when a file or folder is deleted), and clears dangling `cover_path`
    /// references targeting the removed subtree.
    pub fn delete_playback_progress_subtree(&self, server_id: &str, path: &str) -> CoreResult<()> {
        let norm = normalize_subtree_path(server_id, path);
        let like_pattern = if norm == "/" {
            "/%".to_string()
        } else {
            format!("{}/%", escape_like(&norm))
        };
        if server_id == LOCAL_SERVER_ID {
            return self.with_conn(|conn| {
                let tx = conn.unchecked_transaction()?;
                tx.execute(
                    "DELETE FROM local_playback_progress
                     WHERE remote_path = ?1 OR remote_path LIKE ?2 ESCAPE '\\'",
                    params![norm, like_pattern],
                )?;
                tx.execute(
                    "UPDATE local_playback_progress
                     SET cover_path = NULL
                     WHERE cover_path = ?1 OR cover_path LIKE ?2 ESCAPE '\\'",
                    params![norm, like_pattern],
                )?;
                tx.commit()?;
                Ok(())
            });
        }
        self.with_conn(|conn| {
            let tx = conn.unchecked_transaction()?;
            tx.execute(
                "DELETE FROM playback_progress
                 WHERE server_id = ?1
                   AND (remote_path = ?2 OR remote_path LIKE ?3 ESCAPE '\\')",
                params![server_id, norm, like_pattern],
            )?;
            tx.execute(
                "UPDATE playback_progress
                 SET cover_path = NULL
                 WHERE server_id = ?1
                   AND (cover_path = ?2 OR cover_path LIKE ?3 ESCAPE '\\')",
                params![server_id, norm, like_pattern],
            )?;
            tx.commit()?;
            Ok(())
        })
    }

    /// Migrates saved playback progress rows from `old_path` (and its descendants)
    /// to `new_path` when a file or folder is renamed or moved within the same site,
    /// preserving `cover_path` and rewriting its prefix whenever it lies inside
    /// the moved subtree.
    pub fn migrate_playback_progress_subtree(
        &self,
        server_id: &str,
        old_path: &str,
        new_path: &str,
    ) -> CoreResult<()> {
        let old_norm = normalize_subtree_path(server_id, old_path);
        let new_norm = normalize_subtree_path(server_id, new_path);
        if old_norm == new_norm || old_norm == "/" {
            return Ok(());
        }
        let like_pattern = format!("{}/%", escape_like(&old_norm));
        self.with_conn(|conn| {
            let tx = conn.unchecked_transaction()?;
            if server_id == LOCAL_SERVER_ID {
                let rows: Vec<(String, i64, i64, i64, Option<String>)> = {
                    let mut stmt = tx.prepare(
                        "SELECT remote_path, position_ms, duration_ms, updated_at, cover_path
                         FROM local_playback_progress
                         WHERE remote_path = ?1 OR remote_path LIKE ?2 ESCAPE '\\'",
                    )?;
                    let collected = stmt
                        .query_map(params![old_norm, like_pattern], |row| {
                            Ok((
                                row.get(0)?,
                                row.get(1)?,
                                row.get(2)?,
                                row.get(3)?,
                                row.get(4)?,
                            ))
                        })?
                        .collect::<Result<Vec<_>, _>>()?;
                    collected
                };
                for (orig, pos, dur, updated_at, cover_path) in rows {
                    let target = rewrite_subtree_path(&orig, &old_norm, &new_norm)
                        .unwrap_or_else(|| orig.clone());
                    let migrated_cover = cover_path.map(|cover| {
                        rewrite_subtree_path(&cover, &old_norm, &new_norm).unwrap_or(cover)
                    });
                    tx.execute(
                        "DELETE FROM local_playback_progress WHERE remote_path = ?1",
                        params![orig],
                    )?;
                    tx.execute(
                        "INSERT INTO local_playback_progress
                            (remote_path, position_ms, duration_ms, updated_at, cover_path)
                         VALUES (?1, ?2, ?3, ?4, ?5)
                         ON CONFLICT(remote_path) DO UPDATE SET
                            position_ms = excluded.position_ms,
                            duration_ms = excluded.duration_ms,
                            updated_at = excluded.updated_at,
                            cover_path = COALESCE(excluded.cover_path, local_playback_progress.cover_path)",
                        params![target, pos, dur, updated_at, migrated_cover],
                    )?;
                }
                let cover_rows: Vec<(String, String)> = {
                    let mut stmt = tx.prepare(
                        "SELECT remote_path, cover_path
                         FROM local_playback_progress
                         WHERE cover_path = ?1 OR cover_path LIKE ?2 ESCAPE '\\'",
                    )?;
                    let collected = stmt
                        .query_map(params![old_norm, like_pattern], |row| {
                            Ok((row.get(0)?, row.get(1)?))
                        })?
                        .collect::<Result<Vec<_>, _>>()?;
                    collected
                };
                for (remote_path, cover) in cover_rows {
                    if let Some(updated_cover) = rewrite_subtree_path(&cover, &old_norm, &new_norm)
                    {
                        tx.execute(
                            "UPDATE local_playback_progress SET cover_path = ?1 WHERE remote_path = ?2",
                            params![updated_cover, remote_path],
                        )?;
                    }
                }
            } else {
                let rows: Vec<(String, i64, i64, i64, Option<String>)> = {
                    let mut stmt = tx.prepare(
                        "SELECT remote_path, position_ms, duration_ms, updated_at, cover_path
                         FROM playback_progress
                         WHERE server_id = ?1
                           AND (remote_path = ?2 OR remote_path LIKE ?3 ESCAPE '\\')",
                    )?;
                    let collected = stmt
                        .query_map(params![server_id, old_norm, like_pattern], |row| {
                            Ok((
                                row.get(0)?,
                                row.get(1)?,
                                row.get(2)?,
                                row.get(3)?,
                                row.get(4)?,
                            ))
                        })?
                        .collect::<Result<Vec<_>, _>>()?;
                    collected
                };
                for (orig, pos, dur, updated_at, cover_path) in rows {
                    let target = rewrite_subtree_path(&orig, &old_norm, &new_norm)
                        .unwrap_or_else(|| orig.clone());
                    let migrated_cover = cover_path.map(|cover| {
                        rewrite_subtree_path(&cover, &old_norm, &new_norm).unwrap_or(cover)
                    });
                    tx.execute(
                        "DELETE FROM playback_progress WHERE server_id = ?1 AND remote_path = ?2",
                        params![server_id, orig],
                    )?;
                    tx.execute(
                        "INSERT INTO playback_progress
                            (server_id, remote_path, position_ms, duration_ms, updated_at, cover_path)
                         VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                         ON CONFLICT(server_id, remote_path) DO UPDATE SET
                            position_ms = excluded.position_ms,
                            duration_ms = excluded.duration_ms,
                            updated_at = excluded.updated_at,
                            cover_path = COALESCE(excluded.cover_path, playback_progress.cover_path)",
                        params![server_id, target, pos, dur, updated_at, migrated_cover],
                    )?;
                }
                let cover_rows: Vec<(String, String)> = {
                    let mut stmt = tx.prepare(
                        "SELECT remote_path, cover_path
                         FROM playback_progress
                         WHERE server_id = ?1
                           AND (cover_path = ?2 OR cover_path LIKE ?3 ESCAPE '\\')",
                    )?;
                    let collected = stmt
                        .query_map(params![server_id, old_norm, like_pattern], |row| {
                            Ok((row.get(0)?, row.get(1)?))
                        })?
                        .collect::<Result<Vec<_>, _>>()?;
                    collected
                };
                for (remote_path, cover) in cover_rows {
                    if let Some(updated_cover) = rewrite_subtree_path(&cover, &old_norm, &new_norm)
                    {
                        tx.execute(
                            "UPDATE playback_progress
                             SET cover_path = ?1
                             WHERE server_id = ?2 AND remote_path = ?3",
                            params![updated_cover, server_id, remote_path],
                        )?;
                    }
                }
            }
            tx.commit()?;
            Ok(())
        })
    }

    /// Lists recently played items for `server_id` (most recent first) for TV/Mobile Continue Watching.
    pub fn list_recent_playback_progress(
        &self,
        server_id: &str,
        limit: usize,
    ) -> CoreResult<Vec<PlaybackProgress>> {
        let cap = i64::try_from(limit.clamp(1, 50)).unwrap_or(50);
        if server_id == LOCAL_SERVER_ID {
            return self.with_read_conn(|conn| {
                let mut stmt = conn.prepare(
                    "SELECT remote_path, position_ms, duration_ms, updated_at, cover_path
                     FROM local_playback_progress
                     WHERE position_ms > 0 AND LOWER(remote_path) NOT LIKE '%.epub'
                     ORDER BY updated_at DESC
                     LIMIT ?1",
                )?;
                let rows = stmt.query_map(params![cap], |row| {
                    Ok(PlaybackProgress {
                        server_id: LOCAL_SERVER_ID.to_string(),
                        remote_path: row.get(0)?,
                        position_ms: row.get(1)?,
                        duration_ms: row.get(2)?,
                        updated_at: row.get(3)?,
                        cover_path: row.get(4)?,
                    })
                })?;
                let mut out = Vec::new();
                for r in rows {
                    out.push(r?);
                }
                Ok(out)
            });
        }
        self.with_read_conn(|conn| {
            let mut stmt = conn.prepare(
                "SELECT server_id, remote_path, position_ms, duration_ms, updated_at, cover_path
                 FROM playback_progress
                 WHERE server_id = ?1 AND position_ms > 0 AND LOWER(remote_path) NOT LIKE '%.epub'
                 ORDER BY updated_at DESC
                 LIMIT ?2",
            )?;
            let rows = stmt.query_map(params![server_id, cap], |row| {
                Ok(PlaybackProgress {
                    server_id: row.get(0)?,
                    remote_path: row.get(1)?,
                    position_ms: row.get(2)?,
                    duration_ms: row.get(3)?,
                    updated_at: row.get(4)?,
                    cover_path: row.get(5)?,
                })
            })?;
            let mut out = Vec::new();
            for r in rows {
                out.push(r?);
            }
            Ok(out)
        })
    }
}
