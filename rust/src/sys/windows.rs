//! Windows OS syscall wrappers (single-operation `unsafe` blocks with explicit `// SAFETY:`).

use std::iter::once;
use std::mem::MaybeUninit;
use std::os::windows::ffi::OsStrExt;
use std::path::Path;
use std::ptr::{null, null_mut};

use windows_sys::Win32::Foundation::{CloseHandle, GetLastError, HANDLE, INVALID_HANDLE_VALUE};
use windows_sys::Win32::Storage::FileSystem::{
    CreateFileW, GetDiskFreeSpaceExW, GetVolumeInformationW, GetVolumePathNameW, FILE_ADD_FILE,
    FILE_ADD_SUBDIRECTORY, FILE_FLAG_BACKUP_SEMANTICS, FILE_SHARE_DELETE, FILE_SHARE_READ,
    FILE_SHARE_WRITE, OPEN_EXISTING,
};
use windows_sys::Win32::System::JobObjects::{
    AssignProcessToJobObject, CreateJobObjectW, JobObjectExtendedLimitInformation,
    SetInformationJobObject, JOBOBJECT_EXTENDED_LIMIT_INFORMATION,
    JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE,
};

use super::classify_win32_dir_access_error;
use crate::models::StorageSpaceInfo;

fn is_windows_volume_read_only(wide_dir: &[u16]) -> Option<bool> {
    const FILE_READ_ONLY_VOLUME: u32 = 0x0008_0000;

    let buf_len = wide_dir.len().max(260).saturating_add(16);
    let buf_len_u32 = u32::try_from(buf_len).ok()?;
    let mut vol_root = vec![0u16; buf_len];
    #[allow(unsafe_code)]
    // SAFETY: `wide_dir` is NUL-terminated UTF-16 and `vol_root` has writable capacity `buf_len_u32`.
    let ok_root =
        unsafe { GetVolumePathNameW(wide_dir.as_ptr(), vol_root.as_mut_ptr(), buf_len_u32) };
    if ok_root == 0 {
        return None;
    }

    let mut fs_flags: u32 = 0;
    #[allow(unsafe_code)]
    // SAFETY: `vol_root` was NUL-terminated by `GetVolumePathNameW`, optional output buffers
    // are null with zero length, and `&mut fs_flags` is a valid writable `u32`.
    let ok_info = unsafe {
        GetVolumeInformationW(
            vol_root.as_ptr(),
            null_mut(),
            0,
            null_mut(),
            null_mut(),
            &mut fs_flags,
            null_mut(),
            0,
        )
    };
    if ok_info == 0 {
        return None;
    }
    Some((fs_flags & FILE_READ_ONLY_VOLUME) != 0)
}

pub(crate) fn is_dir_writable(dir: &Path) -> bool {
    let wide: Vec<u16> = dir.as_os_str().encode_wide().chain(once(0)).collect();
    if is_windows_volume_read_only(&wide) == Some(true) {
        return false;
    }
    #[allow(unsafe_code)]
    // SAFETY: `wide` is a NUL-terminated UTF-16 path; null security attributes & template handle
    // are permitted by `CreateFileW`.
    let handle = unsafe {
        CreateFileW(
            wide.as_ptr(),
            FILE_ADD_FILE | FILE_ADD_SUBDIRECTORY,
            FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
            null(),
            OPEN_EXISTING,
            FILE_FLAG_BACKUP_SEMANTICS,
            null_mut(),
        )
    };
    if handle != INVALID_HANDLE_VALUE {
        #[allow(unsafe_code)]
        // SAFETY: `handle` was just returned valid by `CreateFileW` and is closed once here.
        let _ = unsafe { CloseHandle(handle) };
        return true;
    }
    #[allow(unsafe_code)]
    // SAFETY: `GetLastError` reads the calling thread's last Win32 error code with no preconditions.
    let err = unsafe { GetLastError() };
    match classify_win32_dir_access_error(err) {
        Some(result) => result,
        None => is_windows_volume_read_only(&wide)
            .map(|ro| !ro)
            .unwrap_or(false),
    }
}

