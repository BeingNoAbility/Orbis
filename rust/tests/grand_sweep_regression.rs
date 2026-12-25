//! Grand Sweep regression tests covering confirmed Rust P0/P1/P2/P3 defects.
//!
//! Uses only synthetic loopback mock servers and temporary directories (zero
//! external network calls or real credentials).

use std::sync::Arc;
use std::time::Duration;

use async_trait::async_trait;
use rust_lib_orbis::archive::peek_zip_entries;
use rust_lib_orbis::crypto::generate_totp_code;
use rust_lib_orbis::db::Database;
use rust_lib_orbis::models::{
    normalize_virtual_path, Capabilities, DirPage, FileEntry, FileType, PlaybackProgress,
    ResolvedStream, ServerConfig, ServerType, TransferStatus,
};
use rust_lib_orbis::proxy::pairing::PairingServer;
use rust_lib_orbis::proxy::LocalProxyServer;
use rust_lib_orbis::storage::local::LocalStorageProvider;
use rust_lib_orbis::storage::openlist::OpenListProvider;
use rust_lib_orbis::storage::provider::StorageProvider;
use rust_lib_orbis::storage::webdav::WebDavProvider;
use rust_lib_orbis::transfer::manager::{part_path_for, TransferManager};
use serde_json::json;
use wiremock::matchers::{method, path, path_regex};
use wiremock::{Mock, MockServer, Request, Respond, ResponseTemplate};

fn mock_openlist_config(base_url: &str) -> ServerConfig {
    ServerConfig {
        id: "srv-ol-test".to_string(),
        name: "Mock OpenList".to_string(),
        server_type: ServerType::OpenList,
        base_url: base_url.to_string(),
        username: "testuser".to_string(),
        password: "testpassword".to_string(),
        root_path: "/".to_string(),
        allow_insecure_tls: false,
        max_concurrency: 4,
        created_at: 0,
        updated_at: 0,
    }
}

fn mock_webdav_config(base_url: &str, root_path: &str) -> ServerConfig {
    ServerConfig {
        id: "srv-dav-test".to_string(),
        name: "Mock WebDAV".to_string(),
        server_type: ServerType::WebDav,
        base_url: base_url.to_string(),
        username: "davuser".to_string(),
        password: "davpassword".to_string(),
        root_path: root_path.to_string(),
        allow_insecure_tls: false,
        max_concurrency: 4,
        created_at: 0,
        updated_at: 0,
    }
}

/// A-01 (P0): OpenList cross-dir move+rename failure MUST NOT delete a non-empty
/// staging directory when rollback fails.
#[tokio::test]
async fn a01_openlist_move_rename_failure_preserves_staging_dir_if_rollback_fails() {
    let server = MockServer::start().await;

    Mock::given(method("POST"))
        .and(path("/api/auth/login"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 200, "message": "ok", "data": { "token": "tok-a01" }
        })))
        .mount(&server)
        .await;

    // Make `src/dst_name` appear to exist so OpenList uses the staging-dir path.
    Mock::given(method("POST"))
        .and(path("/api/fs/get"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 200,
            "message": "ok",
            "data": { "name": "a (1).mkv", "is_dir": false, "size": 100 }
        })))
        .mount(&server)
        .await;

    Mock::given(method("POST"))
        .and(path("/api/fs/mkdir"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 200, "message": "ok", "data": null
        })))
        .mount(&server)
        .await;

    // First move (into staging) succeeds; second move (rollback out of staging) fails!
    let move_calls = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let move_calls_clone = move_calls.clone();
    Mock::given(method("POST"))
        .and(path("/api/fs/move"))
        .respond_with(move |_req: &Request| {
            let n = move_calls_clone.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            if n == 0 {
                ResponseTemplate::new(200)
                    .set_body_json(json!({ "code": 200, "message": "ok", "data": null }))
            } else {
                ResponseTemplate::new(200).set_body_json(
                    json!({ "code": 500, "message": "rollback failed", "data": null }),
                )
            }
        })
        .mount(&server)
        .await;

    // Rename inside staging fails (e.g., transient server error / 429).
    Mock::given(method("POST"))
        .and(path("/api/fs/rename"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 500, "message": "rename denied", "data": null
        })))
        .mount(&server)
        .await;

    // `/api/fs/remove` MUST NOT be called when rollback failed!
    Mock::given(method("POST"))
        .and(path("/api/fs/remove"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 200, "message": "ok", "data": null
        })))
        .expect(0)
        .mount(&server)
        .await;

    let ol = OpenListProvider::new(mock_openlist_config(&server.uri())).expect("provider");
    let err = ol
        .move_item_resolved("/src", "/dst", "a.mkv", "a (1).mkv", false)
        .await
        .expect_err("move_item_resolved should fail when rename fails");
    let msg = err.to_string();
    assert!(
        msg.contains(".orbis_tmp_"),
        "error should inform user where preserved staging dir is: {msg}"
    );
}

