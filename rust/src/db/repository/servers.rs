use rusqlite::{params, OptionalExtension, Row};

use crate::db::Database;
use crate::error::{CoreError, CoreResult};
use crate::models::{ServerConfig, ServerType};

const SERVER_COLUMNS: &str = "id, name, server_type, base_url, username, password, root_path, \
                              allow_insecure_tls, max_concurrency, created_at, updated_at";

impl Database {
    /// Inserts or replaces a server row and returns the stored configuration.
    ///
    /// Passwords are never persisted to SQLite (they live exclusively in the OS
    /// Keychain / Keystore and are hydrated into memory at runtime), so the
    /// `servers.password` column is unconditionally scrubbed to `""`.
    pub fn upsert_server(&self, config: &ServerConfig) -> CoreResult<ServerConfig> {
        let mut config = config.clone().normalized();
        if config.id.trim().is_empty() {
            return Err(CoreError::InvalidArgument(
                "server id must not be empty".to_string(),
            ));
        }
        config.password.clear();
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
                 ) VALUES (?1, ?2, ?3, ?4, ?5, '', ?6, ?7, ?8, ?9, ?10, ?11)
                 ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    server_type = excluded.server_type,
                    base_url = excluded.base_url,
                    username = excluded.username,
                    password = '',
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
        max_concurrency: row.get::<_, i32>(8)?,
        created_at: row.get(9)?,
        updated_at: row.get(10)?,
    })
}
