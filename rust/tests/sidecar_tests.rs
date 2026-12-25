use std::io::Write;
#[cfg(unix)]
use std::path::Path;

use flate2::write::GzEncoder;
use flate2::Compression;
#[cfg(unix)]
use md5::{Digest, Md5};
use rust_lib_orbis::models::{infer_mime_type, LocalOpenListConfigPatch, SidecarPhase};
use rust_lib_orbis::sidecar::{
    apply_mirror_prefix, extract_version_from_output, find_available_port, generate_admin_password,
    parse_admin_random_password, parse_md5_for_asset, patch_openlist_config, redact_log_line,
    release_asset_name, SidecarManager,
};
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

#[test]
fn release_asset_mapping_and_helpers_are_exact() {
    assert_eq!(
        release_asset_name("linux", "x86_64").unwrap(),
        "openlist-linux-amd64.tar.gz"
    );
    assert_eq!(
        release_asset_name("linux", "aarch64").unwrap(),
        "openlist-linux-arm64.tar.gz"
    );
    assert!(
        release_asset_name("macos", "arm64").is_err(),
        "Rust std::env::consts::ARCH uses aarch64"
    );
    assert_eq!(
        release_asset_name("macos", "aarch64").unwrap(),
        "openlist-darwin-arm64.tar.gz"
    );
    assert_eq!(
        release_asset_name("windows", "x86_64").unwrap(),
        "openlist-windows-amd64.zip"
    );
    assert!(release_asset_name("android", "aarch64").is_err());

    assert_eq!(
        apply_mirror_prefix("https://github.com/a/b", ""),
        "https://github.com/a/b"
    );
    assert_eq!(
        apply_mirror_prefix("https://github.com/a/b", "https://mirror.example"),
        "https://mirror.example/https://github.com/a/b"
    );
    assert_eq!(
        apply_mirror_prefix(
            "https://github.com/a/b",
            "https://mirror.example/dl?u={url}"
        ),
        "https://mirror.example/dl?u=https://github.com/a/b"
    );

    let md5_sample = "\
6ca727029af585df78b93cfde5971d23  ./openlist-linux-arm64.tar.gz
5ae83af415578f8e3927ade17c3d95b3  ./openlist-linux-amd64.tar.gz
6d092502bea24acc2db3989d139f7474  ./openlist-windows-amd64.zip
";
    assert_eq!(
        parse_md5_for_asset(md5_sample, "openlist-linux-amd64.tar.gz").as_deref(),
        Some("5ae83af415578f8e3927ade17c3d95b3")
    );
    assert_eq!(
        parse_md5_for_asset(md5_sample, "openlist-windows-amd64.zip").as_deref(),
        Some("6d092502bea24acc2db3989d139f7474")
    );
    assert!(parse_md5_for_asset(md5_sample, "missing.tar.gz").is_none());

    let pwd = generate_admin_password();
    assert_eq!(pwd.len(), 20);
    assert!(pwd.chars().all(|c| c.is_ascii_alphanumeric()));

    assert_eq!(
        extract_version_from_output("Built At: 2026\nVersion: v4.2.10\n").as_deref(),
        Some("v4.2.10")
    );
    assert_eq!(infer_mime_type("/Movies/demo.mkv"), "video/x-matroska");
    assert_eq!(infer_mime_type("/Music/song.flac"), "audio/flac");
    assert_eq!(infer_mime_type("/Docs/spec.pdf"), "application/pdf");
}

#[test]
fn patch_openlist_config_preserves_unrelated_fields() {
    let dir = tempfile::tempdir().unwrap();
    let cfg = dir.path().join("config.json");
    std::fs::write(
        &cfg,
        r#"{
  "force": false,
  "jwt_secret": "keep-this-secret",
  "scheme": {
    "address": "0.0.0.0",
    "http_port": 5244,
    "https_port": -1,
    "force_https": false
  },
  "database": {
    "type": "sqlite3",
    "db_file": "data/data.db"
  }
}"#,
    )
    .unwrap();

    patch_openlist_config(&cfg, "127.0.0.1", 15244).unwrap();
    let parsed: serde_json::Value =
        serde_json::from_str(&std::fs::read_to_string(&cfg).unwrap()).unwrap();
    assert_eq!(parsed["jwt_secret"], "keep-this-secret");
    assert_eq!(parsed["database"]["type"], "sqlite3");
    assert_eq!(parsed["scheme"]["address"], "127.0.0.1");
    assert_eq!(parsed["scheme"]["http_port"], 15244);
    assert_eq!(parsed["scheme"]["https_port"], -1);
}

