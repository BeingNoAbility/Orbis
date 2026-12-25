//! Ephemeral LAN QR pairing server for Android TV zero-typing setup.
//!
//! When TV mode starts pairing, this server binds an ephemeral port with a
//! one-time random `token` and a 6-digit `pin`:
//! * `GET /pair/{token}` serves a self-contained mobile HTML form so any phone
//!   browser (or Orbis Mobile) can scan the TV QR code and push a server config.
//! * `POST /pair/{token}` validates `token` + `pin` + `server_type` (with an 8 KiB
//!   body cap), accepts the JSON server payload, notifies the TV listener, and marks
//!   the session consumed (`410 Gone` on any replay).

use std::net::SocketAddr;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::{HeaderMap, StatusCode};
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
const MAX_PAIRING_BODY_BYTES: usize = 8 * 1024;

#[derive(Clone)]
struct PairingState {
    token: String,
    pin: String,
    created_at: Instant,
    pin_lock: Arc<Mutex<()>>,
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
    created_at: Instant,
    received: Arc<Mutex<Option<ServerConfig>>>,
    notify: Arc<Notify>,
    shutdown: Arc<AtomicBool>,
    abort_handle: tokio::task::AbortHandle,
}

impl std::fmt::Debug for PairingServer {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("PairingServer")
            .field("addr", &self.addr)
            .finish_non_exhaustive()
    }
}

impl Drop for PairingServer {
    fn drop(&mut self) {
        self.shutdown();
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
        let pin = crate::crypto::random_6digit_pin()?;

        let received = Arc::new(Mutex::new(None));
        let notify = Arc::new(Notify::new());
        let created_at = Instant::now();
        let state = PairingState {
            token: token.clone(),
            pin: pin.clone(),
            created_at,
            pin_lock: Arc::new(Mutex::new(())),
            failed_attempts: Arc::new(AtomicUsize::new(0)),
            consumed: Arc::new(AtomicBool::new(false)),
            received: Arc::clone(&received),
            notify: Arc::clone(&notify),
        };

        let app = Router::new()
            .route("/pair/{token}", get(handle_form).post(handle_submit))
            .layer(DefaultBodyLimit::max(MAX_PAIRING_BODY_BYTES))
            .with_state(state);

        let join = runtime.spawn(async move {
            let _ = axum::serve(listener, app).await;
        });

        Ok(Self {
            addr,
            token,
            pin,
            created_at,
            received,
            notify,
            shutdown: Arc::new(AtomicBool::new(false)),
            abort_handle: join.abort_handle(),
        })
    }

