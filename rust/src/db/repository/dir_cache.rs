use rusqlite::{params, OptionalExtension};

use super::escape_like;
use crate::db::Database;
use crate::error::{CoreError, CoreResult};
use crate::models::{normalize_virtual_path, DirPage, FileEntry};

/// Snapshot of a cached directory listing row.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DirCacheRow {
    pub path: String,
    pub entries: Vec<FileEntry>,
    pub total: i64,
    pub fetched_at: i64,
}

impl DirCacheRow {
    /// Builds a [`DirPage`] from this cache row, marking it as cache-served.
    /// Slices cached entries to `per_page` when `per_page > 0` so page 2 pagination
    /// never duplicates or skips entries.
    pub fn to_dir_page(&self, page: i32, per_page: i32) -> DirPage {
        let entries = match usize::try_from(per_page) {
            Ok(cap) if cap > 0 && self.entries.len() > cap => self
                .entries
                .get(..cap)
                .map_or_else(|| self.entries.clone(), ToOwned::to_owned),
            _ => self.entries.clone(),
        };
        let has_more = per_page > 0 && i64::from(page) * i64::from(per_page) < self.total;
        DirPage {
            path: self.path.clone(),
            entries,
            total: self.total,
            page,
            per_page,
            has_more,
            from_cache: true,
        }
    }
}

impl Database {
    /// Stores (or replaces) the cached listing of a directory.
    pub fn put_dir_cache(
        &self,
        server_id: &str,
        dir_path: &str,
        entries: &[FileEntry],
        total: i64,
        fetched_at: i64,
    ) -> CoreResult<()> {
        let entries_json = serde_json::to_string(entries)
            .map_err(|e| CoreError::Database(format!("failed to encode dir cache: {e}")))?;
        self.with_conn(|conn| {
            conn.execute(
                "INSERT INTO dir_cache (server_id, dir_path, entries_json, total, fetched_at)
                 VALUES (?1, ?2, ?3, ?4, ?5)
                 ON CONFLICT(server_id, dir_path) DO UPDATE SET
                    entries_json = excluded.entries_json,
                    total = excluded.total,
                    fetched_at = excluded.fetched_at",
                params![server_id, dir_path, entries_json, total, fetched_at],
            )?;
            Ok(())
        })
    }

    /// Reads a cached listing, optionally rejecting entries older than `max_age_ms`.
    pub fn get_dir_cache(
        &self,
        server_id: &str,
        dir_path: &str,
        now_ms: i64,
        max_age_ms: Option<i64>,
    ) -> CoreResult<Option<DirCacheRow>> {
        let row = self.with_read_conn(|conn| {
            let found = conn
                .query_row(
                    "SELECT dir_path, entries_json, total, fetched_at
                     FROM dir_cache WHERE server_id = ?1 AND dir_path = ?2",
                    params![server_id, dir_path],
                    |row| {
                        Ok((
                            row.get::<_, String>(0)?,
                            row.get::<_, String>(1)?,
                            row.get::<_, i64>(2)?,
                            row.get::<_, i64>(3)?,
                        ))
                    },
                )
                .optional()?;
            Ok(found)
        })?;

        let Some((path, entries_json, total, fetched_at)) = row else {
            return Ok(None);
        };
        if let Some(max_age) = max_age_ms {
            if now_ms.saturating_sub(fetched_at) > max_age {
                return Ok(None);
            }
        }
        let entries: Vec<FileEntry> = match serde_json::from_str(&entries_json) {
            Ok(parsed) => parsed,
            Err(_) => {
                // Degrade gracefully on corrupt cache payload: drop the broken row and
                // treat it as a cache miss instead of permanently blocking browsing.
                let _ = self.invalidate_dir_cache(server_id, Some(dir_path));
                return Ok(None);
            }
        };
        Ok(Some(DirCacheRow {
            path,
            entries,
            total,
            fetched_at,
        }))
    }

    /// Drops one directory (or every directory of a server when `dir_path` is `None`).
    pub fn invalidate_dir_cache(&self, server_id: &str, dir_path: Option<&str>) -> CoreResult<()> {
        self.with_conn(|conn| {
            match dir_path {
                Some(path) => {
                    conn.execute(
                        "DELETE FROM dir_cache WHERE server_id = ?1 AND dir_path = ?2",
                        params![server_id, path],
                    )?;
                }
                None => {
                    conn.execute(
                        "DELETE FROM dir_cache WHERE server_id = ?1",
                        params![server_id],
                    )?;
                }
            }
            Ok(())
        })
    }

    /// Drops `dir_prefix` and every cached descendant directory underneath it
    /// (used when deleting, renaming, or moving directories so orphaned child rows never linger).
    pub fn invalidate_dir_cache_subtree(
        &self,
        server_id: &str,
        dir_prefix: &str,
    ) -> CoreResult<()> {
        let norm = normalize_virtual_path(dir_prefix);
        if norm == "/" {
            return self.invalidate_dir_cache(server_id, None);
        }
        let like_pattern = format!("{}/%", escape_like(&norm));
        self.with_conn(|conn| {
            conn.execute(
                "DELETE FROM dir_cache
                 WHERE server_id = ?1
                   AND (dir_path = ?2 OR dir_path LIKE ?3 ESCAPE '\\')",
                params![server_id, norm, like_pattern],
            )?;
            Ok(())
        })
    }

    /// Drops `parent_dir` and its immediate child directories (depth + 1) so
    /// refreshing a folder also re-probes direct subfolder covers without wiping
    /// unrelated deep branches of the site.
    pub fn invalidate_direct_children_dir_cache(
        &self,
        server_id: &str,
        parent_dir: &str,
    ) -> CoreResult<()> {
        let norm = normalize_virtual_path(parent_dir);
        let (child_like, grandchild_like) = if norm == "/" {
            ("/%".to_string(), "/%/%".to_string())
        } else {
            let escaped = escape_like(&norm);
            (format!("{escaped}/%"), format!("{escaped}/%/%"))
        };
        self.with_conn(|conn| {
            conn.execute(
                "DELETE FROM dir_cache
                 WHERE server_id = ?1
                   AND (
                     dir_path = ?2
                     OR (dir_path LIKE ?3 ESCAPE '\\' AND dir_path NOT LIKE ?4 ESCAPE '\\')
                   )",
                params![server_id, norm, child_like, grandchild_like],
            )?;
            Ok(())
        })
    }

    /// Returns `(cached_directory_count, payload_bytes)` for `dir_cache`.
    pub fn dir_cache_stats(&self) -> CoreResult<(i64, i64)> {
        self.with_read_conn(|conn| {
            let (count, bytes): (i64, i64) = conn.query_row(
                "SELECT COUNT(*), COALESCE(SUM(LENGTH(CAST(entries_json AS BLOB))), 0) FROM dir_cache",
                [],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )?;
            Ok((count, bytes))
        })
    }

    /// Clears every cached directory listing across all servers without touching
    /// saved sites, folder passwords, playback progress, or transfer tasks.
    pub fn clear_all_dir_cache(&self) -> CoreResult<i64> {
        self.with_conn(|conn| {
            let removed = conn.execute("DELETE FROM dir_cache", [])?;
            Ok(i64::try_from(removed).unwrap_or(i64::MAX))
        })
    }
}