#[test]
fn find_available_port_skips_occupied_port() {
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let busy_port = listener.local_addr().unwrap().port();
    let picked = find_available_port(busy_port).unwrap();
    assert_ne!(picked, busy_port);
    drop(listener);
}

#[test]
fn parse_admin_random_password_and_redact_log_line_handle_real_openlist_formats() {
    let ansi_output = "\x1b[36mINFO\x1b[0m[2026-12-26 02:15:00] admin user has been updated:\n\
        username: admin\n\
        \x1b[32mpassword:\x1b[0m AbC123XyZ987\r\n";
    assert_eq!(
        parse_admin_random_password(ansi_output).as_deref(),
        Some("AbC123XyZ987")
    );

    let prefixed_output =
        "INFO[2026-12-26] username: admin\nINFO[2026-12-26] password:   SecRet456  \n";
    assert_eq!(
        parse_admin_random_password(prefixed_output).as_deref(),
        Some("SecRet456")
    );
    assert!(parse_admin_random_password("admin user updated without secret").is_none());

    let banner = "INFO[2026-12-26] Successfully created the admin user and the initial password is: TopSecretPwd99";
    let redacted = redact_log_line(banner, Some("TopSecretPwd99"));
    assert!(!redacted.contains("TopSecretPwd99"));
    assert!(redacted.ends_with("initial password is: ***"));

    // Defense in depth: marker tail is redacted even without an explicit secret match.
    let redacted_no_secret = redact_log_line(banner, None);
    assert!(!redacted_no_secret.contains("TopSecretPwd99"));
    assert!(redacted_no_secret.ends_with("initial password is: ***"));

    assert_eq!(
        redact_log_line(
            "start HTTP server @ 127.0.0.1:15244",
            Some("TopSecretPwd99")
        ),
        "start HTTP server @ 127.0.0.1:15244"
    );
}

#[cfg(unix)]
fn build_mock_openlist_script() -> String {
    r#"#!/usr/bin/env python3
import http.server, json, os, secrets, signal, socketserver, string, sys

args = sys.argv[1:]
if not args:
    sys.exit(1)

def get_data_dir():
    for i, a in enumerate(args):
        if a == "--data" and i + 1 < len(args):
            return args[i + 1]
    return "data"

def ensure_config(data_dir):
    cfg_path = os.path.join(data_dir, "config.json")
    cfg = {}
    if os.path.exists(cfg_path):
        with open(cfg_path) as f:
            cfg = json.load(f)
    cfg.setdefault("jwt_secret", "preserve-me")
    scheme = cfg.setdefault("scheme", {})
    scheme.setdefault("address", "0.0.0.0")
    scheme.setdefault("http_port", 5244)
    scheme.setdefault("https_port", -1)
    with open(cfg_path, "w") as f:
        json.dump(cfg, f)
    return cfg

if args[0] == "version":
    print("Built At: 2026-12-07")
    print("Version: v4.2.10-mock")
    sys.exit(0)

# Real openlist v4.2.10 `admin set` requires a positional password argument and NEVER reads
# OPENLIST_ADMIN_PASSWORD; reject any regression that invokes `admin set` without it.
if args[0] == "admin" and len(args) >= 2 and args[1] == "set":
    sys.stderr.write("Error: Please enter the new password\n")
    sys.exit(1)

if args[0] == "admin" and len(args) >= 2 and args[1] == "random":
    # Security invariant: zero secret passed via argv.
    data_dir = get_data_dir()
    allowed = {"admin", "random", "--data", data_dir, "--log-std"}
    if any(a not in allowed for a in args):
        sys.stderr.write(f"unexpected argv for admin random: {args}\n")
        sys.exit(3)
    os.makedirs(data_dir, exist_ok=True)
    alphabet = string.ascii_letters + string.digits
    new_pwd = "".join(secrets.choice(alphabet) for _ in range(16))
    with open(os.path.join(data_dir, "data.db"), "w") as f:
        f.write(new_pwd)
    ensure_config(data_dir)
    print("\x1b[36mINFO\x1b[0m[2026-12-26] admin user has been updated:", flush=True)
    print("username: admin", flush=True)
    print(f"\x1b[32mpassword:\x1b[0m {new_pwd}", flush=True)
    sys.exit(0)

if args[0] == "server":
    env_pwd = os.environ.get("OPENLIST_ADMIN_PASSWORD", "")
    # Security invariant: password must NEVER appear in argv (visible in ps/proc).
    if env_pwd and env_pwd in args:
        sys.stderr.write("secret leaked into argv\n")
        sys.exit(3)
    data_dir = get_data_dir()
    os.makedirs(data_dir, exist_ok=True)
    cfg = ensure_config(data_dir)
    db_path = os.path.join(data_dir, "data.db")
    # Real openlist v4.2.10 consumes OPENLIST_ADMIN_PASSWORD only when data.db does not exist.
    if not os.path.exists(db_path):
        if not env_pwd:
            sys.stderr.write("missing OPENLIST_ADMIN_PASSWORD for fresh bootstrap\n")
            sys.exit(2)
        with open(db_path, "w") as f:
            f.write(env_pwd)
        print(
            f"INFO[2026-12-26] Successfully created the admin user and the initial password is: {env_pwd}",
            flush=True,
        )
    addr = cfg["scheme"]["address"]
    port = int(cfg["scheme"]["http_port"])

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path == "/api/public/settings":
                body = json.dumps({"code": 200, "message": "success", "data": {"site_title": "MockOpenList"}}).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            else:
                self.send_response(404)
                self.end_headers()
        def log_message(self, fmt, *a):
            pass

    class ReusableServer(socketserver.TCPServer):
        allow_reuse_address = True

    srv = ReusableServer((addr, port), Handler)
    def handle_term(signum, frame):
        sys.exit(0)
    signal.signal(signal.SIGTERM, handle_term)
    print(f"mock openlist listening on {addr}:{port}", flush=True)
    srv.serve_forever()
"#
    .to_string()
}

