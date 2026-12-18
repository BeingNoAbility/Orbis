//! Synchronous CRUD surface of the Orbis SQLite store.
//!
//! Every function here is a plain `fn` that locks the connection mutex for the
//! duration of one short SQLite operation and then releases it. This is what
//! keeps the Stage-1 red line "no `std::sync::MutexGuard` across `.await`"
//! enforceable: async callers simply `await` nothing while inside.

use rusqlite::{params, OptionalExtension, Row};

use super::Database;
use crate::error::{CoreError, CoreResult};
use crate::models::{
    normalize_virtual_path, DirPage, FileEntry, PlaybackProgress, ServerConfig, ServerType,
    TransferDirection, TransferStatus, TransferTask,
};

/// Snapshot of one persisted chunk checkpoint row.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TransferChunkRow {
    pub chunk_index: i32,
    pub start_byte: i64,
    pub end_byte: i64,
    pub downloaded_bytes: i64,
    pub completed: bool,
}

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
        let entries = if per_page > 0 && self.entries.len() > per_page as usize {
            self.entries[..per_page as usize].to_vec()
        } else {
            self.entries.clone()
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

const SERVER_COLUMNS: &str = "id, name, server_type, base_url, username, password, root_path, \
                              allow_insecure_tls, max_concurrency, created_at, updated_at";

const TASK_COLUMNS: &str = "id, server_id, direction, remote_path, local_path, file_name, \
                            total_bytes, transferred_bytes, status, error_message, etag, \
                            created_at, updated_at";

impl Database {
    // ------------------------------------------------------------------ servers

    /// Inserts or replaces a server row and returns the stored configuration.
    pub fn upsert_server(&self, config: &ServerConfig) -> CoreResult<ServerConfig> {
        let config = config.clone().normalized();
        if config.id.trim().is_empty() {
            return Err(CoreError::InvalidArgument(
                "server id must not be empty".to_string(),
            ));
        }
        self.with_conn(|conn| {
            let next_order: i64 = conn.query_row(
                "SELECT COALESCE(MAX(sort_order), -1) + 1 FROM servers",
                [],
                |row| row.get(0),
            )?;
            conn.execute(
                "INSERT INTO servers (
                    id, name, server_type, base_url, username, password, root_path,
                    allow_insecure_tls, max_concurrency, created_at, updated_at, sort_order
                 ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)
                 ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    server_type = excluded.server_type,
                    base_url = excluded.base_url,
                    username = excluded.username,
                    password = excluded.password,
                    root_path = excluded.root_path,
                    allow_insecure_tls = excluded.allow_insecure_tls,
                    max_concurrency = excluded.max_concurrency,
                    updated_at = excluded.updated_at",
                params![
                    config.id,
                    config.name,
                    config.server_type.as_str(),
                    config.base_url,
                    config.username,
                    config.password,
                    config.root_path,
                    i64::from(config.allow_insecure_tls),
                    i64::from(config.max_concurrency),
                    config.created_at,
                    config.updated_at,
                    next_order,
                ],
            )?;
            Ok(())
        })?;
        Ok(config)
    }

    /// Lists every configured server ordered by user-defined `sort_order`, then creation time.
    pub fn list_servers(&self) -> CoreResult<Vec<ServerConfig>> {
        self.with_read_conn(|conn| {
            let sql = format!(
                "SELECT {SERVER_COLUMNS} FROM servers ORDER BY sort_order ASC, created_at ASC, id ASC"
            );
            let mut stmt = conn.prepare(&sql)?;
            let rows = stmt.query_map([], row_to_server)?;
            let mut out = Vec::new();
            for row in rows {
                out.push(row?);
            }
            Ok(out)
        })
    }

    /// Persists a user-defined display ordering for configured sites inside one transaction.
    /// Any server not present in `ordered_ids` is appended deterministically after the listed
    /// ones instead of colliding at `sort_order = 0`.
    pub fn reorder_servers(&self, ordered_ids: &[String]) -> CoreResult<()> {
        if ordered_ids.is_empty() {
            return Ok(());
        }
        self.with_conn(|conn| {
            let tx = conn.unchecked_transaction()?;
            let mut seen = std::collections::HashSet::<String>::new();
            let mut next_order: i64 = 0;
            for id in ordered_ids {
                let trimmed = id.trim();
                if trimmed.is_empty() || !seen.insert(trimmed.to_string()) {
                    continue;
                }
                let updated = tx.execute(
                    "UPDATE servers SET sort_order = ?1 WHERE id = ?2",
                    params![next_order, trimmed],
                )?;
                if updated > 0 {
                    next_order += 1;
                }
            }
            let remaining: Vec<String> = {
                let mut stmt = tx.prepare(
                    "SELECT id FROM servers ORDER BY sort_order ASC, created_at ASC, id ASC",
                )?;
                let rows = stmt
                    .query_map([], |row| row.get::<_, String>(0))?
                    .collect::<Result<Vec<_>, _>>()?;
                rows
            };
            for id in remaining {
                if seen.contains(&id) {
                    continue;
                }
                tx.execute(
                    "UPDATE servers SET sort_order = ?1 WHERE id = ?2",
                    params![next_order, id],
                )?;
                next_order += 1;
            }
            tx.commit()?;
            Ok(())
        })
    }

    /// Fetches one server by id.
    pub fn get_server(&self, server_id: &str) -> CoreResult<Option<ServerConfig>> {
        self.with_read_conn(|conn| {
            let sql = format!("SELECT {SERVER_COLUMNS} FROM servers WHERE id = ?1");
            let found = conn
                .query_row(&sql, params![server_id], row_to_server)
                .optional()?;
            Ok(found)
        })
    }

    /// Deletes a server; dependent rows disappear through `ON DELETE CASCADE`.
    pub fn delete_server(&self, server_id: &str) -> CoreResult<()> {
        self.with_conn(|conn| {
            conn.execute("DELETE FROM servers WHERE id = ?1", params![server_id])?;
            Ok(())
        })
    }

    // --------------------------------------------------------------- dir cache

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

    /// Escapes SQL `LIKE` wildcard characters using `\` as the escape character.
    fn escape_like(value: &str) -> String {
        let mut out = String::with_capacity(value.len());
        for ch in value.chars() {
            match ch {
                '\\' | '%' | '_' => {
                    out.push('\\');
                    out.push(ch);
                }
                _ => out.push(ch),
            }
        }
        out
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
        let like_pattern = format!("{}/%", Self::escape_like(&norm));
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
            let escaped = Self::escape_like(&norm);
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
            Ok(removed as i64)
        })
    }

    // --------------------------------------------------------- folder passwords

    /// Remembers the password protecting a folder prefix (sealed at rest when a
    /// Keychain-backed folder key is hydrated).
    pub fn save_folder_password(
        &self,
        server_id: &str,
        path_prefix: &str,
        password: &str,
        updated_at: i64,
    ) -> CoreResult<()> {
        let norm_prefix = normalize_virtual_path(path_prefix);
        let stored_value = match self.folder_key() {
            Some(ref key) => crate::crypto::seal_secret(key, password),
            None => password.to_string(),
        };
        self.with_conn(|conn| {
            conn.execute(
                "INSERT INTO folder_passwords (server_id, path_prefix, password, updated_at)
                 VALUES (?1, ?2, ?3, ?4)
                 ON CONFLICT(server_id, path_prefix) DO UPDATE SET
                    password = excluded.password,
                    updated_at = excluded.updated_at",
                params![server_id, norm_prefix, stored_value, updated_at],
            )?;
            Ok(())
        })
    }

    /// Looks up a previously saved folder password.
    pub fn get_folder_password(
        &self,
        server_id: &str,
        path_prefix: &str,
    ) -> CoreResult<Option<String>> {
        let norm_prefix = normalize_virtual_path(path_prefix);
        let raw = self.with_read_conn(|conn| {
            let found = conn
                .query_row(
                    "SELECT password FROM folder_passwords WHERE server_id = ?1 AND path_prefix = ?2",
                    params![server_id, norm_prefix],
                    |row| row.get::<_, String>(0),
                )
                .optional()?;
            Ok(found)
        })?;
        let key = self.folder_key();
        Ok(raw.and_then(|v| crate::crypto::open_secret(key.as_ref(), &v)))
    }

    /// Finds the saved folder password whose normalized prefix is the longest match
    /// for `path` (exact match or ancestor directory).
    pub fn get_folder_password_for_path(
        &self,
        server_id: &str,
        path: &str,
    ) -> CoreResult<Option<String>> {
        let target = normalize_virtual_path(path);
        let candidates = self.with_read_conn(|conn| {
            let mut stmt = conn.prepare(
                "SELECT path_prefix, password FROM folder_passwords WHERE server_id = ?1",
            )?;
            let rows = stmt.query_map(params![server_id], |row| {
                Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
            })?;
            let mut out = Vec::new();
            for row in rows {
                out.push(row?);
            }
            Ok(out)
        })?;

        let key = self.folder_key();
        let mut best: Option<(usize, String)> = None;
        for (raw_prefix, raw_password) in candidates {
            let Some(password) = crate::crypto::open_secret(key.as_ref(), &raw_password) else {
                continue;
            };
            let prefix = normalize_virtual_path(&raw_prefix);
            let matches = target == prefix
                || prefix == "/"
                || (target.starts_with(&prefix)
                    && target.as_bytes().get(prefix.len()) == Some(&b'/'));
            if matches {
                let score = prefix.len();
                if best.as_ref().is_none_or(|(best_len, _)| score > *best_len) {
                    best = Some((score, password));
                }
            }
        }
        Ok(best.map(|(_, pwd)| pwd))
    }

    // ----------------------------------------------------------- transfer tasks

    /// Inserts or replaces a transfer task row.
    pub fn upsert_transfer_task(&self, task: &TransferTask) -> CoreResult<()> {
        self.with_conn(|conn| {
            conn.execute(
                "INSERT INTO transfer_tasks (
                    id, server_id, direction, remote_path, local_path, file_name,
                    total_bytes, transferred_bytes, status, error_message, etag,
                    created_at, updated_at
                 ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13)
                 ON CONFLICT(id) DO UPDATE SET
                    server_id = excluded.server_id,
                    direction = excluded.direction,
                    remote_path = excluded.remote_path,
                    local_path = excluded.local_path,
                    file_name = excluded.file_name,
                    total_bytes = excluded.total_bytes,
                    transferred_bytes = excluded.transferred_bytes,
                    status = excluded.status,
                    error_message = excluded.error_message,
                    etag = excluded.etag,
                    updated_at = excluded.updated_at",
                params![
                    task.id,
                    task.server_id,
                    task.direction.as_str(),
                    task.remote_path,
                    task.local_path,
                    task.file_name,
                    task.total_bytes,
                    task.transferred_bytes,
                    task.status.as_str(),
                    task.error_message,
                    task.etag,
                    task.created_at,
                    task.updated_at,
                ],
            )?;
            Ok(())
        })
    }

    /// Updates an existing transfer task row in place without ever resurrecting a
    /// deleted row. Returns `true` when the row existed and was updated.
    pub fn update_transfer_task_if_exists(&self, task: &TransferTask) -> CoreResult<bool> {
        self.with_conn(|conn| {
            let updated = conn.execute(
                "UPDATE transfer_tasks
                 SET server_id = ?2,
                     direction = ?3,
                     remote_path = ?4,
                     local_path = ?5,
                     file_name = ?6,
                     total_bytes = ?7,
                     transferred_bytes = ?8,
                     status = ?9,
                     error_message = ?10,
                     etag = ?11,
                     updated_at = ?12
                 WHERE id = ?1",
                params![
                    task.id,
                    task.server_id,
                    task.direction.as_str(),
                    task.remote_path,
                    task.local_path,
                    task.file_name,
                    task.total_bytes,
                    task.transferred_bytes,
                    task.status.as_str(),
                    task.error_message,
                    task.etag,
                    task.updated_at,
                ],
            )?;
            Ok(updated > 0)
        })
    }

    /// Fetches one transfer task by id.
    pub fn get_transfer_task(&self, task_id: &str) -> CoreResult<Option<TransferTask>> {
        self.with_read_conn(|conn| {
            let sql = format!("SELECT {TASK_COLUMNS} FROM transfer_tasks WHERE id = ?1");
            let found = conn
                .query_row(&sql, params![task_id], row_to_transfer_task)
                .optional()?;
            Ok(found)
        })
    }

    /// Lists transfer tasks, newest first.
    pub fn list_transfer_tasks(&self) -> CoreResult<Vec<TransferTask>> {
        self.with_read_conn(|conn| {
            let sql = format!(
                "SELECT {TASK_COLUMNS} FROM transfer_tasks ORDER BY created_at DESC, id ASC"
            );
            let mut stmt = conn.prepare(&sql)?;
            let rows = stmt.query_map([], row_to_transfer_task)?;
            let mut out = Vec::new();
            for row in rows {
                out.push(row?);
            }
            Ok(out)
        })
    }

    /// Updates byte counters and status in one short statement.
    pub fn update_transfer_progress(
        &self,
        task_id: &str,
        transferred_bytes: i64,
        total_bytes: i64,
        status: TransferStatus,
        error_message: Option<&str>,
        updated_at: i64,
    ) -> CoreResult<()> {
        self.with_conn(|conn| {
            conn.execute(
                "UPDATE transfer_tasks
                 SET transferred_bytes = ?2, total_bytes = ?3, status = ?4,
                     error_message = ?5, updated_at = ?6
                 WHERE id = ?1",
                params![
                    task_id,
                    transferred_bytes,
                    total_bytes,
                    status.as_str(),
                    error_message,
                    updated_at
                ],
            )?;
            Ok(())
        })
    }

    /// Updates only the status (and optional error message) of a task.
    pub fn update_transfer_status(
        &self,
        task_id: &str,
        status: TransferStatus,
        error_message: Option<&str>,
        updated_at: i64,
    ) -> CoreResult<()> {
        self.with_conn(|conn| {
            conn.execute(
                "UPDATE transfer_tasks
                 SET status = ?2, error_message = ?3, updated_at = ?4
                 WHERE id = ?1",
                params![task_id, status.as_str(), error_message, updated_at],
            )?;
            Ok(())
        })
    }

    /// Deletes one transfer task row (and cascades its chunk rows via FK).
    pub fn delete_transfer_task(&self, task_id: &str) -> CoreResult<()> {
        self.with_conn(|conn| {
            conn.execute("DELETE FROM transfer_tasks WHERE id = ?1", params![task_id])?;
            Ok(())
        })
    }

    /// Deletes all finished/failed/cancelled transfer task rows (cascading chunks via FK).
    pub fn clear_terminal_transfer_tasks(&self) -> CoreResult<()> {
        self.with_conn(|conn| {
            conn.execute(
                "DELETE FROM transfer_tasks WHERE status IN ('completed', 'failed', 'cancelled')",
                [],
            )?;
            Ok(())
        })
    }

    // ----------------------------------------------------------- chunk tracking

    /// Records the deterministic chunk layout of a task (Stage-2 resume support).
    pub fn save_transfer_chunks(
        &self,
        task_id: &str,
        chunks: &[(i32, i64, i64)],
    ) -> CoreResult<()> {
        self.with_conn(|conn| {
            let tx = conn.unchecked_transaction()?;
            tx.execute(
                "DELETE FROM transfer_chunks WHERE task_id = ?1",
                params![task_id],
            )?;
            {
                let mut stmt = tx.prepare(
                    "INSERT INTO transfer_chunks
                        (task_id, chunk_index, start_byte, end_byte, downloaded_bytes, completed)
                     VALUES (?1, ?2, ?3, ?4, 0, 0)",
                )?;
                for (index, start, end) in chunks {
                    stmt.execute(params![task_id, index, start, end])?;
                }
            }
            tx.commit()?;
            Ok(())
        })
    }

    /// Lists the recorded chunk rows of a task as `(index, start, end, completed)`.
    pub fn list_transfer_chunks(&self, task_id: &str) -> CoreResult<Vec<(i32, i64, i64, bool)>> {
        self.with_read_conn(|conn| {
            let mut stmt = conn.prepare(
                "SELECT chunk_index, start_byte, end_byte, completed
                 FROM transfer_chunks WHERE task_id = ?1 ORDER BY chunk_index ASC",
            )?;
            let rows = stmt.query_map(params![task_id], |row| {
                Ok((
                    row.get::<_, i32>(0)?,
                    row.get::<_, i64>(1)?,
                    row.get::<_, i64>(2)?,
                    row.get::<_, i64>(3)? != 0,
                ))
            })?;
            let mut out = Vec::new();
            for row in rows {
                out.push(row?);
            }
            Ok(out)
        })
    }

    /// Lists full chunk checkpoint rows for Stage-2 resumable downloads.
    pub fn list_transfer_chunks_with_progress(
        &self,
        task_id: &str,
    ) -> CoreResult<Vec<TransferChunkRow>> {
        self.with_read_conn(|conn| {
            let mut stmt = conn.prepare(
                "SELECT chunk_index, start_byte, end_byte, downloaded_bytes, completed
                 FROM transfer_chunks WHERE task_id = ?1 ORDER BY chunk_index ASC",
            )?;
            let rows = stmt.query_map(params![task_id], |row| {
                Ok(TransferChunkRow {
                    chunk_index: row.get(0)?,
                    start_byte: row.get(1)?,
                    end_byte: row.get(2)?,
                    downloaded_bytes: row.get(3)?,
                    completed: row.get::<_, i64>(4)? != 0,
                })
            })?;
            let mut out = Vec::new();
            for row in rows {
                out.push(row?);
            }
            Ok(out)
        })
    }

    /// Updates byte progress and completion state for one chunk checkpoint.
    pub fn update_transfer_chunk_progress(
        &self,
        task_id: &str,
        chunk_index: i32,
        downloaded_bytes: i64,
        completed: bool,
    ) -> CoreResult<()> {
        self.with_conn(|conn| {
            conn.execute(
                "UPDATE transfer_chunks
                 SET downloaded_bytes = ?3, completed = ?4
                 WHERE task_id = ?1 AND chunk_index = ?2",
                params![task_id, chunk_index, downloaded_bytes, i64::from(completed)],
            )?;
            Ok(())
        })
    }

    /// Marks any stale `running` or `pending` transfers left behind from a prior
    /// process crash as `paused` on startup so they never remain stuck forever.
    pub fn recover_interrupted_transfers(&self, updated_at: i64) -> CoreResult<usize> {
        self.with_conn(|conn| {
            let count = conn.execute(
                "UPDATE transfer_tasks
                 SET status = 'paused', updated_at = ?1
                 WHERE status IN ('running', 'pending')",
                params![updated_at],
            )?;
            Ok(count)
        })
    }

    /// Persists whether a transfer should delete its source file upon completion (Cut semantics).
    pub fn set_transfer_delete_source(&self, task_id: &str, delete_source: bool) -> CoreResult<()> {
        self.with_conn(|conn| {
            conn.execute(
                "UPDATE transfer_tasks SET delete_source = ?2 WHERE id = ?1",
                params![task_id, i64::from(delete_source)],
            )?;
            Ok(())
        })
    }

    /// Reads whether a transfer has persisted Cut (`delete_source`) semantics.
    pub fn get_transfer_delete_source(&self, task_id: &str) -> CoreResult<bool> {
        self.with_read_conn(|conn| {
            let flag = conn
                .query_row(
                    "SELECT delete_source FROM transfer_tasks WHERE id = ?1",
                    params![task_id],
                    |row| row.get::<_, i64>(0),
                )
                .optional()?
                .unwrap_or(0);
            Ok(flag != 0)
        })
    }

    // -------------------------------------------------------- playback progress

    /// Upserts the resume position of a played file (supports both remote sites and `__local__`).
    pub fn save_playback_progress(&self, progress: &PlaybackProgress) -> CoreResult<()> {
        if progress.server_id == crate::models::LOCAL_SERVER_ID {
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
        if server_id == crate::models::LOCAL_SERVER_ID {
            return self.with_read_conn(|conn| {
                let found = conn
                    .query_row(
                        "SELECT remote_path, position_ms, duration_ms, updated_at
                         FROM local_playback_progress WHERE remote_path = ?1",
                        params![remote_path],
                        |row| {
                            Ok(PlaybackProgress {
                                server_id: crate::models::LOCAL_SERVER_ID.to_string(),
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
            format!("{}/%", Self::escape_like(&norm))
        };
        if server_id == crate::models::LOCAL_SERVER_ID {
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
        let like_pattern = format!("{}/%", Self::escape_like(&old_norm));
        self.with_conn(|conn| {
            let tx = conn.unchecked_transaction()?;
            if server_id == crate::models::LOCAL_SERVER_ID {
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
        let cap = limit.clamp(1, 50) as i64;
        if server_id == crate::models::LOCAL_SERVER_ID {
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
                        server_id: crate::models::LOCAL_SERVER_ID.to_string(),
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

fn row_to_server(row: &Row<'_>) -> rusqlite::Result<ServerConfig> {
    let server_type: String = row.get(2)?;
    let allow_insecure_tls: i64 = row.get(7)?;
    Ok(ServerConfig {
        id: row.get(0)?,
        name: row.get(1)?,
        server_type: ServerType::from_db(&server_type),
        base_url: row.get(3)?,
        username: row.get(4)?,
        password: row.get(5)?,
        root_path: row.get(6)?,
        allow_insecure_tls: allow_insecure_tls != 0,
        max_concurrency: row.get::<_, i64>(8)? as i32,
        created_at: row.get(9)?,
        updated_at: row.get(10)?,
    })
}

fn row_to_transfer_task(row: &Row<'_>) -> rusqlite::Result<TransferTask> {
    let direction: String = row.get(2)?;
    let status: String = row.get(8)?;
    Ok(TransferTask {
        id: row.get(0)?,
        server_id: row.get(1)?,
        direction: TransferDirection::from_db(&direction),
        remote_path: row.get(3)?,
        local_path: row.get(4)?,
        file_name: row.get(5)?,
        total_bytes: row.get(6)?,
        transferred_bytes: row.get(7)?,
        status: TransferStatus::from_db(&status),
        error_message: row.get(9)?,
        etag: row.get(10)?,
        created_at: row.get(11)?,
        updated_at: row.get(12)?,
    })
}
