//! SQLite persistence layer — read/write WAL connection split, `PRAGMA user_version`
//! schema migrations, and blocking-pool async wrappers.
//!
//! **Concurrency architecture:**
//! - File-backed databases open one read-write WAL connection (`writer`) and a
//!   dedicated `SQLITE_OPEN_READ_ONLY` WAL connection (`reader`) so concurrent
//!   directory/metadata reads never stall behind transfer-progress writes.
//! - Every low-level method on [`Database`] takes a short-lived `std::sync::Mutex`
//!   guard and drops it before returning (never held across `.await`).
//! - Async callers invoke [`Database::run_blocking`] to offload SQL execution onto
//!   `tokio::task::spawn_blocking`, keeping Tokio's async networking and proxy threads
//!   non-blocking.

use std::path::Path;
use std::sync::{Arc, Mutex, RwLock};

use rusqlite::{Connection, OpenFlags};
use zeroize::Zeroizing;

use crate::error::{CoreError, CoreResult};

pub mod repository;

/// Current SQLite schema revision tracked in `PRAGMA user_version`.
pub const CURRENT_SCHEMA_VERSION: i32 = 6;

/// Migration v1: core 6 tables & indexes.
const MIGRATION_V1_SQL: &str = r#"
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
    cover_path  TEXT,
    PRIMARY KEY (server_id, remote_path),
    FOREIGN KEY (server_id) REFERENCES servers (id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_transfer_tasks_server ON transfer_tasks (server_id);
CREATE INDEX IF NOT EXISTS idx_transfer_tasks_status_created ON transfer_tasks (status, created_at);
CREATE INDEX IF NOT EXISTS idx_dir_cache_fetched_at ON dir_cache (server_id, fetched_at);
"#;

/// Migration v2: local filesystem (`__local__`) playback resume table.
const MIGRATION_V2_SQL: &str = r#"
CREATE TABLE IF NOT EXISTS local_playback_progress (
    remote_path TEXT PRIMARY KEY,
    position_ms INTEGER NOT NULL,
    duration_ms INTEGER NOT NULL,
    updated_at  INTEGER NOT NULL,
    cover_path  TEXT
);
"#;

/// WAL-backed SQLite database with separated writer and read-only reader handles.
pub struct Database {
    writer: Mutex<Connection>,
    reader: Option<Mutex<Connection>>,
    /// 32-byte key hydrated from OS Keychain to seal `folder_passwords` at rest.
    folder_key: RwLock<Option<Zeroizing<[u8; 32]>>>,
}

impl std::fmt::Debug for Database {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Database")
            .field("has_dedicated_reader", &self.reader.is_some())
            .finish_non_exhaustive()
    }
}

impl Database {
    /// Opens (creating if needed) the SQLite database at `path` in WAL mode with
    /// a dedicated read-only WAL connection for concurrent reads.
    pub fn open(path: &Path) -> CoreResult<Self> {
        if let Some(parent) = path.parent() {
            if !parent.as_os_str().is_empty() {
                std::fs::create_dir_all(parent)?;
            }
        }
        let writer = Connection::open(path)?;
        configure_and_migrate(&writer)?;

        let reader = Connection::open_with_flags(
            path,
            OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
        )?;
        reader.execute_batch(
            "PRAGMA foreign_keys = ON;\nPRAGMA busy_timeout = 5000;\nPRAGMA query_only = ON;",
        )?;

        Ok(Self {
            writer: Mutex::new(writer),
            reader: Some(Mutex::new(reader)),
            folder_key: RwLock::new(None),
        })
    }

    /// Opens a throw-away in-memory database (used by unit tests).
    pub fn open_in_memory() -> CoreResult<Self> {
        let writer = Connection::open_in_memory()?;
        configure_and_migrate(&writer)?;
        Ok(Self {
            writer: Mutex::new(writer),
            reader: None,
            folder_key: RwLock::new(None),
        })
    }