pub(crate) fn query_storage_space(dir: &Path) -> Option<StorageSpaceInfo> {
    let wide: Vec<u16> = dir.as_os_str().encode_wide().chain(once(0)).collect();
    let mut free_avail: u64 = 0;
    let mut total_bytes: u64 = 0;
    let mut total_free: u64 = 0;
    #[allow(unsafe_code)]
    // SAFETY: `wide` is NUL-terminated UTF-16 and all three output pointers reference valid `u64`s.
    let ok = unsafe {
        GetDiskFreeSpaceExW(
            wide.as_ptr(),
            &mut free_avail,
            &mut total_bytes,
            &mut total_free,
        )
    };
    if ok == 0 || total_bytes == 0 {
        return None;
    }
    let total_i64 = i64::try_from(total_bytes).unwrap_or(i64::MAX);
    let free_i64 = i64::try_from(free_avail).unwrap_or(i64::MAX).min(total_i64);
    let used_i64 = total_i64.saturating_sub(free_i64);
    Some(StorageSpaceInfo {
        total_bytes: total_i64,
        used_bytes: used_i64,
        free_bytes: free_i64,
        is_aggregated: false,
        mount_count: 1,
    })
}

/// Owned Windows Job Object handle that terminates assigned child processes on close.
pub(crate) struct WinJobHandle(HANDLE);

impl std::fmt::Debug for WinJobHandle {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("WinJobHandle").finish_non_exhaustive()
    }
}

#[allow(unsafe_code)]
// SAFETY: Win32 kernel `HANDLE` values are process-wide descriptors safe to move across threads.
unsafe impl Send for WinJobHandle {}

#[allow(unsafe_code)]
// SAFETY: `WinJobHandle` exposes no unsynchronized mutation; `CloseHandle` runs solely in `Drop`.
unsafe impl Sync for WinJobHandle {}

impl Drop for WinJobHandle {
    fn drop(&mut self) {
        if !self.0.is_null() && self.0 != INVALID_HANDLE_VALUE {
            #[allow(unsafe_code)]
            // SAFETY: `self.0` is an owned valid Job Object handle closed exactly once on drop.
            let _ = unsafe { CloseHandle(self.0) };
        }
    }
}

pub(crate) fn attach_win_job_object(child: &tokio::process::Child) -> Option<WinJobHandle> {
    let raw_handle = child.raw_handle()?;
    #[allow(unsafe_code)]
    // SAFETY: Passing null security attributes and null name creates an anonymous Job Object.
    let job = unsafe { CreateJobObjectW(null_mut(), null()) };
    if job.is_null() || job == INVALID_HANDLE_VALUE {
        return None;
    }
    let job_guard = WinJobHandle(job);
    let info_uninit = MaybeUninit::<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>::zeroed();
    #[allow(unsafe_code)]
    // SAFETY: `JOBOBJECT_EXTENDED_LIMIT_INFORMATION` is a C POD struct where all-zero is valid.
    let mut info = unsafe { info_uninit.assume_init() };
    info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    let info_size = u32::try_from(size_of::<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>()).ok()?;
    #[allow(unsafe_code)]
    // SAFETY: `job_guard.0` is a valid Job Object handle and `&info` points to `info_size` valid bytes.
    let ok_info = unsafe {
        SetInformationJobObject(
            job_guard.0,
            JobObjectExtendedLimitInformation,
            (&raw const info).cast(),
            info_size,
        )
    };
    if ok_info == 0 {
        return None;
    }
    #[allow(unsafe_code)]
    // SAFETY: `job_guard.0` and `raw_handle` are valid kernel handles for the active child process.
    let ok_assign = unsafe { AssignProcessToJobObject(job_guard.0, raw_handle) };
    if ok_assign == 0 {
        return None;
    }
    Some(job_guard)
}
