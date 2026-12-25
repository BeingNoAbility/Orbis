//! Isolated OS syscall leaf module.
//!
//! All hand-written `unsafe` code in `rust_lib_orbis` is strictly confined to
//! `crate::sys::{unix, windows}`. Every other module compiles under crate-wide
//! `unsafe_code = "deny"`.

#[cfg(unix)]
mod unix;
#[cfg(windows)]
mod windows;

use std::path::Path;

use crate::models::StorageSpaceInfo;

/// Checks whether the current process can create, modify, or delete entries inside `dir`.
pub(crate) fn is_dir_writable(dir: &Path) -> bool {
    #[cfg(unix)]
    {
        unix::is_dir_writable(dir)
    }
    #[cfg(windows)]
    {
        windows::is_dir_writable(dir)
    }
    #[cfg(not(any(unix, windows)))]
    {
        let _ = dir;
        false
    }
}

/// Queries total/used/available capacity for the volume hosting `dir`.
pub(crate) fn query_storage_space(dir: &Path) -> Option<StorageSpaceInfo> {
    #[cfg(unix)]
    {
        unix::query_storage_space(dir)
    }
    #[cfg(windows)]
    {
        windows::query_storage_space(dir)
    }
    #[cfg(not(any(unix, windows)))]
    {
        let _ = dir;
        None
    }
}

/// Pure classifier for Win32 `GetLastError()` codes returned when probing directory write access.
#[cfg(any(windows, test))]
pub(crate) fn classify_win32_dir_access_error(code: u32) -> Option<bool> {
    const WIN32_ERROR_INVALID_FUNCTION: u32 = 1;
    const WIN32_ERROR_ACCESS_DENIED: u32 = 5;
    const WIN32_ERROR_WRITE_PROTECT: u32 = 19;
    const WIN32_ERROR_NOT_SUPPORTED: u32 = 50;
    const WIN32_ERROR_INVALID_PARAMETER: u32 = 87;
    const WIN32_ERROR_PRIVILEGE_NOT_HELD: u32 = 1314;
    const WIN32_ERROR_CANT_ACCESS_FILE: u32 = 1920;

    match code {
        WIN32_ERROR_ACCESS_DENIED
        | WIN32_ERROR_WRITE_PROTECT
        | WIN32_ERROR_PRIVILEGE_NOT_HELD
        | WIN32_ERROR_CANT_ACCESS_FILE => Some(false),
        WIN32_ERROR_INVALID_FUNCTION
        | WIN32_ERROR_NOT_SUPPORTED
        | WIN32_ERROR_INVALID_PARAMETER => None,
        _ => Some(false),
    }
}

/// Sends a graceful `SIGTERM` to a child process ID on Desktop Unix (`pid` must be strictly positive).
#[cfg(any(target_os = "linux", target_os = "macos"))]
pub(crate) fn send_sigterm(pid: u32) -> bool {
    unix::send_sigterm(pid)
}

/// Configures `PR_SET_PDEATHSIG(SIGTERM)` on a Linux child process prior to `exec`.
#[cfg(target_os = "linux")]
pub(crate) fn configure_linux_pdeathsig(cmd: &mut tokio::process::Command) {
    unix::configure_linux_pdeathsig(cmd);
}

#[cfg(windows)]
pub(crate) use windows::{attach_win_job_object, WinJobHandle};
