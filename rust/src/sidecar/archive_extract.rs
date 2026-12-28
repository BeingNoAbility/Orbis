//! Size-bounded binary extraction (`.tar.gz` / `.zip` / raw) and atomic installation.

use std::io::{Read, Write};
use std::path::Path;

use crate::error::{CoreError, CoreResult};
use crate::storage::local::map_local_io_error;

/// Hard safety cap on the extracted OpenList binary size (256 MiB).
const MAX_BINARY_BYTES: u64 = 256 * 1024 * 1024;

fn finalize_binary(tmp_path: &Path, target_bin: &Path) -> CoreResult<()> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mut perms = std::fs::metadata(tmp_path)
            .map_err(|e| CoreError::Io(format!("failed reading binary metadata: {e}")))?
            .permissions();
        perms.set_mode(0o755);
        std::fs::set_permissions(tmp_path, perms)
            .map_err(|e| CoreError::Io(format!("failed chmod +x on OpenList binary: {e}")))?;
    }
    // On Windows, `rename` fails if the destination file already exists; on POSIX,
    // `rename(2)` atomically replaces the target without a gap where no binary exists.
    #[cfg(windows)]
    if target_bin.exists() {
        let _ = std::fs::remove_file(target_bin);
    }
    std::fs::rename(tmp_path, target_bin)
        .map_err(|e| map_local_io_error(&e, "failed installing OpenList binary"))?;
    Ok(())
}

pub(super) fn copy_raw_binary(src: &Path, target_bin: &Path) -> CoreResult<()> {
    let meta = std::fs::metadata(src)
        .map_err(|e| map_local_io_error(&e, "failed reading source binary metadata"))?;
    if meta.len() > MAX_BINARY_BYTES {
        return Err(CoreError::Unsupported(format!(
            "binary exceeds maximum allowed size ({} MiB)",
            MAX_BINARY_BYTES / (1024 * 1024)
        )));
    }
    if let Some(parent) = target_bin.parent() {
        std::fs::create_dir_all(parent)
            .map_err(|e| map_local_io_error(&e, "failed creating bin dir"))?;
    }
    let tmp = target_bin.with_extension("tmp");
    if let Err(e) = std::fs::copy(src, &tmp) {
        let _ = std::fs::remove_file(&tmp);
        return Err(map_local_io_error(&e, "failed copying binary"));
    }
    if let Err(e) = finalize_binary(&tmp, target_bin) {
        let _ = std::fs::remove_file(&tmp);
        return Err(e);
    }
    Ok(())
}

fn is_openlist_binary_entry(entry_name: &str) -> bool {
    let base = entry_name
        .rsplit(['/', '\\'])
        .next()
        .unwrap_or(entry_name)
        .to_ascii_lowercase();
    base == "openlist" || base == "openlist.exe"
}

fn copy_bounded<R: Read>(reader: R, out: &mut std::fs::File) -> CoreResult<()> {
    let mut limited = reader.take(MAX_BINARY_BYTES + 1);
    let mut buf = [0u8; 64 * 1024];
    let mut written: u64 = 0;
    loop {
        let n = limited
            .read(&mut buf)
            .map_err(|e| CoreError::Io(format!("failed reading archive binary: {e}")))?;
        if n == 0 {
            break;
        }
        let n_u64 = u64::try_from(n).unwrap_or(u64::MAX);
        written = written.saturating_add(n_u64);
        if written > MAX_BINARY_BYTES {
            return Err(CoreError::Unsupported(format!(
                "extracted OpenList binary exceeds maximum allowed size ({} MiB)",
                MAX_BINARY_BYTES / (1024 * 1024)
            )));
        }
        let slice = buf
            .get(..n)
            .ok_or_else(|| CoreError::Io("invalid read buffer length".to_string()))?;
        out.write_all(slice)
            .map_err(|e| CoreError::Io(format!("failed writing extracted binary: {e}")))?;
    }
    Ok(())
}

pub(super) fn extract_tar_gz_binary(archive_path: &Path, target_bin: &Path) -> CoreResult<()> {
    if let Some(parent) = target_bin.parent() {
        std::fs::create_dir_all(parent)
            .map_err(|e| map_local_io_error(&e, "failed creating bin dir"))?;
    }
    let file = std::fs::File::open(archive_path)
        .map_err(|e| map_local_io_error(&e, "failed opening tar.gz"))?;
    let gz = flate2::read::GzDecoder::new(file);
    let mut archive = tar::Archive::new(gz);
    let entries = archive
        .entries()
        .map_err(|e| CoreError::Io(format!("failed reading tar.gz entries: {e}")))?;

    let tmp = target_bin.with_extension("tmp");
    for entry_res in entries {
        let entry = entry_res.map_err(|e| CoreError::Io(format!("corrupt tar entry: {e}")))?;
        if !entry.header().entry_type().is_file() {
            continue;
        }
        let path_str = entry
            .path()
            .map(|p| p.to_string_lossy().to_string())
            .unwrap_or_default();
        if is_openlist_binary_entry(&path_str) {
            let mut out = std::fs::File::create(&tmp)
                .map_err(|e| CoreError::Io(format!("failed creating tmp binary: {e}")))?;
            if let Err(err) = copy_bounded(entry, &mut out) {
                drop(out);
                let _ = std::fs::remove_file(&tmp);
                return Err(err);
            }
            drop(out);
            if let Err(err) = finalize_binary(&tmp, target_bin) {
                let _ = std::fs::remove_file(&tmp);
                return Err(err);
            }
            return Ok(());
        }
    }
    Err(CoreError::InvalidArgument(
        "archive did not contain an `openlist` executable".to_string(),
    ))
}

pub(super) fn extract_zip_binary(archive_path: &Path, target_bin: &Path) -> CoreResult<()> {
    if let Some(parent) = target_bin.parent() {
        std::fs::create_dir_all(parent)
            .map_err(|e| map_local_io_error(&e, "failed creating bin dir"))?;
    }
    let file = std::fs::File::open(archive_path)
        .map_err(|e| map_local_io_error(&e, "failed opening zip"))?;
    let mut zip = zip::ZipArchive::new(file)
        .map_err(|e| CoreError::Io(format!("invalid zip archive: {e}")))?;

    let tmp = target_bin.with_extension("tmp");
    for i in 0..zip.len() {
        let entry = zip
            .by_index(i)
            .map_err(|e| CoreError::Io(format!("corrupt zip entry: {e}")))?;
        if entry.is_dir() {
            continue;
        }
        let entry_name = entry
            .name()
            .map_err(|e| CoreError::Io(format!("invalid zip entry name: {e}")))?;
        if is_openlist_binary_entry(entry_name.as_ref()) {
            let mut out = std::fs::File::create(&tmp)
                .map_err(|e| CoreError::Io(format!("failed creating tmp binary: {e}")))?;
            if let Err(err) = copy_bounded(entry, &mut out) {
                drop(out);
                let _ = std::fs::remove_file(&tmp);
                return Err(err);
            }
            drop(out);
            if let Err(err) = finalize_binary(&tmp, target_bin) {
                let _ = std::fs::remove_file(&tmp);
                return Err(err);
            }
            return Ok(());
        }
    }
    Err(CoreError::InvalidArgument(
        "zip archive did not contain an `openlist` executable".to_string(),
    ))
}