/// A-02 (P1, live repro): WebDAV PROPFIND must decode XML entities (`&amp;`, `&apos;`, `&quot;`,
/// numeric refs) and preserve surrounding spaces in filenames (`Tom & Jerry.mkv`).
#[tokio::test]
async fn a02_webdav_propfind_preserves_xml_entities_and_spaces() {
    let server = MockServer::start().await;
    let xml = r#"<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response>
    <D:href>/dav/</D:href>
    <D:propstat>
      <D:prop>
        <D:resourcetype><D:collection/></D:resourcetype>
      </D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
  <D:response>
    <D:href>/dav/Tom%20%26%20Jerry.mkv</D:href>
    <D:propstat>
      <D:prop>
        <D:displayname>Tom &amp; Jerry.mkv</D:displayname>
        <D:getcontentlength>4096</D:getcontentlength>
        <D:getetag>&quot;etag-1&quot;</D:getetag>
      </D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
  <D:response>
    <D:href>/dav/Bob%27s%20%26%20Alice.txt</D:href>
    <D:propstat>
      <D:prop>
        <D:displayname>Bob&apos;s &#38; Alice.txt</D:displayname>
        <D:getcontentlength>128</D:getcontentlength>
      </D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
</D:multistatus>"#;

    Mock::given(method("PROPFIND"))
        .and(path("/dav/"))
        .respond_with(ResponseTemplate::new(207).set_body_raw(xml, "application/xml"))
        .mount(&server)
        .await;

    let dav = WebDavProvider::new(mock_webdav_config(&format!("{}/dav", server.uri()), "/"))
        .expect("dav provider");
    let page = dav
        .list_dir("/", 1, 50, true, None)
        .await
        .expect("list_dir");
    assert_eq!(page.entries.len(), 2);
    let names: Vec<&str> = page.entries.iter().map(|e| e.name.as_str()).collect();
    assert!(
        names.contains(&"Tom & Jerry.mkv"),
        "expected 'Tom & Jerry.mkv', got {names:?}"
    );
    assert!(
        names.contains(&"Bob's & Alice.txt"),
        "expected \"Bob's & Alice.txt\", got {names:?}"
    );
    let tj = page
        .entries
        .iter()
        .find(|e| e.name == "Tom & Jerry.mkv")
        .unwrap();
    assert_eq!(tj.etag.as_deref(), Some("\"etag-1\""));
}

/// A-06 (P1): WebDAV root_path containing spaces and CJK characters must be
/// percent-encoded on outbound requests and stripped accurately on response hrefs.
#[tokio::test]
async fn a06_webdav_encoded_root_path_round_trips_cleanly() {
    let server = MockServer::start().await;
    let xml = r#"<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response>
    <D:href>/dav/My%20Media/%E7%94%B5%E5%BD%B1/</D:href>
    <D:propstat>
      <D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
  <D:response>
    <D:href>/dav/My%20Media/%E7%94%B5%E5%BD%B1/ep01.mkv</D:href>
    <D:propstat>
      <D:prop><D:getcontentlength>1024</D:getcontentlength></D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
</D:multistatus>"#;

    Mock::given(method("PROPFIND"))
        .and(path("/dav/My%20Media/%E7%94%B5%E5%BD%B1/"))
        .respond_with(ResponseTemplate::new(207).set_body_raw(xml, "application/xml"))
        .mount(&server)
        .await;

    let dav = WebDavProvider::new(mock_webdav_config(
        &format!("{}/dav", server.uri()),
        "/My Media/电影",
    ))
    .expect("dav provider");
    let page = dav
        .list_dir("/", 1, 50, true, None)
        .await
        .expect("list_dir");
    assert_eq!(page.entries.len(), 1);
    assert_eq!(page.entries[0].name, "ep01.mkv");
    assert_eq!(page.entries[0].path, "/ep01.mkv");
}

