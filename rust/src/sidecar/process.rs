//! Child process spawning, graceful shutdown, env-only admin password initialization,
//! version probing, and line-bounded stdout/stderr log collection.

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
use std::path::Path;
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
use std::process::Stdio;
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
use std::sync::Arc;
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
use std::time::Duration;

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
use tokio::io::{AsyncBufReadExt, BufReader};
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
use tokio::process::{Child, Command};
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
use tokio::sync::Mutex;

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
use super::status::SidecarRuntime;
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
use crate::error::{CoreError, CoreResult};

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
pub(super) const MAX_LOG_LINES: usize = 200;
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
const MAX_LOG_LINE_BYTES: usize = 64 * 1024;

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
pub(super) struct RunningProcess {
    pub(super) child: Child,
    pub(super) port: u16,
    #[cfg(target_os = "windows")]
    _job: Option<crate::sys::WinJobHandle>,
}

/// Extracts a concise version string (e.g. `v4.2.10`) from `openlist version` output.
pub fn extract_version_from_output(output: &str) -> Option<String> {
    for line in output.lines() {
        let trimmed = line.trim();
        if let Some(rest) = trimmed
            .strip_prefix("Version:")
            .or_else(|| trimmed.strip_prefix("version:"))
        {
            let v = rest.trim();
            if !v.is_empty() {
                return Some(v.to_string());
            }
        }
    }
    for token in output.split_whitespace() {
        let cleaned =
            token.trim_matches(|c: char| !c.is_ascii_alphanumeric() && c != '.' && c != '-');
        if let Some(rest) = cleaned.strip_prefix('v') {
            if cleaned.len() >= 4
                && rest.chars().next().is_some_and(|c| c.is_ascii_digit())
                && cleaned.contains('.')
            {
                return Some(cleaned.to_string());
            }
        }
    }
    None
}

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
pub(super) fn spawn_server_process(
    bin: &Path,
    data_dir: &Path,
    root_dir: &Path,
    port: u16,
) -> CoreResult<RunningProcess> {
    let mut cmd = Command::new(bin);
    cmd.arg("server")
        .arg("--data")
        .arg(data_dir)
        .arg("--log-std")
        .current_dir(root_dir)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true);

    #[cfg(target_os = "windows")]
    {
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        cmd.creation_flags(CREATE_NO_WINDOW);
    }

    #[cfg(target_os = "linux")]
    crate::sys::configure_linux_pdeathsig(&mut cmd);

    let child = cmd
        .spawn()
        .map_err(|e| CoreError::Io(format!("failed spawning OpenList sidecar: {e}")))?;

    #[cfg(target_os = "windows")]
    let job = crate::sys::attach_win_job_object(&child);

    Ok(RunningProcess {
        child,
        port,
        #[cfg(target_os = "windows")]
        _job: job,
    })
}

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
pub(super) async fn stop_process(mut proc: RunningProcess) {
    #[cfg(any(target_os = "linux", target_os = "macos"))]
    if let Some(pid) = proc.child.id() {
        crate::sys::send_sigterm(pid);
        let _ = tokio::time::timeout(Duration::from_millis(2200), proc.child.wait()).await;
    }
    if matches!(proc.child.try_wait(), Ok(None)) {
        let _ = proc.child.kill().await;
        let _ = proc.child.wait().await;
    }
}

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
pub(super) async fn probe_binary_version(bin: &Path) -> CoreResult<String> {
    let mut cmd = Command::new(bin);
    cmd.arg("version")
        .kill_on_drop(true)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    #[cfg(target_os = "windows")]
    {
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        cmd.creation_flags(CREATE_NO_WINDOW);
    }
    let out = tokio::time::timeout(Duration::from_secs(6), cmd.output())
        .await
        .map_err(|_| CoreError::Io("timed out running `openlist version`".to_string()))?
        .map_err(|e| CoreError::Io(format!("failed executing binary: {e}")))?;
    let combined = format!(
        "{}\n{}",
        String::from_utf8_lossy(&out.stdout),
        String::from_utf8_lossy(&out.stderr)
    );
    if !out.status.success() {
        return Err(CoreError::Io(format!(
            "binary version check failed ({}): {}",
            out.status,
            combined.trim()
        )));
    }
    Ok(extract_version_from_output(&combined).unwrap_or_else(|| "installed".to_string()))
}

