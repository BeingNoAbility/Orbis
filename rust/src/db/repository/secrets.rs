use rusqlite::{params, OptionalExtension};

use crate::db::Database;
use crate::error::{CoreError, CoreResult};
use crate::models::normalize_virtual_path;

impl Database {
    /// Persists a folder password sealed with `enc:v2:` AEAD bound to `(server_id, path_prefix)`.
    ///
    /// Fails closed if the OS-Keychain-backed folder vault key has not been hydrated yet.
    pub fn save_folder_password(
        &self,
        server_id: &str,
        path_prefix: &str,
        password: &str,
        updated_at: i64,
    ) -> CoreResult<()> {
        let norm_prefix = normalize_virtual_path(path_prefix);
        let key = self.folder_key().ok_or_else(|| {
            CoreError::InvalidArgument(
                "folder vault key is not initialized; refusing to store plaintext secret"
                    .to_string(),
            )
        })?;
        let stored_value = crate::crypto::seal_secret_v2(&key, server_id, &norm_prefix, password)?;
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
        Ok(raw
            .and_then(|v| crate::crypto::open_secret(key.as_deref(), server_id, &norm_prefix, &v))
            .map(|(pwd, _)| pwd))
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
            let prefix = normalize_virtual_path(&raw_prefix);
            let Some((password, _)) =
                crate::crypto::open_secret(key.as_deref(), server_id, &prefix, &raw_password)
            else {
                continue;
            };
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

    /// Re-seals any legacy plaintext or `enc:v1:` folder password rows into `enc:v2:`
    /// bound to their `(server_id, path_prefix)` AAD inside a single transaction.
    pub fn reseal_legacy_folder_passwords(&self) -> CoreResult<usize> {
        let Some(key) = self.folder_key() else {
            return Ok(0);
        };
        self.with_conn(|conn| {
            let tx = conn.unchecked_transaction()?;
            let rows: Vec<(String, String, String)> = {
                let mut stmt =
                    tx.prepare("SELECT server_id, path_prefix, password FROM folder_passwords")?;
                let collected = stmt
                    .query_map([], |row| {
                        Ok((
                            row.get::<_, String>(0)?,
                            row.get::<_, String>(1)?,
                            row.get::<_, String>(2)?,
                        ))
                    })?
                    .collect::<Result<Vec<_>, _>>()?;
                collected
            };
            let mut resealed = 0usize;
            for (server_id, raw_prefix, raw_password) in rows {
                let norm_prefix = normalize_virtual_path(&raw_prefix);
                let Some((plaintext, needs_reseal)) = crate::crypto::open_secret(
                    Some(&key),
                    &server_id,
                    &norm_prefix,
                    &raw_password,
                ) else {
                    continue;
                };
                if !needs_reseal {
                    continue;
                }
                let sealed =
                    crate::crypto::seal_secret_v2(&key, &server_id, &norm_prefix, &plaintext)?;
                tx.execute(
                    "UPDATE folder_passwords SET password = ?1 WHERE server_id = ?2 AND path_prefix = ?3",
                    params![sealed, server_id, raw_prefix],
                )?;
                resealed += 1;
            }
            tx.commit()?;
            Ok(resealed)
        })
    }
}