/// A-03 (P2) & D-19 (P2): Proxy returns 416 + `Content-Range: bytes */<len>` for
/// `Range: bytes=-0`, and transcodes GB18030 text to UTF-8 when `?decode_text=1`.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a03_and_d19_proxy_range_zero_416_and_decode_text() {
    let dir = tempfile::tempdir().expect("tempdir");
    let file_path = dir.path().join("gbk_sample.txt");
    // "你好世界" encoded in GB18030: C4 E3 BA C3 CA C0 BD E7
    let gbk_bytes: &[u8] = &[0xC4, 0xE3, 0xBA, 0xC3, 0xCA, 0xC0, 0xBD, 0xE7];
    std::fs::write(&file_path, gbk_bytes).expect("write gbk");

    let proxy = LocalProxyServer::start(&tokio::runtime::Handle::current())
        .await
        .expect("start proxy");
    let url = proxy
        .register_passthrough_stream(
            ResolvedStream {
                url: format!("local://{}", file_path.display()),
                headers: Default::default(),
                content_length: Some(i64::try_from(gbk_bytes.len()).unwrap()),
                accept_ranges: true,
                expires_at: None,
            },
            None,
            false,
        )
        .await;

    let client = reqwest::Client::new();

    // A-03: bytes=-0 MUST return 416 with Content-Range: bytes */8 (never panic!)
    let resp_416 = client
        .get(&url)
        .header("Range", "bytes=-0")
        .send()
        .await
        .expect("range -0 request");
    assert_eq!(resp_416.status().as_u16(), 416);
    assert_eq!(
        resp_416
            .headers()
            .get("content-range")
            .and_then(|v| v.to_str().ok()),
        Some("bytes */8")
    );

    // D-19: raw GET preserves original GB18030 bytes verbatim
    let raw_bytes = client
        .get(&url)
        .send()
        .await
        .expect("raw get")
        .bytes()
        .await
        .expect("raw bytes");
    assert_eq!(&raw_bytes[..], gbk_bytes);

    // D-19: GET with ?decode_text=1 transcodes GB18030 -> valid UTF-8
    let decoded_url = format!("{url}?decode_text=1");
    let decoded_text = client
        .get(&decoded_url)
        .send()
        .await
        .expect("decoded get")
        .text()
        .await
        .expect("decoded text");
    assert_eq!(decoded_text, "你好世界");
}

/// A-04 (P1): Malformed ZIP64 header with overflowing offset must return Err cleanly (no panic).
#[tokio::test]
async fn a04_malformed_zip64_offset_returns_err_without_panic() {
    let server = MockServer::start().await;
    let mut payload = vec![0u8; 128];
    let loc = 86;
    payload[loc..loc + 4].copy_from_slice(&0x0706_4b50u32.to_le_bytes());
    payload[loc + 8..loc + 16].copy_from_slice(&(u64::MAX - 10).to_le_bytes());
    let eocd = 106;
    payload[eocd..eocd + 4].copy_from_slice(&0x0605_4b50u32.to_le_bytes());
    payload[eocd + 12..eocd + 16].copy_from_slice(&0xFFFF_FFFFu32.to_le_bytes());
    payload[eocd + 16..eocd + 20].copy_from_slice(&0xFFFF_FFFFu32.to_le_bytes());

    let bytes = Arc::new(payload);
    struct RangeResponder(Arc<Vec<u8>>);
    impl Respond for RangeResponder {
        fn respond(&self, req: &Request) -> ResponseTemplate {
            let total = self.0.len();
            if req.method.as_str() == "HEAD" {
                return ResponseTemplate::new(200)
                    .insert_header("content-length", total.to_string().as_str())
                    .insert_header("accept-ranges", "bytes");
            }
            ResponseTemplate::new(206)
                .insert_header(
                    "content-range",
                    format!("bytes 0-{}/{total}", total - 1).as_str(),
                )
                .set_body_bytes(self.0.as_ref().clone())
        }
    }

    Mock::given(path_regex(".*"))
        .respond_with(RangeResponder(bytes))
        .mount(&server)
        .await;

    let stream = ResolvedStream {
        url: format!("{}/corrupt.zip", server.uri()),
        headers: Default::default(),
        content_length: Some(128),
        accept_ranges: true,
        expires_at: None,
    };
    let client = reqwest::Client::new();
    let res = peek_zip_entries(&client, &stream).await;
    assert!(res.is_err(), "corrupt ZIP64 must return Err, not panic");
}

/// A-05 (P1) & A-14 (P1) & A-13 (P1): LocalStorageProvider resolves directory symlinks
/// in `list_dir`, copies symlinked directories cleanly, and rejects unsafe basenames.
#[cfg(unix)]
#[tokio::test]
async fn a05_a13_a14_local_symlink_dir_listing_copy_and_basename_guard() {
    use std::os::unix::fs::symlink;

    let dir = tempfile::tempdir().expect("tempdir");
    let target_dir = dir.path().join("real_folder");
    std::fs::create_dir(&target_dir).expect("mkdir target");
    std::fs::write(target_dir.join("hello.txt"), b"world").expect("write file");

    let link_dir = dir.path().join("linked_folder");
    symlink(&target_dir, &link_dir).expect("create dir symlink");

    let dst_dir = dir.path().join("dest");
    std::fs::create_dir(&dst_dir).expect("mkdir dest");

    let provider = LocalStorageProvider::new();
    let root_str = dir.path().to_string_lossy().to_string();
    let dst_str = dst_dir.to_string_lossy().to_string();

    // A-14: Symlink pointing to a directory MUST be listed with is_dir == true
    let page = provider
        .list_dir(&root_str, 1, 100, true, None)
        .await
        .expect("list_dir");
    let linked = page
        .entries
        .iter()
        .find(|e| e.name == "linked_folder")
        .expect("linked_folder present");
    assert!(
        linked.is_dir,
        "symlink to directory must have is_dir == true"
    );

    // A-05: Copying a symlinked directory MUST actually copy its files into dst!
    provider
        .copy_items(&root_str, &dst_str, &["linked_folder".to_string()])
        .await
        .expect("copy symlink dir");
    let copied_file = dst_dir.join("linked_folder").join("hello.txt");
    assert!(
        copied_file.exists(),
        "A-05: symlinked directory content must be copied, not skipped"
    );

    // A-13: Unsafe basenames containing path separators or `..` must be rejected
    assert!(provider
        .rename(&format!("{root_str}/real_folder"), "../escape")
        .await
        .is_err());
    assert!(provider
        .rename(&format!("{root_str}/real_folder"), "a/b")
        .await
        .is_err());
}

