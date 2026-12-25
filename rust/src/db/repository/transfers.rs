use rusqlite::{params, OptionalExtension, Row};

use crate::db::Database;
use crate::error::{CoreErrorCode, CoreResult};
use crate::models::{TransferDirection, TransferStatus, TransferTask};

/// Snapshot of one persisted chunk checkpoint row.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TransferChunkRow {
    pub chunk_index: i32,
    pub start_byte: i64,
    pub end_byte: i64,
    pub downloaded_bytes: i64,
    pub completed: bool,
}

/// Parameters for updating a transfer task's byte counters, status, and optional error metadata.
#[derive(Debug, Clone, Copy)]
pub struct TransferProgressUpdate<'a> {
    pub transferred_bytes: i64,
    pub total_bytes: i64,
    pub status: TransferStatus,
    pub error_code: Option<CoreErrorCode>,
    pub error_message: Option<&'a str>,
    pub updated_at: i64,
}

const TASK_COLUMNS: &str = "id, server_id, direction, remote_path, local_path, file_name, \
                            total_bytes, transferred_bytes, status, error_code, error_message, \
                            etag, created_at, updated_at";

impl Database {
    /// Inserts or replaces a transfer task row.
    pub fn upsert_transfer_task(&self, task: &TransferTask) -> CoreResult<()> {
        let error_code = task.error_code.as_ref().map(CoreErrorCode::as_str);
        self.with_conn(|conn| {
            conn.execute(
                "INSERT INTO transfer_tasks (
                    id, server_id, direction, remote_path, local_path, file_name,
                    total_bytes, transferred_bytes, status, error_code, error_message, etag,
                    created_at, updated_at
                 ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14)
                 ON CONFLICT(id) DO UPDATE SET
                    server_id = excluded.server_id,
                    direction = excluded.direction,
                    remote_path = excluded.remote_path,
                    local_path = excluded.local_path,
                    file_name = excluded.file_name,
                    total_bytes = excluded.total_bytes,
                    transferred_bytes = excluded.transferred_bytes,
                    status = excluded.status,
                    error_code = excluded.error_code,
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
                    error_code,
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
        let error_code = task.error_code.as_ref().map(CoreErrorCode::as_str);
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
                     error_code = ?10,
                     error_message = ?11,
                     etag = ?12,
                     updated_at = ?13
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
                    error_code,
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
        update: &TransferProgressUpdate<'_>,
    ) -> CoreResult<()> {
        let error_code_str = update.error_code.as_ref().map(CoreErrorCode::as_str);
        self.with_conn(|conn| {
            conn.execute(
                "UPDATE transfer_tasks
                 SET transferred_bytes = ?2, total_bytes = ?3, status = ?4,
                     error_code = ?5, error_message = ?6, updated_at = ?7
                 WHERE id = ?1",
                params![
                    task_id,
                    update.transferred_bytes,
                    update.total_bytes,
                    update.status.as_str(),
                    error_code_str,
                    update.error_message,
                    update.updated_at
                ],
            )?;
            Ok(())
        })
    }

    /// Updates only the status (and optional error code / message) of a task.
    pub fn update_transfer_status(
        &self,
        task_id: &str,
        status: TransferStatus,
        error_code: Option<CoreErrorCode>,
        error_message: Option<&str>,
        updated_at: i64,
    ) -> CoreResult<()> {
        let error_code_str = error_code.as_ref().map(CoreErrorCode::as_str);
        self.with_conn(|conn| {
            conn.execute(
                "UPDATE transfer_tasks
                 SET status = ?2, error_code = ?3, error_message = ?4, updated_at = ?5
                 WHERE id = ?1",
                params![
                    task_id,
                    status.as_str(),
                    error_code_str,
                    error_message,
                    updated_at
                ],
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

    /// Records the deterministic chunk layout of a task for resumable downloads.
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

    /// Lists full chunk checkpoint rows for resumable downloads.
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
}

fn row_to_transfer_task(row: &Row<'_>) -> rusqlite::Result<TransferTask> {
    let direction: String = row.get(2)?;
    let status: String = row.get(8)?;
    let error_code_raw: Option<String> = row.get(9)?;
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
        error_code: error_code_raw.as_deref().and_then(CoreErrorCode::from_db),
        error_message: row.get(10)?,
        etag: row.get(11)?,
        created_at: row.get(12)?,
        updated_at: row.get(13)?,
    })
}