    /// Sets the 32-byte OS-Keychain-backed encryption key for `folder_passwords` and
    /// transparently upgrades any legacy plaintext or `enc:v1:` rows to `enc:v2:`.
    /// Returns the number of legacy rows re-sealed.
    pub fn set_folder_key(&self, key: [u8; 32]) -> CoreResult<usize> {
        {
            let mut guard = self
                .folder_key
                .write()
                .map_err(|_| CoreError::Database("folder key lock poisoned".to_string()))?;
            *guard = Some(Zeroizing::new(key));
        }
        self.reseal_legacy_folder_passwords()
    }

    pub(crate) fn folder_key(&self) -> Option<Zeroizing<[u8; 32]>> {
        self.folder_key.read().ok().and_then(|g| g.clone())
    }

    /// Returns true if this database instance uses a dedicated read-only WAL connection.
    pub fn has_dedicated_reader(&self) -> bool {
        self.reader.is_some()
    }

    /// Runs a write (or transactional) closure `f` on the writer connection.
    pub(crate) fn with_conn<T>(
        &self,
        f: impl FnOnce(&Connection) -> CoreResult<T>,
    ) -> CoreResult<T> {
        let guard = self
            .writer
            .lock()
            .map_err(|_| CoreError::Database("database writer mutex poisoned".to_string()))?;
        f(&guard)
    }

    /// Runs a read-only query closure `f` on the dedicated WAL reader connection
    /// (or the shared connection for in-memory test databases).
    pub(crate) fn with_read_conn<T>(
        &self,
        f: impl FnOnce(&Connection) -> CoreResult<T>,
    ) -> CoreResult<T> {
        if let Some(ref reader) = self.reader {
            let guard = reader
                .lock()
                .map_err(|_| CoreError::Database("database reader mutex poisoned".to_string()))?;
            f(&guard)
        } else {
            self.with_conn(f)
        }
    }

    /// Offloads a database operation onto Tokio's blocking thread pool so async
    /// HTTP/proxy tasks never stall waiting on SQLite I/O or mutex locks.
    pub async fn run_blocking<T, F>(self: &Arc<Self>, f: F) -> CoreResult<T>
    where
        T: Send + 'static,
        F: FnOnce(&Database) -> CoreResult<T> + Send + 'static,
    {
        let db = Arc::clone(self);
        tokio::task::spawn_blocking(move || f(&db))
            .await
            .map_err(|e| CoreError::Database(format!("database worker task failed: {e}")))?
    }

    /// Returns `PRAGMA journal_mode` of the writer connection (used by tests).
    pub fn journal_mode(&self) -> CoreResult<String> {
        self.with_conn(|conn| Ok(conn.query_row("PRAGMA journal_mode", [], |row| row.get(0))?))
    }

    /// Returns `PRAGMA foreign_keys` of the writer connection (used by tests).
    pub fn foreign_keys_enabled(&self) -> CoreResult<bool> {
        self.with_conn(|conn| {
            let enabled: i64 = conn.query_row("PRAGMA foreign_keys", [], |row| row.get(0))?;
            Ok(enabled != 0)
        })
    }

    /// Returns `PRAGMA user_version` of the live schema (used by migration tests).
    pub fn schema_version(&self) -> CoreResult<i32> {
        self.with_read_conn(|conn| {
            let version: i32 = conn.query_row("PRAGMA user_version", [], |row| row.get(0))?;
            Ok(version)
        })
    }
}