/// Initializes or updates OpenList's admin password strictly via the
/// `OPENLIST_ADMIN_PASSWORD` environment variable (never exposing the secret in CLI argv).
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
pub(super) async fn run_admin_set(bin: &Path, data_dir: &Path, password: &str) -> CoreResult<()> {
    let mut cmd = Command::new(bin);
    cmd.arg("admin")
        .arg("set")
        .arg("--data")
        .arg(data_dir)
        .arg("--log-std")
        .env("OPENLIST_ADMIN_PASSWORD", password)
        .kill_on_drop(true)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    if let Some(parent) = data_dir.parent() {
        cmd.current_dir(parent);
    }
    #[cfg(target_os = "windows")]
    {
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        cmd.creation_flags(CREATE_NO_WINDOW);
    }
    let out = tokio::time::timeout(Duration::from_secs(20), cmd.output())
        .await
        .map_err(|_| CoreError::Io("timed out initializing OpenList admin password".to_string()))?
        .map_err(|e| CoreError::Io(format!("failed running `openlist admin set`: {e}")))?;
    let err_txt = String::from_utf8_lossy(&out.stderr);
    let out_txt = String::from_utf8_lossy(&out.stdout);
    let combined = format!("{err_txt} {out_txt}");
    if !out.status.success() || combined.contains("failed get admin user") {
        let sanitized = if password.is_empty() {
            combined.trim().to_string()
        } else {
            combined.replace(password, "***").trim().to_string()
        };
        return Err(CoreError::Io(format!(
            "openlist admin set failed ({}): {sanitized}",
            out.status,
        )));
    }
    Ok(())
}

/// Collects stdout/stderr log lines into the bounded ring buffer, capping each
/// individual line at 64 KiB so a runaway child process cannot cause OOM.
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
pub(super) fn spawn_log_reader<R>(state: Arc<Mutex<SidecarRuntime>>, reader: R)
where
    R: tokio::io::AsyncRead + Unpin + Send + 'static,
{
    tokio::spawn(async move {
        let mut buf_reader = BufReader::new(reader);
        let mut line_buf = Vec::new();
        loop {
            line_buf.clear();
            let mut discarded = false;
            loop {
                let available = match buf_reader.fill_buf().await {
                    Ok(buf) => buf,
                    Err(_) => return,
                };
                if available.is_empty() {
                    break;
                }
                let (consume_len, found_nl) = match available.iter().position(|&b| b == b'\n') {
                    Some(pos) => (pos + 1, true),
                    None => (available.len(), false),
                };
                if line_buf.len() < MAX_LOG_LINE_BYTES {
                    let take = consume_len.min(MAX_LOG_LINE_BYTES - line_buf.len());
                    if let Some(slice) = available.get(..take) {
                        line_buf.extend_from_slice(slice);
                    }
                    if take < consume_len {
                        discarded = true;
                    }
                } else {
                    discarded = true;
                }
                buf_reader.consume(consume_len);
                if found_nl {
                    break;
                }
            }
            if line_buf.is_empty() && !discarded {
                break;
            }
            let raw = String::from_utf8_lossy(&line_buf);
            let cleaned = raw.trim();
            if cleaned.is_empty() {
                continue;
            }
            let entry = if discarded {
                format!("{cleaned} [truncated]")
            } else {
                cleaned.to_string()
            };
            let mut guard = state.lock().await;
            guard.logs.push_back(entry);
            while guard.logs.len() > MAX_LOG_LINES {
                guard.logs.pop_front();
            }
        }
    });
}