fn build_tar_gz_bytes(entry_name: &str, payload: &[u8]) -> Vec<u8> {
    let mut gz = GzEncoder::new(Vec::new(), Compression::default());
    {
        let mut tar = tar::Builder::new(&mut gz);
        let mut header = tar::Header::new_gnu();
        header.set_size(u64::try_from(payload.len()).unwrap());
        header.set_mode(0o755);
        header.set_cksum();
        tar.append_data(&mut header, entry_name, payload).unwrap();
        tar.finish().unwrap();
    }
    gz.finish().unwrap()
}

fn build_zip_bytes(entry_name: &str, payload: &[u8]) -> Vec<u8> {
    let cursor = std::io::Cursor::new(Vec::new());
    let mut writer = zip::ZipWriter::new(cursor);
    let opts = zip::write::SimpleFileOptions::default();
    writer.start_file(entry_name, opts).unwrap();
    writer.write_all(payload).unwrap();
    writer.finish().unwrap().into_inner()
}

#[cfg(unix)]
#[tokio::test]
async fn sidecar_full_lifecycle_install_md5_start_lan_reset_stop_and_import() {
    let asset = release_asset_name(std::env::consts::OS, std::env::consts::ARCH).unwrap();
    let script = build_mock_openlist_script();
    let archive_bytes = build_tar_gz_bytes("openlist", script.as_bytes());
    let archive_md5 = format!("{:x}", Md5::digest(&archive_bytes));

    // 1. Verify MD5 mismatch is strictly rejected before installation.
    let bad_server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/releases/latest"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "tag_name": "v4.2.10-mock",
            "assets": [
                {"name": asset, "browser_download_url": format!("{}/dl/{asset}", bad_server.uri())},
                {"name": "md5.txt", "browser_download_url": format!("{}/dl/md5.txt", bad_server.uri())}
            ]
        })))
        .mount(&bad_server)
        .await;
    Mock::given(method("GET"))
        .and(path(format!("/dl/{asset}")))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(archive_bytes.clone()))
        .mount(&bad_server)
        .await;
    Mock::given(method("GET"))
        .and(path("/dl/md5.txt"))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_string(format!("00000000000000000000000000000000  ./{asset}\n")),
        )
        .mount(&bad_server)
        .await;

    let root = tempfile::tempdir().unwrap();
    let http = reqwest::Client::new();
    let bad_mgr = SidecarManager::with_release_endpoints(
        root.path().to_path_buf(),
        http.clone(),
        bad_server.uri(),
        format!("{}/dl", bad_server.uri()),
    );
    let err = bad_mgr
        .install(None)
        .await
        .expect_err("bad MD5 must fail installation");
    assert!(
        err.to_string().contains("checksum mismatch"),
        "unexpected error: {err}"
    );
    assert!(!root.path().join("bin/openlist").exists());

    // 2. Valid MD5 install -> start -> LAN toggle -> password reset -> stop -> uninstall.
    let good_server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/releases/latest"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "tag_name": "v4.2.10-mock",
            "assets": [
                {"name": asset, "browser_download_url": format!("{}/dl/{asset}", good_server.uri())},
                {"name": "md5.txt", "browser_download_url": format!("{}/dl/md5.txt", good_server.uri())}
            ]
        })))
        .mount(&good_server)
        .await;
    Mock::given(method("GET"))
        .and(path(format!("/dl/{asset}")))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(archive_bytes))
        .mount(&good_server)
        .await;
    Mock::given(method("GET"))
        .and(path("/dl/md5.txt"))
        .respond_with(
            ResponseTemplate::new(200).set_body_string(format!("{archive_md5}  ./{asset}\n")),
        )
        .mount(&good_server)
        .await;

    let mgr = SidecarManager::with_release_endpoints(
        root.path().to_path_buf(),
        http.clone(),
        good_server.uri(),
        format!("{}/dl", good_server.uri()),
    );
    let installed = mgr.install(None).await.unwrap();
    assert!(installed.installed);
    assert_eq!(installed.installed_version, "v4.2.10-mock");
    assert_eq!(installed.phase, SidecarPhase::Stopped);

    // Pick a free ephemeral port so parallel tests never clash.
    let free_port = {
        let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        l.local_addr().unwrap().port()
    };
    mgr.update_config(LocalOpenListConfigPatch {
        preferred_port: Some(i32::from(free_port)),
        bind_lan: Some(false),
        auto_start: Some(true),
        mirror_prefix: None,
    })
    .await
    .unwrap();

    let started = mgr.start().await.unwrap();
    assert_eq!(started.status.phase, SidecarPhase::Running);
    assert_eq!(started.status.port, i32::from(free_port));
    assert!(started.status.lan_url.is_empty());
    let init_pwd = started
        .initial_admin_password
        .expect("first start must bootstrap a random admin password");
    assert_eq!(init_pwd.len(), 20);
    let db_path = Path::new(&started.status.data_dir).join("data.db");
    assert_eq!(std::fs::read_to_string(&db_path).unwrap(), init_pwd);

    // Wait briefly for stdout log reader and assert the initial password banner is redacted.
    let mut saw_redacted_banner = false;
    for _ in 0..20 {
        let logs = mgr.status().await.recent_logs;
        assert!(
            logs.iter().all(|line| !line.contains(&init_pwd)),
            "initial admin password leaked into sidecar log buffer: {logs:?}"
        );
        if logs
            .iter()
            .any(|line| line.contains("initial password is: ***"))
        {
            saw_redacted_banner = true;
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    assert!(
        saw_redacted_banner,
        "expected redacted initial password banner in sidecar logs"
    );

    // Verify config.json preserved sentinel jwt_secret while patching address & port.
    let cfg_json: serde_json::Value = serde_json::from_str(
        &std::fs::read_to_string(Path::new(&started.status.data_dir).join("config.json")).unwrap(),
    )
    .unwrap();
    assert_eq!(cfg_json["jwt_secret"], "preserve-me");
    assert_eq!(cfg_json["scheme"]["address"], "127.0.0.1");
    assert_eq!(cfg_json["scheme"]["http_port"], free_port);

    // Toggle LAN access while running -> smooth restart binding 0.0.0.0.
    let lan_status = mgr
        .update_config(LocalOpenListConfigPatch {
            preferred_port: None,
            bind_lan: Some(true),
            auto_start: None,
            mirror_prefix: None,
        })
        .await
        .unwrap();
    assert_eq!(lan_status.phase, SidecarPhase::Running);
    assert!(lan_status.bind_lan);
    assert!(lan_status.lan_url.starts_with("http://"));

    // Reset admin password while running -> `openlist admin random` (zero argv secret).
    let reset_pwd = mgr.reset_admin_password().await.unwrap();
    assert!(!reset_pwd.is_empty());
    assert_ne!(reset_pwd, init_pwd);
    assert_eq!(std::fs::read_to_string(&db_path).unwrap(), reset_pwd);
    assert_eq!(mgr.status().await.phase, SidecarPhase::Running);

    // Stop cleanly -> port immediately released (no orphan process).
    let stopped = mgr.stop().await.unwrap();
    assert_eq!(stopped.phase, SidecarPhase::Stopped);
    assert!(
        std::net::TcpListener::bind(("127.0.0.1", free_port)).is_ok(),
        "port {free_port} must be released after stop()"
    );

    // Edge case: `!meta.initialized && db_exists` recovers cleanly via `admin random`.
    std::fs::remove_file(root.path().join("sidecar_meta.json")).unwrap();
    let recovered_mgr = SidecarManager::with_release_endpoints(
        root.path().to_path_buf(),
        http.clone(),
        good_server.uri(),
        format!("{}/dl", good_server.uri()),
    );
    recovered_mgr
        .update_config(LocalOpenListConfigPatch {
            preferred_port: Some(i32::from(free_port)),
            bind_lan: Some(false),
            auto_start: Some(false),
            mirror_prefix: None,
        })
        .await
        .unwrap();
    let recovered = recovered_mgr.start().await.unwrap();
    assert_eq!(recovered.status.phase, SidecarPhase::Running);
    let recovered_pwd = recovered
        .initial_admin_password
        .expect("uninitialized existing DB must rotate admin password via admin random");
    assert_ne!(recovered_pwd, reset_pwd);
    assert_eq!(std::fs::read_to_string(&db_path).unwrap(), recovered_pwd);
    let _ = recovered_mgr.stop().await.unwrap();

    // Import from local .zip archive works cleanly.
    let zip_path = root.path().join("manual-openlist.zip");
    std::fs::write(&zip_path, build_zip_bytes("openlist", script.as_bytes())).unwrap();
    let imported = mgr.import_binary(zip_path.to_str().unwrap()).await.unwrap();
    assert!(imported.installed);
    assert_eq!(imported.installed_version, "v4.2.10-mock");

    // Uninstall with remove_data=true removes both binary and data/.
    let uninstalled = mgr.uninstall(true).await.unwrap();
    assert!(!uninstalled.installed);
    assert_eq!(uninstalled.phase, SidecarPhase::NotInstalled);
    assert!(!Path::new(&uninstalled.data_dir).exists());
}

#[tokio::test]
async fn sidecar_install_fails_closed_when_checksum_is_missing() {
    let root = tempfile::tempdir().unwrap();
    let asset = release_asset_name(std::env::consts::OS, std::env::consts::ARCH).unwrap();
    let archive_bytes = if asset.ends_with(".zip") {
        build_zip_bytes("openlist.exe", b"mock-binary-payload")
    } else {
        build_tar_gz_bytes("openlist", b"#!/bin/sh\necho v4.2.10\n")
    };

    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/releases/latest"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "tag_name": "v4.2.10",
            "assets": [
                {"name": asset, "browser_download_url": format!("{}/dl/{asset}", server.uri())},
                {"name": "md5.txt", "browser_download_url": format!("{}/dl/md5.txt", server.uri())}
            ]
        })))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/dl/md5.txt"))
        .respond_with(ResponseTemplate::new(404))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path(format!("/dl/{asset}")))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(archive_bytes))
        .mount(&server)
        .await;

    let mgr = SidecarManager::with_release_endpoints(
        root.path().to_path_buf(),
        reqwest::Client::new(),
        server.uri(),
        format!("{}/dl", server.uri()),
    );
    let err = mgr
        .install(None)
        .await
        .expect_err("missing checksum must fail closed");
    assert!(
        err.to_string().to_lowercase().contains("checksum"),
        "expected checksum error, got: {err}"
    );
    assert!(
        !mgr.status().await.installed,
        "binary must not be extracted when checksum verification fails"
    );
}

