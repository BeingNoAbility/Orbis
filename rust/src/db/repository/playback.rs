use rusqlite::{params, OptionalExtension};

use super::escape_like;
use crate::db::Database;
use crate::error::CoreResult;
use crate::models::{normalize_virtual_path, PlaybackProgress, LOCAL_SERVER_ID};

impl Database {
    /// Upserts the resume position of a played file (supports both remote sites and `__local__`).
    pub fn save_playback_progress(&self, progress: &PlaybackProgress) -> CoreResult<()> {
        if progress.server_id == LOCAL_SERVER_ID {
            return self.with_conn(|conn| {
                conn.execute(
                    "INSERT INTO local_playback_progress
                        (remote_path, position_ms, duration_ms, updated_at)
                     VALUES (?1, ?2, ?3, ?4)
                     ON CONFLICT(remote_path) DO UPDATE SET
                        position_ms = excluded.position_ms,
                        duration_ms = excluded.duration_ms,
                        updated_at = excluded.updated_at",
                    params![
                        progress.remote_path,
                        progress.position_ms,
                        progress.duration_ms,
                        progress.updated_at,
                    ],
                )?;
                Ok(())
            });
        }
        self.with_conn(|conn| {
            conn.execute(
                "INSERT INTO playback_progress
                    (server_id, remote_path, position_ms, duration_ms, updated_at)
                 VALUES (?1, ?2, ?3, ?4, ?5)
                 ON CONFLICT(server_id, remote_path) DO UPDATE SET
                    position_ms = excluded.position_ms,
                    duration_ms = excluded.duration_ms,
                    updated_at = excluded.updated_at",
                params![
                    progress.server_id,
                    progress.remote_path,
                    progress.position_ms,
                    progress.duration_ms,
                    progress.updated_at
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
                        "SELECT remote_path, position_ms, duration_ms, updated_at
                         FROM local_playback_progress WHERE remote_path = ?1",
                        params![remote_path],
                        |row| {
                            Ok(PlaybackProgress {
                                server_id: LOCAL_SERVER_ID.to_string(),
                                remote_path: row.get(0)?,
                                position_ms: row.get(1)?,
                                duration_ms: row.get(2)?,
                                updated_at: row.get(3)?,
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
                    "SELECT server_id, remote_path, position_ms, duration_ms, updated_at
                     FROM playback_progress WHERE server_id = ?1 AND remote_path = ?2",
                    params![server_id, remote_path],
                    |row| {
                        Ok(PlaybackProgress {
                            server_id: row.get(0)?,
                            remote_path: row.get(1)?,
                            position_ms: row.get(2)?,
                            duration_ms: row.get(3)?,
                            updated_at: row.get(4)?,
                        })
                    },
                )
                .optional()?;
            Ok(found)
        })
    }

    /// Removes saved playback progress rows for `path` and any descendant paths
    /// (when a file or folder is deleted).
    pub fn delete_playback_progress_subtree(&self, server_id: &str, path: &str) -> CoreResult<()> {
        let norm = normalize_virtual_path(path);
        let like_pattern = if norm == "/" {
            "/%".to_string()
        } else {
            format!("{}/%", escape_like(&norm))
        };
        if server_id == LOCAL_SERVER_ID {
            return self.with_conn(|conn| {
                conn.execute(
                    "DELETE FROM local_playback_progress
                     WHERE remote_path = ?1 OR remote_path LIKE ?2 ESCAPE '\\'",
                    params![norm, like_pattern],
                )?;
                Ok(())
            });
        }
        self.with_conn(|conn| {
            conn.execute(
                "DELETE FROM playback_progress
                 WHERE server_id = ?1
                   AND (remote_path = ?2 OR remote_path LIKE ?3 ESCAPE '\\')",
                params![server_id, norm, like_pattern],
            )?;
            Ok(())
        })
    }

    /// Migrates saved playback progress rows from `old_path` (and its descendants)
    /// to `new_path` when a file or folder is renamed or moved within the same site.
    pub fn migrate_playback_progress_subtree(
        &self,
        server_id: &str,
        old_path: &str,
        new_path: &str,
    ) -> CoreResult<()> {
        let old_norm = normalize_virtual_path(old_path);
        let new_norm = normalize_virtual_path(new_path);
        if old_norm == new_norm || old_norm == "/" {
            return Ok(());
        }
        let like_pattern = format!("{}/%", escape_like(&old_norm));
        self.with_conn(|conn| {
            let tx = conn.unchecked_transaction()?;
            if server_id == LOCAL_SERVER_ID {
                let rows: Vec<(String, i64, i64, i64)> = {
                    let mut stmt = tx.prepare(
                        "SELECT remote_path, position_ms, duration_ms, updated_at
                         FROM local_playback_progress
                         WHERE remote_path = ?1 OR remote_path LIKE ?2 ESCAPE '\\'",
                    )?;
                    let collected = stmt
                        .query_map(params![old_norm, like_pattern], |row| {
                            Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?))
                        })?
                        .collect::<Result<Vec<_>, _>>()?;
                    collected
                };
                for (orig, pos, dur, updated_at) in rows {
                    let suffix = orig.strip_prefix(&old_norm).unwrap_or("");
                    let target = format!("{new_norm}{suffix}");
                    tx.execute(
                        "DELETE FROM local_playback_progress WHERE remote_path = ?1",
                        params![orig],
                    )?;
                    tx.execute(
                        "INSERT INTO local_playback_progress
                            (remote_path, position_ms, duration_ms, updated_at)
                         VALUES (?1, ?2, ?3, ?4)
                         ON CONFLICT(remote_path) DO UPDATE SET
                            position_ms = excluded.position_ms,
                            duration_ms = excluded.duration_ms,
                            updated_at = excluded.updated_at",
                        params![target, pos, dur, updated_at],
                    )?;
                }
            } else {
                let rows: Vec<(String, i64, i64, i64)> = {
                    let mut stmt = tx.prepare(
                        "SELECT remote_path, position_ms, duration_ms, updated_at
                         FROM playback_progress
                         WHERE server_id = ?1
                           AND (remote_path = ?2 OR remote_path LIKE ?3 ESCAPE '\\')",
                    )?;
                    let collected = stmt
                        .query_map(params![server_id, old_norm, like_pattern], |row| {
                            Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?))
                        })?
                        .collect::<Result<Vec<_>, _>>()?;
                    collected
                };
                for (orig, pos, dur, updated_at) in rows {
                    let suffix = orig.strip_prefix(&old_norm).unwrap_or("");
                    let target = format!("{new_norm}{suffix}");
                    tx.execute(
                        "DELETE FROM playback_progress WHERE server_id = ?1 AND remote_path = ?2",
                        params![server_id, orig],
                    )?;
                    tx.execute(
                        "INSERT INTO playback_progress
                            (server_id, remote_path, position_ms, duration_ms, updated_at)
                         VALUES (?1, ?2, ?3, ?4, ?5)
                         ON CONFLICT(server_id, remote_path) DO UPDATE SET
                            position_ms = excluded.position_ms,
                            duration_ms = excluded.duration_ms,
                            updated_at = excluded.updated_at",
                        params![server_id, target, pos, dur, updated_at],
                    )?;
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
                    "SELECT remote_path, position_ms, duration_ms, updated_at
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
                "SELECT server_id, remote_path, position_ms, duration_ms, updated_at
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