    /// Explicitly stops the pairing HTTP listener and wakes any waiting task
    /// so `Arc<PairingServer>` and its TCP socket are never leaked on cancel/restart.
    pub fn shutdown(&self) {
        self.shutdown.store(true, Ordering::SeqCst);
        self.abort_handle.abort();
        self.notify.notify_waiters();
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

    /// Waits until a phone submits a valid configuration, the session is shut down,
    /// or the 300-second pairing TTL expires.
    pub async fn wait_for_config(&self) -> Option<ServerConfig> {
        loop {
            let notified = self.notify.notified();
            tokio::pin!(notified);
            notified.as_mut().enable();
            if let Some(cfg) = self.received.lock().await.clone() {
                return Some(cfg);
            }
            if self.shutdown.load(Ordering::SeqCst) {
                return None;
            }
            let remaining = PAIRING_TTL.saturating_sub(self.created_at.elapsed());
            if remaining.is_zero() {
                self.shutdown();
                return None;
            }
            if tokio::time::timeout(remaining, notified).await.is_err() {
                self.shutdown();
                return None;
            }
        }
    }
}

fn prefers_zh(headers: &HeaderMap) -> bool {
    headers
        .get(axum::http::header::ACCEPT_LANGUAGE)
        .and_then(|v| v.to_str().ok())
        .is_some_and(|s| s.to_ascii_lowercase().contains("zh"))
}

fn parse_pairing_server_type(raw: &str) -> Option<ServerType> {
    match raw.trim().to_ascii_lowercase().as_str() {
        "openlist" => Some(ServerType::OpenList),
        "webdav" => Some(ServerType::WebDav),
        _ => None,
    }
}

async fn handle_form(
    State(state): State<PairingState>,
    Path(token): Path<String>,
    headers: HeaderMap,
) -> Response {
    let zh = prefers_zh(&headers);
    if !crate::crypto::ct_eq(token.as_bytes(), state.token.as_bytes()) {
        return StatusCode::FORBIDDEN.into_response();
    }
    if state.created_at.elapsed() > PAIRING_TTL {
        let msg = if zh {
            "配对会话已过期，请在电视端重新打开扫码配对。"
        } else {
            "Pairing session expired."
        };
        return (StatusCode::GONE, msg).into_response();
    }
    if state.consumed.load(Ordering::SeqCst) {
        let msg = if zh {
            "该配对会话已完成，无需重复提交。"
        } else {
            "Pairing session already completed."
        };
        return (StatusCode::GONE, msg).into_response();
    }
    Html(PAIRING_HTML).into_response()
}

async fn handle_submit(
    State(state): State<PairingState>,
    Path(token): Path<String>,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    let zh = prefers_zh(&headers);
    if !crate::crypto::ct_eq(token.as_bytes(), state.token.as_bytes()) {
        return StatusCode::FORBIDDEN.into_response();
    }
    if state.created_at.elapsed() > PAIRING_TTL {
        let msg = if zh {
            "配对会话已过期，请在电视端重新发起"
        } else {
            "Pairing session expired"
        };
        return (StatusCode::GONE, msg).into_response();
    }
    if state.consumed.load(Ordering::SeqCst) {
        let msg = if zh {
            "该配对会话已完成"
        } else {
            "Pairing session already completed"
        };
        return (StatusCode::GONE, msg).into_response();
    }
    let payload: PairingPayload = match serde_json::from_slice(&body) {
        Ok(p) => p,
        Err(e) => return (StatusCode::BAD_REQUEST, format!("invalid json: {e}")).into_response(),
    };
    {
        let _pin_guard = state.pin_lock.lock().await;
        if state.consumed.load(Ordering::SeqCst) {
            let msg = if zh {
                "该配对会话已完成或已锁定"
            } else {
                "Pairing session already completed or locked"
            };
            return (StatusCode::GONE, msg).into_response();
        }
        if state.failed_attempts.load(Ordering::SeqCst) >= MAX_FAILED_PIN_ATTEMPTS {
            state.consumed.store(true, Ordering::SeqCst);
            let msg = if zh {
                "配对码错误次数过多，请在电视端重新发起配对"
            } else {
                "Too many invalid PIN attempts — start a new pairing session on TV"
            };
            return (StatusCode::TOO_MANY_REQUESTS, msg).into_response();
        }
        if !crate::crypto::ct_eq(payload.pin.trim().as_bytes(), state.pin.as_bytes()) {
            let fails = state.failed_attempts.fetch_add(1, Ordering::SeqCst) + 1;
            if fails >= MAX_FAILED_PIN_ATTEMPTS {
                state.consumed.store(true, Ordering::SeqCst);
                let msg = if zh {
                    "配对码错误次数过多，请在电视端重新发起配对"
                } else {
                    "Too many invalid PIN attempts — start a new pairing session on TV"
                };
                return (StatusCode::TOO_MANY_REQUESTS, msg).into_response();
            }
            let msg = if zh {
                "配对码不正确，请核对电视屏幕上的 6 位数字"
            } else {
                "Invalid pairing PIN"
            };
            return (StatusCode::UNAUTHORIZED, msg).into_response();
        }
    }
    let Some(server_type) = parse_pairing_server_type(&payload.server_type) else {
        let msg = if zh {
            "协议类型无效，仅支持 openlist 或 webdav"
        } else {
            "server_type must be 'openlist' or 'webdav'"
        };
        return (StatusCode::BAD_REQUEST, msg).into_response();
    };
    let trimmed_url = payload.base_url.trim();
    if trimmed_url.is_empty() {
        let msg = if zh {
            "请填写服务器地址"
        } else {
            "base_url must not be empty"
        };
        return (StatusCode::BAD_REQUEST, msg).into_response();
    }
    let valid_http_url = url::Url::parse(trimmed_url)
        .ok()
        .is_some_and(|u| matches!(u.scheme(), "http" | "https") && u.host_str().is_some());
    if !valid_http_url {
        let msg = if zh {
            "服务器地址必须以 http:// 或 https:// 开头"
        } else {
            "base_url must be a valid http:// or https:// URL"
        };
        return (StatusCode::BAD_REQUEST, msg).into_response();
    }
    if state
        .consumed
        .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
        .is_err()
    {
        let msg = if zh {
            "该配对会话已完成"
        } else {
            "Pairing session already completed"
        };
        return (StatusCode::GONE, msg).into_response();
    }

    let now = now_ms();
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
<html lang="zh-CN">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover" />
<title>Orbis TV 配对</title>
<style>
  :root { color-scheme: dark; }
  * { box-sizing: border-box; }
  body {
    font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "HarmonyOS Sans SC", "Microsoft YaHei UI", system-ui, sans-serif;
    background: radial-gradient(circle at 20% 0%, #15294a 0%, #0a101d 55%, #060911 100%);
    color: #eef3fa;
    margin: 0;
    min-height: 100vh;
    padding: 20px 16px 36px;
  }
  .card {
    max-width: 440px;
    margin: 0 auto;
    padding: 22px 20px 24px;
    border-radius: 20px;
    background: rgba(20, 29, 46, 0.84);
    border: 1px solid rgba(255, 255, 255, 0.12);
    box-shadow: 0 18px 42px rgba(0, 0, 0, 0.42);
    backdrop-filter: blur(16px);
  }
  .head { display: flex; align-items: center; justify-content: space-between; gap: 12px; margin-bottom: 6px; }
  h1 { font-size: 20px; margin: 0; font-weight: 700; letter-spacing: 0.2px; }
  .sub { font-size: 13px; color: #9ab0cc; margin: 0 0 16px; line-height: 1.5; }
  .lang-btn {
    border: 1px solid rgba(56, 189, 248, 0.38);
    background: rgba(56, 189, 248, 0.12);
    color: #7dd3fc;
    border-radius: 999px;
    padding: 5px 12px;
    font-size: 12px;
    font-weight: 600;
    cursor: pointer;
    flex-shrink: 0;
  }
  label { display: block; font-size: 13px; margin-top: 13px; color: #b5c6dc; font-weight: 500; }
  input, select {
    width: 100%;
    padding: 11px 12px;
    margin-top: 5px;
    border-radius: 12px;
    border: 1px solid rgba(255, 255, 255, 0.14);
    background: rgba(11, 18, 30, 0.78);
    color: #fff;
    font-size: 15px;
    outline: none;
    transition: border-color 0.15s;
  }
  input:focus, select:focus { border-color: #38bdf8; }
  .pw-wrap { position: relative; }
  .pw-wrap input { padding-right: 54px; }
  .pw-toggle {
    position: absolute; right: 8px; top: 50%; transform: translateY(-42%);
    background: transparent; border: 0; color: #7dd3fc; font-size: 12px;
    padding: 6px 8px; cursor: pointer; font-weight: 600;
  }
  .check {
    display: flex; align-items: center; gap: 8px; margin-top: 14px;
    font-size: 13.5px; color: #cbd5e1; cursor: pointer;
  }
  .check input { width: 17px; height: 17px; margin: 0; accent-color: #137cf5; }
  .submit {
    width: 100%; margin-top: 20px; padding: 13px; border: 0; border-radius: 14px;
    background: linear-gradient(135deg, #137cf5, #0ea5e9);
    color: #fff; font-weight: 700; font-size: 15.5px; cursor: pointer;
    box-shadow: 0 8px 20px rgba(19, 124, 245, 0.34);
  }
  .submit:disabled { opacity: 0.6; cursor: default; }
  #msg {
    margin: 14px 0 0; font-size: 13.5px; line-height: 1.5; min-height: 20px;
    border-radius: 10px; padding: 0;
  }
  #msg.ok { color: #86efac; background: rgba(34, 197, 94, 0.14); padding: 10px 12px; }
  #msg.err { color: #fca5a5; background: rgba(239, 68, 68, 0.16); padding: 10px 12px; }
</style>
</head>
<body>
  <div class="card">
    <div class="head">
      <h1 id="t-title">配对媒体站点到 Orbis TV</h1>
      <button type="button" class="lang-btn" id="lang-btn">EN</button>
    </div>
    <p class="sub" id="t-sub">输入电视屏幕上显示的 6 位配对码与站点信息，通过受信任的家庭局域网推送到电视端。</p>
    <form id="f">
      <label><span id="t-pin">6 位配对码</span>
        <input name="pin" inputmode="numeric" autocomplete="one-time-code" required maxlength="6" placeholder="例如：123456" />
      </label>
      <label><span id="t-name">站点名称</span>
        <input name="name" id="i-name" placeholder="例如：家庭 NAS" required />
      </label>
      <label><span id="t-proto">协议类型</span>
        <select name="server_type">
          <option value="openlist">OpenList（推荐原生协议）</option>
          <option value="webdav">WebDAV</option>
        </select>
      </label>
      <label><span id="t-url">服务器地址</span>
        <input name="base_url" id="i-url" type="url" placeholder="https://nas.example.com:5244" required />
      </label>
      <label><span id="t-user">用户名（匿名可留空）</span>
        <input name="username" autocomplete="username" />
      </label>
      <label><span id="t-pass">密码（匿名可留空）</span>
        <div class="pw-wrap">
          <input name="password" id="i-pass" type="password" autocomplete="current-password" />
          <button type="button" class="pw-toggle" id="pw-toggle">显示</button>
        </div>
      </label>
      <label><span id="t-root">默认根目录</span>
        <input name="root_path" value="/" />
      </label>
      <label class="check">
        <input name="allow_insecure_tls" type="checkbox" />
        <span id="t-tls">允许自签名 HTTPS 证书</span>
      </label>
      <button class="submit" type="submit" id="t-submit">推送配置到电视</button>
    </form>
    <p id="msg"></p>
  </div>
  <script>
    const I18N = {
      zh: {
        docTitle: 'Orbis TV 扫码配对',
        title: '配对媒体站点到 Orbis TV',
        sub: '输入电视屏幕上显示的 6 位配对码与站点信息，通过受信任的家庭局域网推送到电视端。',
        toggle: 'EN',
        pin: '6 位配对码', pinPh: '例如：123456',
        name: '站点名称', namePh: '例如：家庭 NAS',
        proto: '协议类型', optOl: 'OpenList（推荐原生协议）', optDav: 'WebDAV',
        url: '服务器地址', user: '用户名（匿名可留空）', pass: '密码（匿名可留空）',
        root: '默认根目录', tls: '允许自签名 HTTPS 证书',
        submit: '推送配置到电视', sending: '正在推送…',
        show: '显示', hide: '隐藏',
        ok: '配对成功！请查看电视屏幕，站点已自动添加。',
        errPrefix: '配对失败：', netErr: '无法连接电视配对服务，请确认手机与电视在同一 Wi-Fi 下。'
      },
      en: {
        docTitle: 'Orbis TV Pairing',
        title: 'Pair Server with Orbis TV',
        sub: 'Enter the 6-digit PIN shown on your TV and your media server details to push them over your trusted local LAN (HTTP).',
        toggle: '中文',
        pin: '6-Digit PIN', pinPh: 'e.g. 123456',
        name: 'Site Name', namePh: 'Home NAS',
        proto: 'Protocol', optOl: 'OpenList (Recommended)', optDav: 'WebDAV',
        url: 'Server URL', user: 'Username (optional)', pass: 'Password (optional)',
        root: 'Root Path', tls: 'Allow self-signed HTTPS certificate',
        submit: 'Send to TV', sending: 'Sending…',
        show: 'Show', hide: 'Hide',
        ok: 'Paired! Check your TV — the server has been added.',
        errPrefix: 'Error: ', netErr: 'Could not reach the TV pairing server. Check that both devices share the same Wi-Fi.'
      }
    };
    const qsLang = new URLSearchParams(location.search).get('lang');
    let lang = qsLang === 'en' ? 'en' : (qsLang === 'zh' || (navigator.language || '').toLowerCase().startsWith('zh') ? 'zh' : 'en');
    const $ = (id) => document.getElementById(id);
    const pwInput = $('i-pass');
    const pwBtn = $('pw-toggle');
    function applyLang() {
      const t = I18N[lang];
      document.documentElement.lang = lang === 'zh' ? 'zh-CN' : 'en';
      document.title = t.docTitle;
      $('t-title').textContent = t.title;
      $('t-sub').textContent = t.sub;
      $('lang-btn').textContent = t.toggle;
      $('t-pin').textContent = t.pin;
      document.querySelector('input[name="pin"]').placeholder = t.pinPh;
      $('t-name').textContent = t.name;
      $('i-name').placeholder = t.namePh;
      $('t-proto').textContent = t.proto;
      const sel = document.querySelector('select[name="server_type"]');
      sel.options[0].textContent = t.optOl;
      sel.options[1].textContent = t.optDav;
      $('t-url').textContent = t.url;
      $('t-user').textContent = t.user;
      $('t-pass').textContent = t.pass;
      $('t-root').textContent = t.root;
      $('t-tls').textContent = t.tls;
      $('t-submit').textContent = t.submit;
      pwBtn.textContent = pwInput.type === 'password' ? t.show : t.hide;
    }
    $('lang-btn').onclick = () => { lang = lang === 'zh' ? 'en' : 'zh'; applyLang(); };
    pwBtn.onclick = () => {
      pwInput.type = pwInput.type === 'password' ? 'text' : 'password';
      applyLang();
    };
    $('i-url').addEventListener('input', (e) => {
      const v = (e.target.value || '').toLowerCase();
      if (v.endsWith('/dav') || v.includes('/dav/') || v.includes('webdav')) {
        document.querySelector('select[name="server_type"]').value = 'webdav';
      }
    });
    applyLang();
    document.getElementById('f').onsubmit = async (e) => {
      e.preventDefault();
      const t = I18N[lang];
      const btn = $('t-submit');
      const msg = $('msg');
      btn.disabled = true;
      btn.textContent = t.sending;
      msg.className = '';
      msg.textContent = '';
      try {
        const fd = new FormData(e.target);
        const data = Object.fromEntries(fd.entries());
        data.pin = (data.pin || '').replace(/\s+/g, '');
        data.allow_insecure_tls = fd.get('allow_insecure_tls') === 'on';
        const res = await fetch(location.href, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'Accept-Language': lang === 'zh' ? 'zh-CN' : 'en-US' },
          body: JSON.stringify(data)
        });
        if (res.ok) {
          msg.className = 'ok';
          msg.textContent = t.ok;
        } else {
          msg.className = 'err';
          msg.textContent = t.errPrefix + await res.text();
          btn.disabled = false;
          btn.textContent = t.submit;
        }
      } catch (_) {
        msg.className = 'err';
        msg.textContent = t.netErr;
        btn.disabled = false;
        btn.textContent = t.submit;
      }
    };
  </script>
</body>
</html>"#;