#[tokio::test]
async fn sidecar_rejects_ssrf_and_non_http_mirror_prefixes() {
    let root = tempfile::tempdir().unwrap();
    let mgr = SidecarManager::new(root.path().to_path_buf(), reqwest::Client::new());

    for bad_mirror in [
        "http://127.0.0.1:8080",
        "http://localhost:9000",
        "http://169.254.169.254/latest/meta-data",
        "http://[::1]:8080",
        "file:///etc/passwd",
        "ftp://mirror.example.com",
    ] {
        let err = mgr
            .update_config(LocalOpenListConfigPatch {
                preferred_port: None,
                bind_lan: None,
                auto_start: None,
                mirror_prefix: Some(bad_mirror.to_string()),
            })
            .await
            .expect_err("dangerous mirror prefix must be rejected");
        assert!(
            err.to_string().to_lowercase().contains("mirror"),
            "expected mirror rejection for {bad_mirror}, got: {err}"
        );
    }
}

#[tokio::test]
#[ignore = "live GitHub Releases download + real OpenList binary E2E smoke test"]
async fn live_official_openlist_sidecar_e2e() {
    use rust_lib_orbis::models::{ServerConfig, ServerType};
    use rust_lib_orbis::storage::build_provider;

    let root = tempfile::tempdir().unwrap();
    let http = reqwest::Client::builder()
        .user_agent("Orbis-LiveE2E/2.4.0")
        .build()
        .unwrap();
    let mgr = SidecarManager::new(root.path().to_path_buf(), http);

    // 1. Download real official OpenList release + verify real md5.txt.
    let installed = mgr.install(None).await.expect("real GitHub install failed");
    println!(
        "[LIVE E2E] Installed OpenList {} at {}",
        installed.installed_version, installed.binary_path
    );
    assert!(installed.installed);
    assert!(
        installed.installed_version.starts_with('v'),
        "expected version like v4.x, got {}",
        installed.installed_version
    );

    // 2. Start real openlist server on ephemeral localhost port (never touches 5244).
    let free_port = {
        let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        l.local_addr().unwrap().port()
    };
    mgr.update_config(LocalOpenListConfigPatch {
        preferred_port: Some(i32::from(free_port)),
        bind_lan: Some(false),
        auto_start: Some(false),
        mirror_prefix: None,
    })
    .await
    .unwrap();

    let started = mgr.start().await.expect("real OpenList start failed");
    println!(
        "[LIVE E2E] Started at {} (phase={:?}, logs={})",
        started.status.local_url,
        started.status.phase,
        started.status.recent_logs.len()
    );
    assert_eq!(started.status.phase, SidecarPhase::Running);
    let init_pwd = started
        .initial_admin_password
        .expect("first start must return bootstrapped admin password");
    assert_eq!(init_pwd.len(), 20);

    // 3. Authenticate with real OpenListProvider using the bootstrapped admin password!
    let cfg = ServerConfig {
        id: "__orbis_local_openlist__".to_string(),
        name: "本机 OpenList".to_string(),
        server_type: ServerType::OpenList,
        base_url: started.status.local_url.clone(),
        username: "admin".to_string(),
        password: init_pwd.clone(),
        root_path: "/".to_string(),
        allow_insecure_tls: false,
        max_concurrency: 4,
        created_at: 0,
        updated_at: 0,
    };
    let provider = build_provider(&cfg).unwrap();
    provider
        .test_connection()
        .await
        .expect("real OpenListProvider login & probe failed");
    let perms = provider
        .permissions()
        .await
        .expect("real OpenListProvider permissions probe failed");
    println!(
        "[LIVE E2E] OpenListProvider authenticated: can_write={} can_delete={} can_offline_dl={}",
        perms.can_write, perms.can_delete, perms.can_offline_dl
    );
    assert!(perms.can_write && perms.can_delete);

    // 4. Reset admin password live and re-authenticate with the new password.
    let reset_pwd = mgr
        .reset_admin_password()
        .await
        .expect("live admin password reset failed");
    assert_ne!(reset_pwd, init_pwd);
    let mut cfg2 = cfg;
    cfg2.password = reset_pwd;
    let provider2 = build_provider(&cfg2).unwrap();
    provider2
        .test_connection()
        .await
        .expect("post-reset login failed");
    println!("[LIVE E2E] Post-reset admin password login PASS!");

    // 5. Stop cleanly and verify port is immediately free (0 orphan processes).
    let stopped = mgr.stop().await.unwrap();
    assert_eq!(stopped.phase, SidecarPhase::Stopped);
    assert!(
        std::net::TcpListener::bind(("127.0.0.1", free_port)).is_ok(),
        "port {free_port} must be released immediately after stop()"
    );
    println!("[LIVE E2E] Stopped cleanly, port {free_port} released!");
}
