//! Child process spawning, graceful shutdown, env-only bootstrap password passing,
//! `admin random` password reset, version probing, and redacted bounded log collection.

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
use zeroize::Zeroizing;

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

/// Strips ANSI CSI escape sequences (e.g. `\x1b[32m`, `\x1b[0m`) from CLI output.
fn strip_ansi_codes(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut chars = input.chars().peekable();
    while let Some(ch) = chars.next() {
        if ch == '\x1b' {
            if chars.peek() == Some(&'[') {
                let _ = chars.next();
                for seq_ch in chars.by_ref() {
                    if ('@'..='~').contains(&seq_ch) {
                        break;
                    }
                }
            }
            continue;
        }
        out.push(ch);
    }
    out
}

/// Parses the generated admin password from `openlist admin random` output
/// (tolerating ANSI color codes and optional logrus prefixes).
pub fn parse_admin_random_password(output: &str) -> Option<String> {
    let cleaned = strip_ansi_codes(output);
    let mut found: Option<String> = None;
    for line in cleaned.lines() {
        let trimmed = line.trim();
        let lower = trimmed.to_ascii_lowercase();
        let Some(idx) = lower.find("password:") else {
            continue;
        };
        let value_start = idx.saturating_add("password:".len());
        let Some(rest) = trimmed.get(value_start..) else {
            continue;
        };
        if let Some(token) = rest.split_whitespace().next() {
            if !token.is_empty() && token != "***" {
                found = Some(token.to_string());
            }
        }
    }
    found
}

/// Redacts an optional bootstrap secret and any OpenList `"initial password is: ..."`
/// stdout banner from a log line before storing it in the in-memory ring buffer.
pub fn redact_log_line(line: &str, secret: Option<&str>) -> String {
    let mut out = match secret {
        Some(sec) if !sec.is_empty() => line.replace(sec, "***"),
        _ => line.to_string(),
    };
    const MARKER: &str = "initial password is:";
    let lower = out.to_ascii_lowercase();
    if let Some(idx) = lower.find(MARKER) {
        let prefix_end = idx.saturating_add(MARKER.len());
        if let Some(prefix) = out.get(..prefix_end) {
            out = format!("{prefix} ***");
        }
    }
    out
}

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
pub(super) fn spawn_server_process(
    bin: &Path,
    data_dir: &Path,
    root_dir: &Path,
    port: u16,
    initial_admin_password: Option<&str>,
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
    if let Some(pwd) = initial_admin_password.filter(|p| !p.is_empty()) {
        cmd.env("OPENLIST_ADMIN_PASSWORD", pwd);
    }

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

/// Resets OpenList's `admin` password via `openlist admin random --data <dir> --log-std`
/// (zero secret in CLI argv) and returns the parsed generated password.
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
pub(super) async fn run_admin_random(bin: &Path, data_dir: &Path) -> CoreResult<String> {
    let mut cmd = Command::new(bin);
    cmd.arg("admin")
        .arg("random")
        .arg("--data")
        .arg(data_dir)
        .arg("--log-std")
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
        .map_err(|_| CoreError::Io("timed out resetting OpenList admin password".to_string()))?
        .map_err(|e| CoreError::Io(format!("failed running `openlist admin random`: {e}")))?;
    let out_txt = String::from_utf8_lossy(&out.stdout);
    let err_txt = String::from_utf8_lossy(&out.stderr);
    let combined = format!("{out_txt}\n{err_txt}");
    if !out.status.success() || combined.contains("failed get admin user") {
        let sanitized = redact_log_line(&strip_ansi_codes(&combined), None);
        return Err(CoreError::Io(format!(
            "openlist admin random failed ({}): {}",
            out.status,
            sanitized.trim()
        )));
    }
    parse_admin_random_password(&combined).ok_or_else(|| {
        CoreError::Io(
            "openlist admin random succeeded but did not print a password line".to_string(),
        )
    })
}

/// Collects stdout/stderr log lines into the bounded ring buffer, capping each
/// individual line at 64 KiB and redacting any bootstrap admin secret before storage.
#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
pub(super) fn spawn_log_reader<R>(
    state: Arc<Mutex<SidecarRuntime>>,
    reader: R,
    redact_secret: Option<Arc<Zeroizing<String>>>,
) where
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
            let secret_ref = redact_secret.as_deref().map(|s| s.as_str());
            let sanitized = redact_log_line(cleaned, secret_ref);
            let entry = if discarded {
                format!("{sanitized} [truncated]")
            } else {
                sanitized
            };
            let mut guard = state.lock().await;
            guard.logs.push_back(entry);
            while guard.logs.len() > MAX_LOG_LINES {
                guard.logs.pop_front();
            }
        }
    });
}
