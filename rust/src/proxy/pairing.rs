//! Ephemeral LAN QR pairing server for Android TV zero-typing setup.
//!
//! When TV mode starts pairing, this server binds an ephemeral port with a
//! one-time random `token` and a 6-digit `pin`:
//! * `GET /pair/{token}` serves a self-contained mobile HTML form so any phone
//!   browser (or Orbis Mobile) can scan the TV QR code and push a server config.
//! * `POST /pair/{token}` validates `token` + `pin`, accepts the JSON server
//!   payload, notifies the TV listener, and marks the session consumed (`410 Gone`
//!   on any replay).

use std::net::SocketAddr;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::response::{Html, IntoResponse, Response};
use axum::routing::get;
use axum::Router;
use bytes::Bytes;
use serde::{Deserialize, Serialize};
use tokio::net::TcpListener;
use tokio::sync::{Mutex, Notify};
use uuid::Uuid;

use crate::error::{CoreError, CoreResult};
use crate::models::{ServerConfig, ServerType};
use crate::transfer::manager::now_ms;

/// JSON payload submitted by the phone to pair a site with the TV.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PairingPayload {
    pub pin: String,
    pub name: String,
    pub server_type: String,
    pub base_url: String,
    #[serde(default)]
    pub username: String,
    #[serde(default)]
    pub password: String,
    #[serde(default = "default_root")]
    pub root_path: String,
    #[serde(default)]
    pub allow_insecure_tls: bool,
}

fn default_root() -> String {
    "/".to_string()
}

const MAX_FAILED_PIN_ATTEMPTS: usize = 5;
const PAIRING_TTL: Duration = Duration::from_secs(300);

#[derive(Clone)]
struct PairingState {
    token: String,
    pin: String,
    created_at: Instant,
    failed_attempts: Arc<AtomicUsize>,
    consumed: Arc<AtomicBool>,
    received: Arc<Mutex<Option<ServerConfig>>>,
    notify: Arc<Notify>,
}

/// Active LAN QR pairing session.
pub struct PairingServer {
    addr: SocketAddr,
    token: String,
    pin: String,
    received: Arc<Mutex<Option<ServerConfig>>>,
    notify: Arc<Notify>,
    abort_handle: tokio::task::AbortHandle,
}

impl Drop for PairingServer {
    fn drop(&mut self) {
        self.abort_handle.abort();
    }
}

impl PairingServer {
    /// Starts an ephemeral pairing server on `bind_addr` (e.g., `"0.0.0.0:0"` or `"127.0.0.1:0"`).
    pub async fn start(runtime: &tokio::runtime::Handle, bind_addr: &str) -> CoreResult<Self> {
        let listener = TcpListener::bind(bind_addr)
            .await
            .map_err(|e| CoreError::Io(format!("failed to bind pairing server: {e}")))?;
        let addr = listener
            .local_addr()
            .map_err(|e| CoreError::Io(format!("failed to read pairing addr: {e}")))?;

        let token = Uuid::new_v4().simple().to_string();
        let pin_bytes = Uuid::new_v4();
        let raw = pin_bytes.as_bytes();
        let pin_num = u32::from_le_bytes([raw[0], raw[1], raw[2], raw[3]]) % 1_000_000;
        let pin = format!("{pin_num:06}");

        let received = Arc::new(Mutex::new(None));
        let notify = Arc::new(Notify::new());
        let state = PairingState {
            token: token.clone(),
            pin: pin.clone(),
            created_at: Instant::now(),
            failed_attempts: Arc::new(AtomicUsize::new(0)),
            consumed: Arc::new(AtomicBool::new(false)),
            received: Arc::clone(&received),
            notify: Arc::clone(&notify),
        };

        let app = Router::new()
            .route("/pair/{token}", get(handle_form).post(handle_submit))
            .with_state(state);

        let join = runtime.spawn(async move {
            let _ = axum::serve(listener, app).await;
        });

        Ok(Self {
            addr,
            token,
            pin,
            received,
            notify,
            abort_handle: join.abort_handle(),
        })
    }

    /// Listening port.
    pub fn port(&self) -> u16 {
        self.addr.port()
    }

    /// One-time random URL token.
    pub fn token(&self) -> &str {
        &self.token
    }

    /// 6-digit pairing PIN displayed on the TV screen.
    pub fn pin(&self) -> &str {
        &self.pin
    }

    /// Pairing URL to encode into the TV QR code (using the given LAN host IP).
    pub fn pairing_url(&self, lan_host: &str) -> String {
        format!("http://{lan_host}:{}/pair/{}", self.addr.port(), self.token)
    }

    /// Waits until a phone submits a valid configuration.
    pub async fn wait_for_config(&self) -> Option<ServerConfig> {
        loop {
            if let Some(cfg) = self.received.lock().await.clone() {
                return Some(cfg);
            }
            self.notify.notified().await;
        }
    }
}

