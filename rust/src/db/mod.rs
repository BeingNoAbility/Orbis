//! SQLite persistence layer — connection bootstrap, WAL pragmas and DDL.
//!
//! **Concurrency rule (Stage-1 red line #5):** every method on [`Database`] is a
//! plain synchronous `fn`. Each one takes the `std::sync::Mutex` guard, performs
//! a short burst of SQLite work and drops the guard before returning. No guard is
//! ever held across an `.await`.
//!
//! The synchronous CRUD surface lives in [`repository`].

use std::path::Path;
use std::sync::Mutex;

use rusqlite::Connection;

use crate::error::{CoreError, CoreResult};

pub mod repository;

/// Complete schema for the Stage-1 database (6 tables).
const SCHEMA_SQL: &str = r#"
CREATE TABLE IF NOT EXISTS servers (
    id                 TEXT PRIMARY KEY,
    name               TEXT NOT NULL,
    server_type        TEXT NOT NULL,
    base_url           TEXT NOT NULL,
    username           TEXT NOT NULL DEFAULT '',
    password           TEXT NOT NULL DEFAULT '',
    root_path          TEXT NOT NULL DEFAULT '/',
    allow_insecure_tls INTEGER NOT NULL DEFAULT 0,
    max_concurrency    INTEGER NOT NULL DEFAULT 4,
    created_at         INTEGER NOT NULL DEFAULT 0,
    updated_at         INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS dir_cache (
    server_id    TEXT NOT NULL,
    dir_path     TEXT NOT NULL,
    entries_json TEXT NOT NULL,
    total        INTEGER NOT NULL DEFAULT 0,
    fetched_at   INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (server_id, dir_path),
    FOREIGN KEY (server_id) REFERENCES servers (id) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS folder_passwords (
    server_id   TEXT NOT NULL,
    path_prefix TEXT NOT NULL,
    password    TEXT NOT NULL,
    updated_at  INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (server_id, path_prefix),
    FOREIGN KEY (server_id) REFERENCES servers (id) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS transfer_tasks (
    id                TEXT PRIMARY KEY,
    server_id         TEXT NOT NULL,
    direction         TEXT NOT NULL,
    remote_path       TEXT NOT NULL,
    local_path        TEXT NOT NULL,
    file_name         TEXT NOT NULL,
    total_bytes       INTEGER NOT NULL DEFAULT 0,
    transferred_bytes INTEGER NOT NULL DEFAULT 0,
    status            TEXT NOT NULL DEFAULT 'pending',
    error_message     TEXT,
    etag              TEXT,
    created_at        INTEGER NOT NULL DEFAULT 0,
    updated_at        INTEGER NOT NULL DEFAULT 0,
    FOREIGN KEY (server_id) REFERENCES servers (id) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS transfer_chunks (
    task_id          TEXT NOT NULL,
    chunk_index      INTEGER NOT NULL,
    start_byte       INTEGER NOT NULL,
    end_byte         INTEGER NOT NULL,
    downloaded_bytes INTEGER NOT NULL DEFAULT 0,
    completed        INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (task_id, chunk_index),
    FOREIGN KEY (task_id) REFERENCES transfer_tasks (id) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS playback_progress (
    server_id   TEXT NOT NULL,
    remote_path TEXT NOT NULL,
    position_ms INTEGER NOT NULL DEFAULT 0,
    duration_ms INTEGER NOT NULL DEFAULT 0,
    updated_at  INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (server_id, remote_path),
    FOREIGN KEY (server_id) REFERENCES servers (id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_transfer_tasks_server ON transfer_tasks (server_id);
CREATE INDEX IF NOT EXISTS idx_transfer_tasks_status_created ON transfer_tasks (status, created_at);
CREATE INDEX IF NOT EXISTS idx_dir_cache_fetched_at ON dir_cache (server_id, fetched_at);
"#;

/// Synchronous SQLite handle wrapped in a short-lived `Mutex`.
pub struct Database {
    conn: Mutex<Connection>,
}

impl std::fmt::Debug for Database {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Database").finish_non_exhaustive()
    }
}

impl Database {
    /// Opens (creating if needed) the SQLite database at `path` in WAL mode.
    pub fn open(path: &Path) -> CoreResult<Self> {
        if let Some(parent) = path.parent() {
            if !parent.as_os_str().is_empty() {
                std::fs::create_dir_all(parent)?;
            }
        }
        let conn = Connection::open(path)?;
        Self::from_connection(conn)
    }

    /// Opens a throw-away in-memory database (used by unit tests).
    pub fn open_in_memory() -> CoreResult<Self> {
        let conn = Connection::open_in_memory()?;
        Self::from_connection(conn)
    }

    fn from_connection(conn: Connection) -> CoreResult<Self> {
        // WAL keeps readers non-blocking while a transfer writes progress rows.
        let journal_mode: String =
            conn.query_row("PRAGMA journal_mode = WAL", [], |row| row.get(0))?;
        if !journal_mode.eq_ignore_ascii_case("wal") && !journal_mode.eq_ignore_ascii_case("memory")
        {
            return Err(CoreError::Database(format!(
                "failed to enable WAL journal mode (got '{journal_mode}')"
            )));
        }
        conn.execute_batch(
            "PRAGMA synchronous = NORMAL;\nPRAGMA foreign_keys = ON;\nPRAGMA busy_timeout = 5000;",
        )?;
        conn.execute_batch(SCHEMA_SQL)?;
        Ok(Self {
            conn: Mutex::new(conn),
        })
    }

    /// Runs `f` with a short-lived lock guard.
    ///
    /// Callers must be synchronous: holding this guard across an `.await` is
    /// forbidden by the Stage-1 red lines.
    pub(crate) fn with_conn<T>(
        &self,
        f: impl FnOnce(&Connection) -> CoreResult<T>,
    ) -> CoreResult<T> {
        let guard = self
            .conn
            .lock()
            .map_err(|_| CoreError::Database("database mutex poisoned".to_string()))?;
        f(&guard)
    }

    /// Returns `PRAGMA journal_mode` of the live connection (used by tests).
    pub fn journal_mode(&self) -> CoreResult<String> {
        self.with_conn(|conn| Ok(conn.query_row("PRAGMA journal_mode", [], |row| row.get(0))?))
    }

    /// Returns `PRAGMA foreign_keys` of the live connection (used by tests).
    pub fn foreign_keys_enabled(&self) -> CoreResult<bool> {
        self.with_conn(|conn| {
            let enabled: i64 = conn.query_row("PRAGMA foreign_keys", [], |row| row.get(0))?;
            Ok(enabled != 0)
        })
    }
}
