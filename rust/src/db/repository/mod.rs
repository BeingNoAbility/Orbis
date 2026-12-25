//! Synchronous CRUD surface of the Orbis SQLite store.
//!
//! Every function here locks the connection mutex for a single short SQLite
//! operation and releases it before returning, so no `std::sync::MutexGuard` is
//! ever held across `.await`.

mod dir_cache;
mod playback;
mod secrets;
mod servers;
mod transfers;

pub use dir_cache::DirCacheRow;
pub use playback::normalize_playback_cover_path;
pub use transfers::{TransferChunkRow, TransferProgressUpdate};

/// Escapes SQL `LIKE` wildcard characters using `\` as the escape character.
pub(super) fn escape_like(value: &str) -> String {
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