fn configure_and_migrate(conn: &Connection) -> CoreResult<()> {
    // Configure busy_timeout BEFORE switching journal_mode so concurrent startups
    // wait gracefully instead of failing immediately with SQLITE_BUSY.
    conn.execute_batch("PRAGMA busy_timeout = 5000;")?;
    // WAL keeps readers non-blocking while a transfer writes progress rows.
    let journal_mode: String = conn.query_row("PRAGMA journal_mode = WAL", [], |row| row.get(0))?;
    if !journal_mode.eq_ignore_ascii_case("wal") && !journal_mode.eq_ignore_ascii_case("memory") {
        return Err(CoreError::Database(format!(
            "failed to enable WAL journal mode (got '{journal_mode}')"
        )));
    }
    conn.execute_batch("PRAGMA synchronous = NORMAL;\nPRAGMA foreign_keys = ON;")?;

    let mut version: i32 = conn.query_row("PRAGMA user_version", [], |row| row.get(0))?;
    if version > CURRENT_SCHEMA_VERSION {
        return Err(CoreError::Database(format!(
            "database schema version {version} is newer than supported version {CURRENT_SCHEMA_VERSION}"
        )));
    }
    if version < 1 {
        let tx = conn.unchecked_transaction()?;
        tx.execute_batch(MIGRATION_V1_SQL)?;
        tx.pragma_update(None, "user_version", 1)?;
        tx.commit()?;
        version = 1;
    }
    if version < 2 {
        let tx = conn.unchecked_transaction()?;
        tx.execute_batch(MIGRATION_V2_SQL)?;
        tx.pragma_update(None, "user_version", 2)?;
        tx.commit()?;
        version = 2;
    }
    if version < 3 {
        let tx = conn.unchecked_transaction()?;
        if !column_exists(&tx, "transfer_tasks", "delete_source")? {
            tx.execute(
                "ALTER TABLE transfer_tasks ADD COLUMN delete_source INTEGER NOT NULL DEFAULT 0",
                [],
            )?;
        }
        tx.pragma_update(None, "user_version", 3)?;
        tx.commit()?;
        version = 3;
    }
    if version < 4 {
        let tx = conn.unchecked_transaction()?;
        if !column_exists(&tx, "servers", "sort_order")? {
            tx.execute(
                "ALTER TABLE servers ADD COLUMN sort_order INTEGER NOT NULL DEFAULT 0",
                [],
            )?;
            let ids: Vec<String> = {
                let mut stmt =
                    tx.prepare("SELECT id FROM servers ORDER BY created_at ASC, id ASC")?;
                let rows = stmt
                    .query_map([], |row| row.get::<_, String>(0))?
                    .collect::<Result<Vec<_>, _>>()?;
                rows
            };
            for (idx, id) in ids.iter().enumerate() {
                let order = i64::try_from(idx).unwrap_or(i64::MAX);
                tx.execute(
                    "UPDATE servers SET sort_order = ?1 WHERE id = ?2",
                    rusqlite::params![order, id],
                )?;
            }
        }
        tx.pragma_update(None, "user_version", 4)?;
        tx.commit()?;
        version = 4;
    }
    if version < 5 {
        let tx = conn.unchecked_transaction()?;
        if !column_exists(&tx, "transfer_tasks", "error_code")? {
            tx.execute("ALTER TABLE transfer_tasks ADD COLUMN error_code TEXT", [])?;
        }
        tx.pragma_update(None, "user_version", 5)?;
        tx.commit()?;
        version = 5;
    }
    if version < 6 {
        let tx = conn.unchecked_transaction()?;
        if !column_exists(&tx, "playback_progress", "cover_path")? {
            tx.execute(
                "ALTER TABLE playback_progress ADD COLUMN cover_path TEXT",
                [],
            )?;
        }
        if !column_exists(&tx, "local_playback_progress", "cover_path")? {
            tx.execute(
                "ALTER TABLE local_playback_progress ADD COLUMN cover_path TEXT",
                [],
            )?;
        }
        tx.pragma_update(None, "user_version", CURRENT_SCHEMA_VERSION)?;
        tx.commit()?;
    }
    Ok(())
}

fn column_exists(conn: &Connection, table: &str, column: &str) -> CoreResult<bool> {
    let sql = format!("PRAGMA table_info({table})");
    let mut stmt = conn.prepare(&sql)?;
    let mut rows = stmt.query([])?;
    while let Some(row) = rows.next()? {
        let name: String = row.get(1)?;
        if name.eq_ignore_ascii_case(column) {
            return Ok(true);
        }
    }
    Ok(false)
}