/// A-21 (P2): PairingServer must reject non-http/https schemes in base_url.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a21_pairing_server_rejects_non_http_schemes() {
    let server = PairingServer::start(&tokio::runtime::Handle::current(), "127.0.0.1:0")
        .await
        .expect("start pairing");
    let url = server.pairing_url("127.0.0.1");
    let client = reqwest::Client::new();

    for bad_scheme in [
        "file:///etc/passwd",
        "javascript:alert(1)",
        "ftp://127.0.0.1",
    ] {
        let resp = client
            .post(&url)
            .json(&json!({
                "pin": server.pin(),
                "name": "Bad Scheme",
                "server_type": "openlist",
                "base_url": bad_scheme,
                "username": "u",
                "password": "p"
            }))
            .send()
            .await
            .expect("post");
        assert_eq!(
            resp.status().as_u16(),
            400,
            "scheme {bad_scheme} must be rejected with 400"
        );
    }
}

/// A-24 (P2), A-27 (P3), A-30 (P3), D-18 (P2):
/// - Corrupt dir_cache degrades to cache miss
/// - Filenames with leading/trailing spaces preserved by normalize_virtual_path
/// - TOTP supports SHA256 and rejects unsupported algorithm
/// - list_recent_playback_progress filters out `.epub` entries
#[test]
fn a24_a27_a30_d18_db_paths_totp_and_epub_continue_watching_filter() {
    // A-27: preserve spaces in filenames
    assert_eq!(
        normalize_virtual_path("/Folder/ leading and trailing .txt"),
        "/Folder/ leading and trailing .txt"
    );

    // A-30: TOTP SHA256 supported, MD5 rejected
    let code = generate_totp_code(
        "otpauth://totp/Orbis:demo?secret=JBSWY3DPEHPK3PXP&algorithm=SHA256&digits=6&period=30",
        1_700_000_000,
    )
    .expect("SHA256 otpauth must generate 6-digit code");
    assert_eq!(code.len(), 6);

    assert!(
        generate_totp_code(
            "otpauth://totp/Orbis:demo?secret=JBSWY3DPEHPK3PXP&algorithm=MD5",
            1_700_000_000,
        )
        .is_none(),
        "unsupported TOTP algorithm must be rejected"
    );

    // A-24 & D-18: SQLite corrupt dir_cache + EPUB filtered from Continue Watching
    let dir = tempfile::tempdir().expect("tempdir");
    let db_path = dir.path().join("orbis_test.db");
    let db = Database::open(&db_path).expect("open db");
    let srv = mock_openlist_config("http://127.0.0.1:5244");
    db.upsert_server(&srv).expect("insert server");

    // Inject corrupt dir_cache JSON directly into SQLite
    {
        let conn = rusqlite::Connection::open(&db_path).expect("raw sqlite");
        conn.execute(
            "INSERT INTO dir_cache (server_id, dir_path, entries_json, total, fetched_at)
             VALUES (?1, ?2, ?3, 1, 1000)",
            rusqlite::params![&srv.id, "/broken", "{not-valid-json"],
        )
        .expect("insert corrupt cache row");
    }
    let cached = db
        .get_dir_cache(&srv.id, "/broken", 2000, None)
        .expect("corrupt cache must degrade to miss");
    assert!(cached.is_none());

    // D-18: EPUB progress must NOT appear in list_recent_playback_progress
    db.save_playback_progress(&PlaybackProgress {
        server_id: srv.id.clone(),
        remote_path: "/Books/novel.epub".to_string(),
        position_ms: 45_000,
        duration_ms: 100_000,
        updated_at: 2_000_000,
        cover_path: None,
    })
    .expect("save epub progress");
    db.save_playback_progress(&PlaybackProgress {
        server_id: srv.id.clone(),
        remote_path: "/Movies/film.mkv".to_string(),
        position_ms: 60_000,
        duration_ms: 600_000,
        updated_at: 1_900_000,
        cover_path: None,
    })
    .expect("save video progress");

    let recent = db
        .list_recent_playback_progress(&srv.id, 8)
        .expect("list recent");
    assert_eq!(recent.len(), 1);
    assert_eq!(recent[0].remote_path, "/Movies/film.mkv");
}

