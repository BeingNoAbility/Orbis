//! Unix OS syscall wrappers (single-operation `unsafe` blocks with explicit `// SAFETY:`).

use std::ffi::CString;
use std::mem::MaybeUninit;
use std::os::unix::ffi::OsStrExt;
use std::path::Path;

use crate::models::StorageSpaceInfo;

pub(crate) fn is_dir_writable(dir: &Path) -> bool {
    let Ok(c_path) = CString::new(dir.as_os_str().as_bytes()) else {
        return false;
    };
    #[allow(unsafe_code)]
    // SAFETY: `c_path` is a valid, NUL-terminated C string living for the duration of `access(2)`.
    let rc = unsafe { libc::access(c_path.as_ptr(), libc::W_OK | libc::X_OK) };
    rc == 0
}

pub(crate) fn query_storage_space(dir: &Path) -> Option<StorageSpaceInfo> {
    let c_path = CString::new(dir.as_os_str().as_bytes()).ok()?;
    let mut stat = MaybeUninit::<libc::statvfs>::zeroed();
    #[allow(unsafe_code)]
    // SAFETY: `c_path` is a valid NUL-terminated path and `stat.as_mut_ptr()` points to
    // properly aligned writable storage for `libc::statvfs`.
    let rc = unsafe { libc::statvfs(c_path.as_ptr(), stat.as_mut_ptr()) };
    if rc != 0 {
        return None;
    }
    #[allow(unsafe_code)]
    // SAFETY: `libc::statvfs` returned `0`, guaranteeing the kernel initialized `stat`.
    let stat = unsafe { stat.assume_init() };

    let frsize = u128::from(stat.f_frsize);
    let bsize = u128::from(stat.f_bsize);
    let block_size = if frsize > 0 { frsize } else { bsize };
    if block_size == 0 {
        return None;
    }
    let total = u128::from(stat.f_blocks).saturating_mul(block_size);
    let free = u128::from(stat.f_bavail).saturating_mul(block_size);
    let used = total.saturating_sub(free);
    let total_i64 = i64::try_from(total).unwrap_or(i64::MAX);
    if total_i64 <= 0 {
        return None;
    }
    let free_i64 = i64::try_from(free).unwrap_or(i64::MAX).min(total_i64);
    let used_i64 = i64::try_from(used).unwrap_or(i64::MAX).min(total_i64);
    Some(StorageSpaceInfo {
        total_bytes: total_i64,
        used_bytes: used_i64,
        free_bytes: free_i64,
        is_aggregated: false,
        mount_count: 1,
    })
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
pub(crate) fn send_sigterm(pid: u32) -> bool {
    if pid == 0 {
        return false;
    }
    let Ok(raw_pid) = libc::pid_t::try_from(pid) else {
        return false;
    };
    if raw_pid <= 0 {
        return false;
    }
    #[allow(unsafe_code)]
    // SAFETY: `raw_pid` is verified strictly positive (`> 0`), so `kill(2)` targets only
    // that single child PID and can never signal a process group (`0`) or all processes (`-1`).
    let rc = unsafe { libc::kill(raw_pid, libc::SIGTERM) };
    rc == 0
}

#[cfg(target_os = "linux")]
fn pre_exec_set_pdeathsig(parent_pid: libc::pid_t) -> std::io::Result<()> {
    #[allow(unsafe_code)]
    // SAFETY: `PR_SET_PDEATHSIG` with `SIGTERM` is an async-signal-safe Linux syscall.
    let _ = unsafe { libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGTERM) };
    #[allow(unsafe_code)]
    // SAFETY: `getppid(2)` is async-signal-safe and requires no arguments.
    let ppid = unsafe { libc::getppid() };
    if ppid != parent_pid {
        #[allow(unsafe_code)]
        // SAFETY: `_exit(2)` is async-signal-safe and terminates the orphaned child.
        unsafe {
            libc::_exit(1);
        }
    }
    Ok(())
}

#[cfg(target_os = "linux")]
pub(crate) fn configure_linux_pdeathsig(cmd: &mut tokio::process::Command) {
    let Ok(parent_pid) = libc::pid_t::try_from(std::process::id()) else {
        return;
    };
    #[allow(unsafe_code)]
    // SAFETY: `pre_exec_set_pdeathsig` invokes only async-signal-safe syscalls
    // (`prctl`, `getppid`, `_exit`) without allocating or taking locks.
    unsafe {
        cmd.pre_exec(move || pre_exec_set_pdeathsig(parent_pid));
    }
}