async fn handle_form(State(state): State<PairingState>, Path(token): Path<String>) -> Response {
    if token != state.token {
        return StatusCode::FORBIDDEN.into_response();
    }
    if state.created_at.elapsed() > PAIRING_TTL {
        return (StatusCode::GONE, "Pairing session expired.").into_response();
    }
    if state.consumed.load(Ordering::SeqCst) {
        return (StatusCode::GONE, "Pairing session already completed.").into_response();
    }
    Html(PAIRING_HTML).into_response()
}

async fn handle_submit(
    State(state): State<PairingState>,
    Path(token): Path<String>,
    body: Bytes,
) -> Response {
    if token != state.token {
        return StatusCode::FORBIDDEN.into_response();
    }
    if state.created_at.elapsed() > PAIRING_TTL {
        return (StatusCode::GONE, "Pairing session expired").into_response();
    }
    if state.consumed.load(Ordering::SeqCst) {
        return (StatusCode::GONE, "Pairing session already completed").into_response();
    }
    let payload: PairingPayload = match serde_json::from_slice(&body) {
        Ok(p) => p,
        Err(e) => return (StatusCode::BAD_REQUEST, format!("invalid json: {e}")).into_response(),
    };
    if payload.pin.trim() != state.pin {
        let fails = state.failed_attempts.fetch_add(1, Ordering::SeqCst) + 1;
        if fails >= MAX_FAILED_PIN_ATTEMPTS {
            state.consumed.store(true, Ordering::SeqCst);
            return (
                StatusCode::TOO_MANY_REQUESTS,
                "Too many invalid PIN attempts — start a new pairing session on TV",
            )
                .into_response();
        }
        return (StatusCode::UNAUTHORIZED, "Invalid pairing PIN").into_response();
    }
    if payload.base_url.trim().is_empty() {
        return (StatusCode::BAD_REQUEST, "base_url must not be empty").into_response();
    }
    if state
        .consumed
        .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
        .is_err()
    {
        return (StatusCode::GONE, "Pairing session already completed").into_response();
    }

    let now = now_ms();
    let server_type = if payload.server_type.eq_ignore_ascii_case("webdav") {
        ServerType::WebDav
    } else {
        ServerType::OpenList
    };
    let name = if payload.name.trim().is_empty() {
        "TV Paired Server".to_string()
    } else {
        payload.name.trim().to_string()
    };
    let config = ServerConfig {
        id: Uuid::new_v4().to_string(),
        name,
        server_type,
        base_url: payload.base_url,
        username: payload.username,
        password: payload.password,
        root_path: payload.root_path,
        allow_insecure_tls: payload.allow_insecure_tls,
        max_concurrency: 4,
        created_at: now,
        updated_at: now,
    }
    .normalized();

    *state.received.lock().await = Some(config);
    state.notify.notify_waiters();
    (StatusCode::OK, r#"{"status":"paired"}"#).into_response()
}

const PAIRING_HTML: &str = r#"<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width,initial-scale=1" />
<title>Orbis TV Pairing</title>
<style>
  body { font-family: system-ui, sans-serif; background: #0f1419; color: #e8edf2; padding: 24px; max-width: 440px; margin: auto; }
  h1 { font-size: 20px; margin-bottom: 16px; }
  label { display: block; font-size: 13px; margin-top: 12px; color: #9aa7b4; }
  input, select { width: 100%; padding: 10px; margin-top: 4px; border-radius: 8px; border: 1px solid #2b3540; background: #182028; color: #fff; box-sizing: border-box; }
  button { width: 100%; margin-top: 20px; padding: 12px; border: 0; border-radius: 8px; background: #2d6cdf; color: #fff; font-weight: 600; font-size: 15px; }
</style>
</head>
<body>
  <h1>Pair Server with Orbis TV</h1>
  <form id="f">
    <label>6-Digit PIN<input name="pin" required maxlength="6" /></label>
    <label>Site Name<input name="name" placeholder="Home NAS" required /></label>
    <label>Protocol<select name="server_type"><option value="openlist">OpenList</option><option value="webdav">WebDAV</option></select></label>
    <label>Server URL<input name="base_url" placeholder="http://192.168.1.10:5244" required /></label>
    <label>Username<input name="username" /></label>
    <label>Password<input name="password" type="password" /></label>
    <label>Root Path<input name="root_path" value="/" /></label>
    <label style="display:flex;align-items:center;gap:8px;margin-top:14px;"><input name="allow_insecure_tls" type="checkbox" style="width:auto;margin:0;" />Allow self-signed HTTPS</label>
    <button type="submit">Send to TV</button>
  </form>
  <p id="msg"></p>
  <script>
    document.getElementById('f').onsubmit = async (e) => {
      e.preventDefault();
      const fd = new FormData(e.target);
      const data = Object.fromEntries(fd.entries());
      data.allow_insecure_tls = fd.get('allow_insecure_tls') === 'on';
      const res = await fetch(location.href, { method: 'POST', headers: {'Content-Type':'application/json'}, body: JSON.stringify(data) });
      document.getElementById('msg').textContent = res.ok ? 'Paired! Check your TV.' : ('Error: ' + await res.text());
    };
  </script>
</body>
</html>"#;