/// A-01 (P0 edge case): If the FIRST move (into staging) returns an ambiguous error
/// (e.g. network timeout after server-side move), OpenListProvider MUST inspect staging
/// before deleting it, preserving non-empty staging dirs and only deleting verified-empty ones.
#[tokio::test]
async fn a01_openlist_ambiguous_first_move_checks_staging_before_remove() {
    // Subcase 1: staging is NOT empty -> MUST NOT call /api/fs/remove
    {
        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .and(path("/api/auth/login"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({
                "code": 200, "message": "ok", "data": { "token": "tok-a01-b" }
            })))
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/api/fs/get"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({
                "code": 200, "message": "ok",
                "data": { "name": "dup.mkv", "is_dir": false, "size": 100 }
            })))
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/api/fs/mkdir"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({
                "code": 200, "message": "ok", "data": null
            })))
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/api/fs/move"))
            .respond_with(ResponseTemplate::new(502).set_body_string("gateway timeout"))
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/api/fs/list"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({
                "code": 200,
                "message": "ok",
                "data": {
                    "content": [{ "name": "a.mkv", "is_dir": false, "size": 100 }],
                    "total": 1
                }
            })))
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/api/fs/remove"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({
                "code": 200, "message": "ok", "data": null
            })))
            .expect(0)
            .mount(&server)
            .await;

        let ol = OpenListProvider::new(mock_openlist_config(&server.uri())).expect("provider");
        let err = ol
            .move_item_resolved("/src", "/dst", "a.mkv", "dup.mkv", false)
            .await
            .expect_err("ambiguous first move must fail");
        assert!(
            err.to_string().contains(".orbis_tmp_"),
            "error should include preserved staging path: {err}"
        );
    }

    // Subcase 2: staging IS verified empty -> cleans up empty staging dir once
    {
        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .and(path("/api/auth/login"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({
                "code": 200, "message": "ok", "data": { "token": "tok-a01-c" }
            })))
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/api/fs/get"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({
                "code": 200, "message": "ok",
                "data": { "name": "dup.mkv", "is_dir": false, "size": 100 }
            })))
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/api/fs/mkdir"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({
                "code": 200, "message": "ok", "data": null
            })))
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/api/fs/move"))
            .respond_with(ResponseTemplate::new(500).set_body_string("move rejected"))
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/api/fs/list"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({
                "code": 200,
                "message": "ok",
                "data": { "content": [], "total": 0 }
            })))
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/api/fs/remove"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({
                "code": 200, "message": "ok", "data": null
            })))
            .expect(1)
            .mount(&server)
            .await;

        let ol = OpenListProvider::new(mock_openlist_config(&server.uri())).expect("provider");
        assert!(ol
            .move_item_resolved("/src", "/dst", "a.mkv", "dup.mkv", false)
            .await
            .is_err());
    }
}

/// A-06 (edge case): WebDAV root_path containing literal `%20` must NOT be double-decoded.
#[tokio::test]
async fn a06_webdav_literal_percent_in_root_path_not_double_decoded() {
    let server = MockServer::start().await;
    let xml = r#"<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response>
    <D:href>/dav/Literal%2520Dir/</D:href>
    <D:propstat>
      <D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
  <D:response>
    <D:href>/dav/Literal%2520Dir/clip.mkv</D:href>
    <D:propstat>
      <D:prop><D:getcontentlength>512</D:getcontentlength></D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
</D:multistatus>"#;

    Mock::given(method("PROPFIND"))
        .and(path("/dav/Literal%2520Dir/"))
        .respond_with(ResponseTemplate::new(207).set_body_raw(xml, "application/xml"))
        .mount(&server)
        .await;

    let dav = WebDavProvider::new(mock_webdav_config(
        &format!("{}/dav", server.uri()),
        "/Literal%20Dir",
    ))
    .expect("dav provider");
    let page = dav
        .list_dir("/", 1, 50, true, None)
        .await
        .expect("list_dir");
    assert_eq!(page.entries.len(), 1);
    assert_eq!(page.entries[0].name, "clip.mkv");
    assert_eq!(page.entries[0].path, "/clip.mkv");
}

/// D-19 (regression): Large >256 KiB valid UTF-8 CJK files cut mid-character at 256 KiB
/// MUST remain valid UTF-8 (never mis-transcoded as GB18030 mojibake) and return >256 KiB
/// bytes so TextPreviewPage signals truncation on BOTH local:// and remote HTTP streams.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn d19_large_utf8_cjk_decode_text_preserves_utf8_and_signals_truncation() {
    // Prefix 1 ASCII byte so 256 KiB + 16 lands cleanly mid-character across multiple CJK chunks.
    let unit = "你好世界测试大文件预览中文内容。\n";
    let mut big_utf8 = String::from("X");
    while big_utf8.len() < 300 * 1024 {
        big_utf8.push_str(unit);
    }
    let big_bytes = Arc::new(big_utf8.into_bytes());

    let dir = tempfile::tempdir().expect("tempdir");
    let local_file = dir.path().join("large_cjk.txt");
    std::fs::write(&local_file, big_bytes.as_slice()).expect("write large utf8");

    // Also serve identical bytes over a mock HTTP server supporting Range requests.
    let mock_http = MockServer::start().await;
    struct SliceRangeResponder(Arc<Vec<u8>>);
    impl Respond for SliceRangeResponder {
        fn respond(&self, req: &Request) -> ResponseTemplate {
            let total = self.0.len();
            if let Some(range) = req.headers.get("range").and_then(|v| v.to_str().ok()) {
                if let Some(spec) = range.strip_prefix("bytes=") {
                    let mut parts = spec.splitn(2, '-');
                    let start: usize = parts.next().unwrap_or("0").parse().unwrap_or(0);
                    let end: usize = parts
                        .next()
                        .and_then(|s| s.parse().ok())
                        .unwrap_or(total - 1)
                        .min(total - 1);
                    if start <= end && start < total {
                        return ResponseTemplate::new(206)
                            .insert_header(
                                "content-range",
                                format!("bytes {start}-{end}/{total}").as_str(),
                            )
                            .set_body_bytes(self.0[start..=end].to_vec());
                    }
                }
            }
            ResponseTemplate::new(200).set_body_bytes(self.0.as_ref().clone())
        }
    }
    Mock::given(method("GET"))
        .and(path("/large_cjk.txt"))
        .respond_with(SliceRangeResponder(Arc::clone(&big_bytes)))
        .mount(&mock_http)
        .await;

    // Also mount a UTF-16LE BOM file with an odd byte count on the HTTP mock server.
    let mut utf16_odd = vec![0xFFu8, 0xFEu8];
    for unit_u16 in "Hello你好".encode_utf16() {
        utf16_odd.extend_from_slice(&unit_u16.to_le_bytes());
    }
    utf16_odd.push(0x41); // stray trailing odd byte simulating mid-character range truncation
    Mock::given(method("GET"))
        .and(path("/utf16_odd.txt"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(utf16_odd))
        .mount(&mock_http)
        .await;

    let proxy = LocalProxyServer::start(&tokio::runtime::Handle::current())
        .await
        .expect("start proxy");
    let local_url = proxy
        .register_passthrough_stream(
            ResolvedStream {
                url: format!("local://{}", local_file.display()),
                headers: Default::default(),
                content_length: Some(i64::try_from(big_bytes.len()).unwrap()),
                accept_ranges: true,
                expires_at: None,
            },
            None,
            false,
        )
        .await;
    let http_url = proxy
        .register_passthrough_stream(
            ResolvedStream {
                url: format!("{}/large_cjk.txt", mock_http.uri()),
                headers: Default::default(),
                content_length: Some(i64::try_from(big_bytes.len()).unwrap()),
                accept_ranges: true,
                expires_at: None,
            },
            None,
            false,
        )
        .await;
    let utf16_url = proxy
        .register_passthrough_stream(
            ResolvedStream {
                url: format!("{}/utf16_odd.txt", mock_http.uri()),
                headers: Default::default(),
                content_length: None,
                accept_ranges: true,
                expires_at: None,
            },
            None,
            false,
        )
        .await;

    let client = reqwest::Client::new();
    for (label, base) in [("local", local_url), ("http", http_url)] {
        let resp = client
            .get(format!("{base}?decode_text=1"))
            .header("Range", "bytes=0-262144")
            .send()
            .await
            .expect("decode_text request");
        assert_eq!(resp.status().as_u16(), 200, "{label} should return 200");
        let text = resp.text().await.expect("valid utf-8 body");
        assert!(
            text.starts_with("X你好世界测试大文件预览中文内容。"),
            "{label} must preserve UTF-8 CJK without GB18030 mojibake, got: {:?}",
            &text[..text.len().min(60)]
        );
        assert!(
            text.len() > 256 * 1024,
            "{label} must return >256 KiB so TextPreviewPage detects truncation (got {})",
            text.len()
        );
    }

    let utf16_text = client
        .get(format!("{utf16_url}?decode_text=1"))
        .send()
        .await
        .expect("utf16 request")
        .text()
        .await
        .expect("utf16 text");
    assert_eq!(utf16_text, "Hello你好");
}

/// A-13 (edge case): LocalStorageProvider handles non-ASCII Unicode case-only renames.
#[tokio::test]
async fn a13_local_unicode_case_only_rename() {
    let dir = tempfile::tempdir().expect("tempdir");
    let orig = dir.path().join("Übung.txt");
    std::fs::write(&orig, b"unicode-case").expect("write orig");

    let provider = LocalStorageProvider::new();
    provider
        .rename(&orig.to_string_lossy(), "übung.txt")
        .await
        .expect("unicode case-only rename");

    let renamed = dir.path().join("übung.txt");
    assert!(renamed.exists(), "renamed file should exist");
    assert_eq!(std::fs::read(&renamed).expect("read"), b"unicode-case");
}

/// A-10 (P1): Small tail probes (`<= 128 KiB`, e.g. MKV Cues / MP4 moov) must not disrupt
/// sequential read-ahead on `LocalProxyServer::register_stream`.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a10_proxy_small_tail_probe_keeps_sequential_readahead_accurate() {
    let total_len: usize = 512 * 1024;
    let payload: Arc<Vec<u8>> = Arc::new(
        (0..total_len)
            .map(|i| u8::try_from((i * 31 + 7) % 251).unwrap())
            .collect(),
    );

    struct PatternRangeResponder(Arc<Vec<u8>>);
    impl Respond for PatternRangeResponder {
        fn respond(&self, req: &Request) -> ResponseTemplate {
            let total = self.0.len();
            if req.method.as_str() == "HEAD" {
                return ResponseTemplate::new(200)
                    .insert_header("content-length", total.to_string().as_str())
                    .insert_header("accept-ranges", "bytes");
            }
            if let Some(range) = req.headers.get("range").and_then(|v| v.to_str().ok()) {
                if let Some(spec) = range.strip_prefix("bytes=") {
                    let mut parts = spec.splitn(2, '-');
                    let start: usize = parts.next().unwrap_or("0").parse().unwrap_or(0);
                    let end: usize = parts
                        .next()
                        .and_then(|s| s.parse().ok())
                        .unwrap_or(total - 1)
                        .min(total - 1);
                    if start <= end && start < total {
                        return ResponseTemplate::new(206)
                            .insert_header(
                                "content-range",
                                format!("bytes {start}-{end}/{total}").as_str(),
                            )
                            .insert_header("accept-ranges", "bytes")
                            .set_body_bytes(self.0[start..=end].to_vec());
                    }
                }
            }
            ResponseTemplate::new(200)
                .insert_header("accept-ranges", "bytes")
                .set_body_bytes(self.0.as_ref().clone())
        }
    }

    let upstream = MockServer::start().await;
    Mock::given(path("/movie.mkv"))
        .respond_with(PatternRangeResponder(Arc::clone(&payload)))
        .mount(&upstream)
        .await;

    let proxy = LocalProxyServer::start(&tokio::runtime::Handle::current())
        .await
        .expect("proxy");
    let stream_url = proxy
        .register_stream(ResolvedStream {
            url: format!("{}/movie.mkv", upstream.uri()),
            headers: Default::default(),
            content_length: Some(i64::try_from(total_len).unwrap()),
            accept_ranges: true,
            expires_at: None,
        })
        .await;

    let client = reqwest::Client::new();
    // 1. Head read
    let head = client
        .get(&stream_url)
        .header("Range", "bytes=0-32767")
        .send()
        .await
        .expect("head");
    assert_eq!(head.status().as_u16(), 206);
    assert_eq!(&head.bytes().await.unwrap()[..], &payload[0..32768]);

    // 2. Small tail probe (8 KiB <= 128 KiB threshold)
    let tail = client
        .get(&stream_url)
        .header(
            "Range",
            format!("bytes={}-{}", total_len - 8192, total_len - 1),
        )
        .send()
        .await
        .expect("tail");
    assert_eq!(tail.status().as_u16(), 206);
    assert_eq!(
        &tail.bytes().await.unwrap()[..],
        &payload[total_len - 8192..]
    );

    // 3. Subsequent sequential reads stay exact and responsive
    for (start, end) in [(32768usize, 65535usize), (65536, 98303)] {
        let resp = client
            .get(&stream_url)
            .header("Range", format!("bytes={start}-{end}"))
            .send()
            .await
            .expect("seq");
        assert_eq!(resp.status().as_u16(), 206);
        assert_eq!(&resp.bytes().await.unwrap()[..], &payload[start..=end]);
    }
}

struct DelayedStubProvider {
    resolved: ResolvedStream,
}

#[async_trait]
impl StorageProvider for DelayedStubProvider {
    fn capabilities(&self) -> Capabilities {
        Capabilities {
            supports_pagination: false,
            supports_server_search: false,
            supports_thumbnails: false,
            supports_direct_link: true,
            supports_offline_dl: false,
        }
    }
    async fn test_connection(&self) -> rust_lib_orbis::error::CoreResult<()> {
        Ok(())
    }
    async fn list_dir(
        &self,
        _path: &str,
        _page: i32,
        _per_page: i32,
        _refresh: bool,
        _password: Option<&str>,
    ) -> rust_lib_orbis::error::CoreResult<DirPage> {
        Ok(DirPage {
            path: "/".into(),
            entries: vec![],
            total: 0,
            page: 1,
            per_page: 0,
            has_more: false,
            from_cache: false,
        })
    }
    async fn stat(
        &self,
        p: &str,
        _password: Option<&str>,
    ) -> rust_lib_orbis::error::CoreResult<FileEntry> {
        Ok(FileEntry {
            name: p.into(),
            path: p.into(),
            is_dir: false,
            size: 0,
            modified_at: 0,
            file_type: FileType::Other,
            thumb_url: None,
            etag: None,
            sign: None,
        })
    }
    async fn resolve_stream(
        &self,
        _path: &str,
        _password: Option<&str>,
    ) -> rust_lib_orbis::error::CoreResult<ResolvedStream> {
        Ok(self.resolved.clone())
    }
    async fn mkdir(&self, _path: &str) -> rust_lib_orbis::error::CoreResult<()> {
        Ok(())
    }
    async fn rename(&self, _path: &str, _new_name: &str) -> rust_lib_orbis::error::CoreResult<()> {
        Ok(())
    }
    async fn delete(
        &self,
        _dir_path: &str,
        _names: &[String],
    ) -> rust_lib_orbis::error::CoreResult<()> {
        Ok(())
    }
}

/// A-07 & A-09 (P1): Pausing then immediately cancelling a running download preserves
/// `Cancelled` precedence, cleans up the `.part` file, and `remove_task` stays deleted.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a07_a09_cancel_after_pause_cleans_part_and_does_not_revive_removed_task() {
    use axum::{extract::State, http::StatusCode, routing::get, Router};
    use tokio::net::TcpListener;
    use tokio::sync::Notify;

    #[derive(Clone)]
    struct GateState {
        started: Arc<Notify>,
        release: Arc<Notify>,
    }

    async fn slow_handler(State(st): State<GateState>) -> Vec<u8> {
        st.started.notify_one();
        st.release.notified().await;
        vec![0xABu8; 64 * 1024]
    }

    let started = Arc::new(Notify::new());
    let release = Arc::new(Notify::new());
    let app = Router::new()
        .route(
            "/slow.bin",
            get(slow_handler).head(|| async { StatusCode::OK }),
        )
        .with_state(GateState {
            started: Arc::clone(&started),
            release: Arc::clone(&release),
        });
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let server_task = tokio::spawn(async move {
        let _ = axum::serve(listener, app).await;
    });

    let db = Arc::new(Database::open_in_memory().expect("db"));
    let cfg = mock_openlist_config(&format!("http://{addr}"));
    db.upsert_server(&cfg).expect("upsert server");
    let manager = TransferManager::new(Arc::clone(&db), reqwest::Client::new());

    let provider: Arc<dyn StorageProvider> = Arc::new(DelayedStubProvider {
        resolved: ResolvedStream {
            url: format!("http://{addr}/slow.bin"),
            headers: vec![],
            content_length: Some(64 * 1024),
            accept_ranges: true,
            expires_at: None,
        },
    });

    let dir = tempfile::tempdir().expect("tempdir");
    let local_path = dir.path().join("slow.bin");
    let local_str = local_path.to_string_lossy().to_string();
    let part_file = part_path_for(&local_str);

    let mut rx = manager.subscribe();
    let task = manager
        .enqueue_download(
            &tokio::runtime::Handle::current(),
            &cfg,
            provider,
            "/slow.bin".to_string(),
            local_str.clone(),
        )
        .expect("enqueue");

    // Deterministic wait until the worker actually hits upstream (zero blind sleeps).
    tokio::time::timeout(Duration::from_secs(5), started.notified())
        .await
        .expect("worker must start upstream GET");
    manager.pause_task(&task.id).expect("pause");
    manager.cancel_task(&task.id).expect("cancel after pause");

    let mut saw_cancelled = false;
    let _ = tokio::time::timeout(Duration::from_secs(5), async {
        while let Ok(ev) = rx.recv().await {
            if ev.task_id == task.id && ev.status == TransferStatus::Cancelled {
                saw_cancelled = true;
                break;
            }
        }
    })
    .await;

    assert!(
        saw_cancelled,
        "cancel-after-pause must terminate as Cancelled"
    );
    assert!(
        !std::path::Path::new(&part_file).exists(),
        ".part file must be removed on cancel"
    );

    let tasks = manager.list_tasks().expect("list");
    let row = tasks.iter().find(|t| t.id == task.id).expect("row exists");
    assert_eq!(row.status, TransferStatus::Cancelled);

    manager.remove_task(&task.id).expect("remove");
    // Unblock the detached upstream handler and yield so any stray callbacks would have run.
    release.notify_waiters();
    for _ in 0..8 {
        tokio::task::yield_now().await;
    }
    server_task.abort();

    let after = manager.list_tasks().expect("list after remove");
    assert!(
        after.iter().all(|t| t.id != task.id),
        "removed task must not be revived by late progress writes"
    );
}
