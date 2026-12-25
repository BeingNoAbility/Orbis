//! Integration tests for the OpenList and WebDAV drivers, driven by `wiremock`.
//!
//! Every test exercises the real driver code against a mock HTTP server, so the
//! request bodies, headers and error mappings are asserted end-to-end.

use std::sync::Arc;

use rust_lib_orbis::error::{CoreError, CoreErrorCode};
use rust_lib_orbis::models::{
    AccountPermissions, Capabilities, FileType, ResolvedStream, ServerConfig, ServerType,
    TransferDirection, TransferStatus, TransferTask,
};
use rust_lib_orbis::storage::openlist::OpenListProvider;
use rust_lib_orbis::storage::provider::StorageProvider;
use rust_lib_orbis::storage::webdav::WebDavProvider;
use serde_json::json;
use wiremock::matchers::{body_partial_json, header, method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

fn openlist_config(base_url: &str) -> ServerConfig {
    ServerConfig {
        id: "srv-openlist".to_string(),
        name: "Local OpenList".to_string(),
        server_type: ServerType::OpenList,
        base_url: base_url.to_string(),
        username: "admin".to_string(),
        password: "admin".to_string(),
        root_path: "/".to_string(),
        allow_insecure_tls: false,
        max_concurrency: 4,
        created_at: 0,
        updated_at: 0,
    }
}

fn webdav_config(base_url: &str) -> ServerConfig {
    ServerConfig {
        id: "srv-webdav".to_string(),
        name: "Local WebDAV".to_string(),
        server_type: ServerType::WebDav,
        base_url: base_url.to_string(),
        username: "alice".to_string(),
        password: "s3cret".to_string(),
        root_path: "/".to_string(),
        allow_insecure_tls: false,
        max_concurrency: 4,
        created_at: 0,
        updated_at: 0,
    }
}

fn provider(base_url: &str) -> Arc<dyn StorageProvider> {
    Arc::new(OpenListProvider::new(openlist_config(base_url)).expect("openlist provider"))
}

fn dav(base_url: &str) -> Arc<dyn StorageProvider> {
    Arc::new(WebDavProvider::new(webdav_config(base_url)).expect("webdav provider"))
}

/// Mounts the standard OpenList login endpoint.
async fn mount_login(server: &MockServer) {
    Mock::given(method("POST"))
        .and(path("/api/auth/login"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 200,
            "message": "success",
            "data": { "token": "token-abc" }
        })))
        .mount(server)
        .await;
}

// ---------------------------------------------------------------------------
// 1. OpenList login + list_dir
// ---------------------------------------------------------------------------

#[tokio::test]
async fn openlist_login_then_list_dir_maps_entries() {
    let server = MockServer::start().await;
    mount_login(&server).await;

    Mock::given(method("POST"))
        .and(path("/api/fs/list"))
        .and(header("Authorization", "token-abc"))
        .and(body_partial_json(json!({
            "path": "/Movies",
            "password": "",
            "page": 1,
            "per_page": 2,
            "refresh": false
        })))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 200,
            "message": "success",
            "data": {
                "content": [
                    {
                        "name": "Action",
                        "size": 0,
                        "is_dir": true,
                        "modified": "2024-05-01T10:00:00Z",
                        "thumb": "",
                        "sign": ""
                    },
                    {
                        "name": "demo.mkv",
                        "size": 1048576,
                        "is_dir": false,
                        "modified": "2024-05-02 11:30:00",
                        "thumb": "/d/demo.mkv?type=thumb",
                        "sign": "sig-1"
                    }
                ],
                "total": 5
            }
        })))
        .mount(&server)
        .await;

    let page = provider(&server.uri())
        .list_dir("/Movies", 1, 2, false, None)
        .await
        .expect("list_dir");

    assert_eq!(page.path, "/Movies");
    assert_eq!(page.entries.len(), 2);
    assert_eq!(page.total, 5);
    assert!(page.has_more, "1 * 2 < 5 must report more pages");
    assert!(!page.from_cache);

    let dir = &page.entries[0];
    assert_eq!(dir.name, "Action");
    assert!(dir.is_dir);
    assert_eq!(dir.file_type, FileType::Directory);
    assert_eq!(dir.path, "/Movies/Action");
    assert_eq!(dir.modified_at, 1_714_557_600);
    assert!(dir.thumb_url.is_none(), "empty thumb must map to None");

    let file = &page.entries[1];
    assert_eq!(file.file_type, FileType::Video);
    assert_eq!(file.size, 1_048_576);
    assert_eq!(file.sign.as_deref(), Some("sig-1"));
    assert_eq!(
        file.thumb_url.as_deref(),
        Some(format!("{}/d/demo.mkv?type=thumb", server.uri()).as_str())
    );
    assert_eq!(file.modified_at, 1_714_649_400);
}

// ---------------------------------------------------------------------------
// 2. OpenList empty directory returns `content: null`
// ---------------------------------------------------------------------------

#[tokio::test]
async fn openlist_null_content_is_an_empty_directory() {
    let server = MockServer::start().await;
    mount_login(&server).await;

    Mock::given(method("POST"))
        .and(path("/api/fs/list"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 200,
            "message": "success",
            "data": { "content": null, "total": 0 }
        })))
        .mount(&server)
        .await;

    let page = provider(&server.uri())
        .list_dir("/Empty", 1, 100, true, None)
        .await
        .expect("list_dir must not fail on null content");

    assert!(page.entries.is_empty());
    assert_eq!(page.total, 0);
    assert!(!page.has_more);
}

// ---------------------------------------------------------------------------
// 3. OpenList fs/get -> resolve_stream
// ---------------------------------------------------------------------------

#[tokio::test]
async fn openlist_resolve_stream_extracts_raw_url_and_headers() {
    let server = MockServer::start().await;
    mount_login(&server).await;

    Mock::given(method("POST"))
        .and(path("/api/fs/get"))
        .and(body_partial_json(json!({ "path": "/Movies/demo.mkv" })))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 200,
            "message": "success",
            "data": {
                "name": "demo.mkv",
                "size": 2048,
                "is_dir": false,
                "modified": "2024-05-02T11:30:00Z",
                "raw_url": "/d/demo.mkv?sign=sig-1",
                "sign": "sig-1",
                "thumb": "",
                "header": {
                    "X-Custom-Auth": "custom-value",
                    "Referer": "http://openlist.local/"
                }
            }
        })))
        .mount(&server)
        .await;

    let resolved: ResolvedStream = provider(&server.uri())
        .resolve_stream("/Movies/demo.mkv", None)
        .await
        .expect("resolve_stream");

    assert_eq!(
        resolved.url,
        format!("{}/d/demo.mkv?sign=sig-1", server.uri())
    );
    assert_eq!(resolved.content_length, Some(2048));
    assert!(resolved.accept_ranges);
    assert_eq!(resolved.headers.len(), 2);
    let map: std::collections::HashMap<_, _> = resolved
        .headers
        .iter()
        .map(|h| (h.name.clone(), h.value.clone()))
        .collect();
    assert_eq!(
        map.get("X-Custom-Auth").map(String::as_str),
        Some("custom-value")
    );
    assert_eq!(
        map.get("Referer").map(String::as_str),
        Some("http://openlist.local/")
    );
}

#[tokio::test]
async fn openlist_resolve_stream_accepts_json_encoded_header() {
    let server = MockServer::start().await;
    mount_login(&server).await;

    Mock::given(method("POST"))
        .and(path("/api/fs/get"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 200,
            "message": "success",
            "data": {
                "name": "demo.mkv",
                "size": 10,
                "is_dir": false,
                "modified": "",
                "raw_url": "https://cdn.example.com/demo.mkv",
                "sign": "",
                "thumb": "",
                "header": "{\"X-From-String\":\"yes\"}"
            }
        })))
        .mount(&server)
        .await;

    let resolved = provider(&server.uri())
        .resolve_stream("/demo.mkv", None)
        .await
        .expect("resolve_stream");
    assert_eq!(resolved.url, "https://cdn.example.com/demo.mkv");
    assert_eq!(resolved.headers.len(), 1);
    assert_eq!(resolved.headers[0].name, "X-From-String");
    assert_eq!(resolved.headers[0].value, "yes");
}

// ---------------------------------------------------------------------------
// 4. OpenList password-protected folder
// ---------------------------------------------------------------------------

#[tokio::test]
async fn openlist_password_error_maps_to_password_required() {
    let server = MockServer::start().await;
    mount_login(&server).await;

    Mock::given(method("POST"))
        .and(path("/api/fs/list"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 403,
            "message": "password is incorrect",
            "data": null
        })))
        .mount(&server)
        .await;

    let err = provider(&server.uri())
        .list_dir("/Private", 1, 100, false, Some("wrong"))
        .await
        .expect_err("must fail");

    match err {
        CoreError::PasswordRequired(path) => assert_eq!(path, "/Private"),
        other => panic!("expected PasswordRequired, got {other:?}"),
    }
    let ffi = CoreError::PasswordRequired("/Private".to_string()).to_ffi_error();
    assert_eq!(ffi.code, CoreErrorCode::PasswordRequired);
    assert_eq!(ffi.message, "/Private");
}

#[tokio::test]
async fn openlist_auth_code_retries_once_after_clearing_token() {
    let server = MockServer::start().await;

    Mock::given(method("POST"))
        .and(path("/api/auth/login"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 200,
            "message": "success",
            "data": { "token": "token-1" }
        })))
        .up_to_n_times(1)
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/auth/login"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 200,
            "message": "success",
            "data": { "token": "token-2" }
        })))
        .mount(&server)
        .await;

    // First listing attempt answers 401, forcing a re-login and one retry.
    Mock::given(method("POST"))
        .and(path("/api/fs/list"))
        .and(header("Authorization", "token-1"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 401,
            "message": "token expired",
            "data": null
        })))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/fs/list"))
        .and(header("Authorization", "token-2"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 200,
            "message": "success",
            "data": { "content": [], "total": 0 }
        })))
        .mount(&server)
        .await;

    let page = provider(&server.uri())
        .list_dir("/", 1, 100, true, None)
        .await
        .expect("retry after 401 must succeed");
    assert!(page.entries.is_empty());
}

// ---------------------------------------------------------------------------
// 5. OpenList search / mkdir / rename / delete
// ---------------------------------------------------------------------------

#[tokio::test]
async fn openlist_search_mkdir_rename_delete_round_trip() {
    let server = MockServer::start().await;
    mount_login(&server).await;

    Mock::given(method("POST"))
        .and(path("/api/fs/search"))
        .and(body_partial_json(json!({
            "parent": "/Movies",
            "keywords": "demo",
            "scope": 0,
            "page": 1,
            "per_page": 50,
            "password": ""
        })))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 200,
            "message": "success",
            "data": {
                "content": [
                    { "parent": "/Movies/Action", "name": "demo.mkv", "is_dir": false, "size": 42 }
                ],
                "total": 1
            }
        })))
        .mount(&server)
        .await;

    Mock::given(method("POST"))
        .and(path("/api/fs/mkdir"))
        .and(body_partial_json(json!({ "path": "/Movies/NewFolder" })))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 200, "message": "success", "data": null
        })))
        .mount(&server)
        .await;

    Mock::given(method("POST"))
        .and(path("/api/fs/rename"))
        .and(body_partial_json(json!({
            "path": "/Movies/demo.mkv",
            "name": "renamed.mkv"
        })))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 200, "message": "success", "data": null
        })))
        .mount(&server)
        .await;

    Mock::given(method("POST"))
        .and(path("/api/fs/remove"))
        .and(body_partial_json(json!({
            "dir": "/Movies",
            "names": ["demo.mkv", "poster.jpg"]
        })))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 200, "message": "success", "data": null
        })))
        .mount(&server)
        .await;

    let driver = provider(&server.uri());

    let found = driver
        .search("/Movies", "demo", 1, 50)
        .await
        .expect("search");
    assert_eq!(found.entries.len(), 1);
    assert_eq!(found.entries[0].path, "/Movies/Action/demo.mkv");
    assert_eq!(found.entries[0].file_type, FileType::Video);
    assert_eq!(found.total, 1);

    driver.mkdir("/Movies/NewFolder").await.expect("mkdir");
    driver
        .rename("/Movies/demo.mkv", "renamed.mkv")
        .await
        .expect("rename");
    driver
        .delete(
            "/Movies",
            &["demo.mkv".to_string(), "poster.jpg".to_string()],
        )
        .await
        .expect("delete");
}

#[tokio::test]
async fn openlist_missing_path_maps_to_not_found() {
    let server = MockServer::start().await;
    mount_login(&server).await;
    Mock::given(method("POST"))
        .and(path("/api/fs/list"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 404, "message": "object not found", "data": null
        })))
        .mount(&server)
        .await;

    let err = provider(&server.uri())
        .list_dir("/missing", 1, 10, false, None)
        .await
        .expect_err("must fail");
    assert!(matches!(err, CoreError::NotFound(p) if p == "/missing"));
}

// ---------------------------------------------------------------------------
// 6. WebDAV PROPFIND
// ---------------------------------------------------------------------------

const PROPFIND_BODY: &str = r#"<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:" xmlns:lp1="DAV:">
  <D:response>
    <D:href>/dav/Movies/</D:href>
    <D:propstat>
      <D:prop>
        <D:displayname>Movies</D:displayname>
        <lp1:getcontentlength>0</lp1:getcontentlength>
        <D:getlastmodified>Wed, 01 May 2024 10:00:00 GMT</D:getlastmodified>
        <D:resourcetype><D:collection/></D:resourcetype>
      </D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
  <d:response>
    <d:href>/dav/Movies/%E6%B5%8B%E8%AF%95.mkv</d:href>
    <d:propstat>
      <d:prop>
        <d:displayname>%E6%B5%8B%E8%AF%95.mkv</d:displayname>
        <d:getcontentlength>4096</d:getcontentlength>
        <d:getlastmodified>Thu, 02 May 2024 11:30:00 GMT</d:getlastmodified>
        <d:getetag>"etag-42"</d:getetag>
        <d:resourcetype/>
      </d:prop>
      <d:status>HTTP/1.1 200 OK</d:status>
    </d:propstat>
  </d:response>
  <D:response>
    <D:href>/dav/Movies/Sub/</D:href>
    <D:propstat>
      <D:prop>
        <D:displayname>Sub</D:displayname>
        <D:getcontentlength>0</D:getcontentlength>
        <D:getlastmodified>Fri, 03 May 2024 09:00:00 GMT</D:getlastmodified>
        <D:resourcetype><D:collection/></D:resourcetype>
      </D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
</D:multistatus>"#;

#[tokio::test]
async fn webdav_propfind_parses_mixed_namespaces_and_filters_self() {
    let server = MockServer::start().await;
    Mock::given(method("PROPFIND"))
        .and(path("/dav/Movies/"))
        .and(header("Depth", "1"))
        .and(header(
            "Authorization",
            // base64("alice:s3cret")
            "Basic YWxpY2U6czNjcmV0",
        ))
        .respond_with(
            ResponseTemplate::new(207)
                .insert_header("Content-Type", "application/xml; charset=utf-8")
                .set_body_string(PROPFIND_BODY),
        )
        .mount(&server)
        .await;

    let config = ServerConfig {
        base_url: format!("{}/dav", server.uri()),
        ..webdav_config(&server.uri())
    };
    let driver = WebDavProvider::new(config).expect("webdav provider");

    let page = driver
        .list_dir("/Movies", 1, 100, false, None)
        .await
        .expect("propfind");

    assert_eq!(page.path, "/Movies");
    assert_eq!(
        page.entries.len(),
        2,
        "the self-referencing /Movies/ entry must be filtered out"
    );

    let file = page
        .entries
        .iter()
        .find(|e| e.name == "测试.mkv")
        .expect("percent-decoded Chinese filename");
    assert_eq!(file.path, "/Movies/测试.mkv");
    assert_eq!(file.size, 4096);
    assert_eq!(file.file_type, FileType::Video);
    assert_eq!(file.etag.as_deref(), Some("\"etag-42\""));
    assert_eq!(file.modified_at, 1_714_649_400);

    let sub = page
        .entries
        .iter()
        .find(|e| e.name == "Sub")
        .expect("collection entry");
    assert!(sub.is_dir);
    assert_eq!(sub.file_type, FileType::Directory);
}

#[tokio::test]
async fn webdav_unauthorized_maps_to_auth_error() {
    let server = MockServer::start().await;
    Mock::given(method("PROPFIND"))
        .respond_with(ResponseTemplate::new(401).set_body_string("Unauthorized"))
        .mount(&server)
        .await;

    let err = dav(&server.uri())
        .list_dir("/", 1, 10, false, None)
        .await
        .expect_err("must fail");
    assert!(matches!(err, CoreError::Auth(_)), "got {err:?}");
}

// ---------------------------------------------------------------------------
// 7. WebDAV MKCOL / MOVE / DELETE
// ---------------------------------------------------------------------------

#[tokio::test]
async fn webdav_mkcol_move_delete_send_correct_requests() {
    let server = MockServer::start().await;

    Mock::given(method("MKCOL"))
        .and(path("/NewFolder/"))
        .and(header("Authorization", "Basic YWxpY2U6czNjcmV0"))
        .respond_with(ResponseTemplate::new(201))
        .mount(&server)
        .await;

    Mock::given(method("MOVE"))
        .and(path("/demo.mkv"))
        .and(header(
            "Destination",
            format!("{}/renamed.mkv", server.uri()).as_str(),
        ))
        .and(header("Overwrite", "F"))
        .respond_with(ResponseTemplate::new(201))
        .mount(&server)
        .await;

    Mock::given(method("DELETE"))
        .and(path("/demo.mkv"))
        .respond_with(ResponseTemplate::new(204))
        .mount(&server)
        .await;

    let driver = dav(&server.uri());
    driver.mkdir("/NewFolder").await.expect("mkcol");
    driver
        .rename("/demo.mkv", "renamed.mkv")
        .await
        .expect("move");
    driver
        .delete("/", &["demo.mkv".to_string()])
        .await
        .expect("delete");
}

#[tokio::test]
async fn webdav_url_encodes_path_segments() {
    let config = ServerConfig {
        base_url: "http://127.0.0.1:9/dav".to_string(),
        ..webdav_config("http://127.0.0.1:9")
    };
    let driver = WebDavProvider::new(config).expect("provider");
    assert_eq!(
        driver.url_for("/Movies/测试 demo.mkv"),
        "http://127.0.0.1:9/dav/Movies/%E6%B5%8B%E8%AF%95%20demo.mkv"
    );
    assert_eq!(driver.url_for("/"), "http://127.0.0.1:9/dav");
    assert_eq!(
        driver.url_for("/a-b_c.d~e"),
        "http://127.0.0.1:9/dav/a-b_c.d~e",
        "RFC 3986 unreserved characters must stay literal"
    );
}

// ---------------------------------------------------------------------------
// 8. HTTP 429 + Retry-After
// ---------------------------------------------------------------------------

#[tokio::test]
async fn http_429_maps_to_rate_limited_with_retry_after() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/api/auth/login"))
        .respond_with(
            ResponseTemplate::new(429)
                .insert_header("Retry-After", "5")
                .set_body_string("slow down"),
        )
        .mount(&server)
        .await;

    let err = provider(&server.uri())
        .test_connection()
        .await
        .expect_err("must fail");
    match err {
        CoreError::RateLimited { retry_after_secs } => {
            assert_eq!(retry_after_secs, Some(5));
        }
        other => panic!("expected RateLimited, got {other:?}"),
    }
}

#[tokio::test]
async fn webdav_429_maps_to_rate_limited_with_retry_after() {
    let server = MockServer::start().await;
    Mock::given(method("PROPFIND"))
        .respond_with(
            ResponseTemplate::new(429)
                .insert_header("Retry-After", "5")
                .set_body_string("slow down"),
        )
        .mount(&server)
        .await;

    let err = dav(&server.uri())
        .test_connection()
        .await
        .expect_err("must fail");
    match err {
        CoreError::RateLimited { retry_after_secs } => assert_eq!(retry_after_secs, Some(5)),
        other => panic!("expected RateLimited, got {other:?}"),
    }
}

// ---------------------------------------------------------------------------
// Capabilities & search defaults
// ---------------------------------------------------------------------------

#[tokio::test]
async fn capabilities_match_protocol_features() {
    let openlist: Capabilities = provider("http://127.0.0.1:9").capabilities();
    assert!(openlist.supports_pagination);
    assert!(openlist.supports_server_search);
    assert!(openlist.supports_thumbnails);
    assert!(openlist.supports_direct_link);
    assert!(openlist.supports_offline_dl);

    let webdav = dav("http://127.0.0.1:9").capabilities();
    assert!(!webdav.supports_pagination);
    assert!(!webdav.supports_server_search);
    assert!(!webdav.supports_thumbnails);
    assert!(webdav.supports_direct_link);
    assert!(!webdav.supports_offline_dl);
}

#[tokio::test]
async fn webdav_search_is_unsupported() {
    let err = dav("http://127.0.0.1:9")
        .search("/", "x", 1, 10)
        .await
        .expect_err("must be unsupported");
    assert!(matches!(err, CoreError::Unsupported(_)));
    let ffi = err.to_ffi_error();
    assert_eq!(ffi.code, CoreErrorCode::Unsupported);
    assert_eq!(ffi.message, "server-side search not supported");
}

#[tokio::test]
async fn transfer_task_defaults_are_frb_friendly() {
    let task = TransferTask {
        id: "t".into(),
        server_id: "s".into(),
        direction: TransferDirection::Download,
        remote_path: "/a".into(),
        local_path: "/tmp/a".into(),
        file_name: "a".into(),
        total_bytes: i64::MAX,
        transferred_bytes: 0,
        status: TransferStatus::Pending,
        error_code: None,
        error_message: None,
        etag: None,
        created_at: 0,
        updated_at: 0,
    };
    // i64 (not u64) keeps the Dart binding a plain `int` instead of `BigInt`.
    assert_eq!(task.total_bytes, 9_223_372_036_854_775_807);
}

#[tokio::test]
async fn openlist_singleflight_coalesces_concurrent_401_refreshes() {
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Arc;
    use wiremock::Respond;

    let server = MockServer::start().await;
    let login_calls = Arc::new(AtomicUsize::new(0));
    let login_calls_clone = Arc::clone(&login_calls);

    struct CountingLoginResponder {
        calls: Arc<AtomicUsize>,
    }
    impl Respond for CountingLoginResponder {
        fn respond(&self, _req: &wiremock::Request) -> ResponseTemplate {
            let n = self.calls.fetch_add(1, Ordering::SeqCst) + 1;
            let token = format!("jwt-epoch-{n}");
            // Small delay so concurrent callers actually contend on the singleflight lock.
            ResponseTemplate::new(200)
                .set_delay(std::time::Duration::from_millis(25))
                .set_body_json(serde_json::json!({
                    "code": 200,
                    "message": "success",
                    "data": { "token": token }
                }))
        }
    }

    Mock::given(method("POST"))
        .and(path("/api/auth/login"))
        .respond_with(CountingLoginResponder {
            calls: login_calls_clone,
        })
        .mount(&server)
        .await;

    // First token `jwt-epoch-1` is rejected with 401; refreshed `jwt-epoch-2` succeeds.
    Mock::given(method("POST"))
        .and(path("/api/fs/list"))
        .and(header("authorization", "jwt-epoch-1"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 401,
            "message": "token expired",
            "data": null
        })))
        .mount(&server)
        .await;

    Mock::given(method("POST"))
        .and(path("/api/fs/list"))
        .and(header("authorization", "jwt-epoch-2"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200,
            "message": "success",
            "data": { "content": [], "total": 0 }
        })))
        .mount(&server)
        .await;

    let provider = Arc::new(OpenListProvider::new(openlist_config(&server.uri())).unwrap());

    // Fire 20 concurrent list_dir calls cold:
    // 1) Initial login is coalesced into 1 call -> jwt-epoch-1
    // 2) All 20 hit 401 -> singleflight coalesces refresh into 1 call -> jwt-epoch-2
    // Total login calls MUST be exactly 2 (never 20 or 40!).
    let mut handles = Vec::new();
    for _ in 0..20 {
        let p = Arc::clone(&provider);
        handles.push(tokio::spawn(async move {
            p.list_dir("/", 1, 50, false, None).await
        }));
    }
    for handle in handles {
        let page = handle.await.unwrap().unwrap();
        assert_eq!(page.total, 0);
    }
    assert_eq!(
        login_calls.load(Ordering::SeqCst),
        2,
        "20 concurrent cold+401 requests must coalesce into exactly 1 initial login + 1 refresh login"
    );
}

// ---------------------------------------------------------------------------
// Sprint H1 Hardening Regression Tests
// ---------------------------------------------------------------------------

#[tokio::test]
async fn webdav_weak_etag_streams_without_if_match_and_ignores_404_propstat() {
    let server = MockServer::start().await;

    // Apache/Nextcloud style multistatus where a trailing 404 propstat has empty <D:displayname/>.
    let xml = r#"<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response>
    <D:href>/dav/Videos/</D:href>
    <D:propstat>
      <D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
  <D:response>
    <D:href>/dav/Videos/Movie.mkv</D:href>
    <D:propstat>
      <D:prop>
        <D:displayname>Movie.mkv</D:displayname>
        <D:getcontentlength>8192</D:getcontentlength>
        <D:getetag>W/"weak-etag-123"</D:getetag>
        <D:resourcetype/>
      </D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
    <D:propstat>
      <D:prop>
        <D:displayname/>
        <D:getetag/>
      </D:prop>
      <D:status>HTTP/1.1 404 Not Found</D:status>
    </D:propstat>
  </D:response>
</D:multistatus>"#;

    Mock::given(method("PROPFIND"))
        .and(path("/dav/Videos/"))
        .respond_with(ResponseTemplate::new(207).set_body_string(xml))
        .mount(&server)
        .await;

    Mock::given(method("HEAD"))
        .and(path("/dav/Videos/Movie.mkv"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("Content-Length", "8192")
                .insert_header("Accept-Ranges", "bytes")
                .insert_header("ETag", r#"W/"weak-etag-123""#),
        )
        .mount(&server)
        .await;

    let cfg = ServerConfig {
        base_url: format!("{}/dav", server.uri()),
        ..webdav_config(&server.uri())
    };
    let driver = WebDavProvider::new(cfg).expect("webdav");
    let page = driver
        .list_dir("/Videos", 1, 100, false, None)
        .await
        .expect("list");
    assert_eq!(page.entries.len(), 1);
    assert_eq!(page.entries[0].name, "Movie.mkv");
    assert_eq!(
        page.entries[0].etag.as_deref(),
        Some(r#"W/"weak-etag-123""#)
    );

    // resolve_stream must NEVER inject If-Match (which triggers 412 on weak ETags!).
    let resolved = driver
        .resolve_stream("/Videos/Movie.mkv", None)
        .await
        .expect("resolve");
    assert!(
        !resolved
            .headers
            .iter()
            .any(|h| h.name.eq_ignore_ascii_case("if-match")),
        "WebDAV resolve_stream must not inject If-Match header: {:?}",
        resolved.headers
    );
}

#[tokio::test]
async fn webdav_copy_and_move_send_destination_header() {
    let server = MockServer::start().await;
    let dst_copy = format!("{}/Dst/a.mkv", server.uri());
    let dst_move = format!("{}/Dst/b.mkv", server.uri());

    Mock::given(method("COPY"))
        .and(path("/Src/a.mkv"))
        .and(header("Destination", dst_copy.as_str()))
        .and(header("Overwrite", "F"))
        .respond_with(ResponseTemplate::new(201))
        .mount(&server)
        .await;

    Mock::given(method("MOVE"))
        .and(path("/Src/b.mkv"))
        .and(header("Destination", dst_move.as_str()))
        .and(header("Overwrite", "F"))
        .respond_with(ResponseTemplate::new(204))
        .mount(&server)
        .await;

    let driver = dav(&server.uri());
    driver
        .copy_items("/Src", "/Dst", &["a.mkv".to_string()])
        .await
        .expect("copy_items");
    driver
        .move_items("/Src", "/Dst", &["b.mkv".to_string()])
        .await
        .expect("move_items");
}

#[tokio::test]
async fn openlist_non_json_502_maps_to_upstream_error() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/api/auth/login"))
        .respond_with(
            ResponseTemplate::new(502)
                .insert_header("Content-Type", "text/html")
                .set_body_string("<html><body>502 Bad Gateway (nginx)</body></html>"),
        )
        .mount(&server)
        .await;

    let err = provider(&server.uri())
        .test_connection()
        .await
        .expect_err("must fail with upstream 502");
    match err {
        CoreError::Upstream { status, message } => {
            assert_eq!(status, 502);
            assert!(message.contains("502"), "got {message}");
        }
        other => panic!("expected CoreError::Upstream(502), got {other:?}"),
    }
}

#[tokio::test]
async fn openlist_permissions_and_403_variants_map_accurately() {
    let ro = AccountPermissions::from_openlist_mask(0, 256);
    assert!(ro.is_read_only);
    assert!(!ro.can_write);
    assert!(!ro.can_offline_dl);

    let rw = AccountPermissions::from_openlist_mask(0, 50173);
    assert!(!rw.is_read_only);
    assert!(rw.can_write);
    assert!(rw.can_rename);
    assert!(rw.can_move);
    assert!(rw.can_copy);
    assert!(rw.can_delete);
    assert!(rw.can_offline_dl);

    let admin = AccountPermissions::from_openlist_mask(2, 0);
    assert!(!admin.is_read_only);
    assert!(admin.can_write && admin.can_offline_dl);

    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/api/auth/login"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200, "message": "success", "data": { "token": "tok-1" }
        })))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/fs/copy"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 403, "message": "file [demo.txt] exists", "data": null
        })))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/fs/mkdir"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 403, "message": "permission denied", "data": null
        })))
        .mount(&server)
        .await;

    let driver = provider(&server.uri());
    let conflict = driver
        .copy_items("/", "/dst", &["demo.txt".into()])
        .await
        .expect_err("copy conflict");
    assert!(matches!(conflict, CoreError::Conflict(_)));

    let denied = driver.mkdir("/ro").await.expect_err("mkdir denied");
    assert!(matches!(denied, CoreError::PermissionDenied(_)));
}

#[tokio::test]
async fn openlist_offline_download_lifecycle_and_zero_progress_completion() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/api/auth/login"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200, "message": "success", "data": { "token": "tok-off" }
        })))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/public/offline_download_tools"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200, "message": "success", "data": ["SimpleHttp", "aria2"]
        })))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/fs/add_offline_download"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200, "message": "success", "data": {
                "tasks": [{
                    "id": "tid-1",
                    "name": "download https://example.com/a.bin to (/sandbox)",
                    "state": 0,
                    "status": "pending",
                    "progress": 0.0,
                    "error": "",
                    "total_bytes": -1,
                    "creator": "agent"
                }]
            }
        })))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/task/offline_download/undone"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200, "message": "success", "data": null
        })))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/task/offline_download/done"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200, "message": "success", "data": [{
                "id": "tid-1",
                "name": "download https://example.com/a.bin to (/sandbox)",
                "state": 2,
                "status": "succeeded",
                "progress": 0.0,
                "error": "",
                "total_bytes": -1,
                "creator": "agent"
            }]
        })))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/task/offline_download/delete"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200, "message": "success", "data": null
        })))
        .mount(&server)
        .await;

    let driver = provider(&server.uri());
    let tools = driver.list_offline_download_tools().await.expect("tools");
    assert_eq!(tools, vec!["SimpleHttp", "aria2"]);

    let created = driver
        .add_offline_download(
            "/sandbox",
            &["https://example.com/a.bin".into()],
            "SimpleHttp",
            "delete_on_upload_succeed",
        )
        .await
        .expect("add offline");
    assert_eq!(created.len(), 1);
    assert_eq!(created[0].id, "tid-1");

    let tasks = driver.list_offline_tasks().await.expect("list tasks");
    assert_eq!(tasks.len(), 1);
    assert_eq!(tasks[0].state, 2);
    assert_eq!(tasks[0].progress, 0.0);

    driver
        .delete_offline_task("tid-1")
        .await
        .expect("delete task");
}

#[tokio::test]
async fn webdav_permissions_parses_options_allow_read_only_rw_and_fallback() {
    // 1. Read-only WebDAV (OPTIONS Allow omits PUT/MKCOL/MOVE/COPY/DELETE)
    let ro_server = MockServer::start().await;
    Mock::given(method("OPTIONS"))
        .and(path("/"))
        .respond_with(
            ResponseTemplate::new(200).insert_header("Allow", "OPTIONS, GET, HEAD, PROPFIND"),
        )
        .expect(1)
        .mount(&ro_server)
        .await;

    let ro_dav = WebDavProvider::new(webdav_config(&ro_server.uri())).expect("ro dav");
    let ro_perms = ro_dav.permissions().await.expect("ro perms");
    assert!(ro_perms.is_read_only);
    assert!(!ro_perms.can_write);
    assert!(!ro_perms.can_rename);
    assert!(!ro_perms.can_move);
    assert!(!ro_perms.can_copy);
    assert!(!ro_perms.can_delete);
    assert!(!ro_perms.can_offline_dl);
    // Second call hits in-memory cache (verified by .expect(1)).
    assert_eq!(ro_dav.permissions().await.expect("cached"), ro_perms);

    // 2. Full RW WebDAV
    let rw_server = MockServer::start().await;
    Mock::given(method("OPTIONS"))
        .and(path("/"))
        .respond_with(ResponseTemplate::new(200).insert_header(
            "Allow",
            "OPTIONS, GET, HEAD, PROPFIND, PUT, MKCOL, MOVE, COPY, DELETE",
        ))
        .mount(&rw_server)
        .await;

    let rw_dav = WebDavProvider::new(webdav_config(&rw_server.uri())).expect("rw dav");
    let rw_perms = rw_dav.permissions().await.expect("rw perms");
    assert!(!rw_perms.is_read_only);
    assert!(rw_perms.can_write);
    assert!(rw_perms.can_rename);
    assert!(rw_perms.can_move);
    assert!(rw_perms.can_copy);
    assert!(rw_perms.can_delete);
    assert!(!rw_perms.can_offline_dl);

    // 3. Server without Allow header or rejecting OPTIONS -> safe fallback to full_no_offline
    let fallback_server = MockServer::start().await;
    Mock::given(method("OPTIONS"))
        .and(path("/"))
        .respond_with(ResponseTemplate::new(405))
        .mount(&fallback_server)
        .await;
    let fb_dav = WebDavProvider::new(webdav_config(&fallback_server.uri())).expect("fb dav");
    assert_eq!(
        fb_dav.permissions().await.expect("fb perms"),
        AccountPermissions::full_no_offline()
    );
}

#[tokio::test]
async fn openlist_permissions_does_not_cache_transient_failure() {
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Arc;
    use wiremock::Respond;

    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/api/auth/login"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200, "message": "success", "data": { "token": "jwt-ok" }
        })))
        .mount(&server)
        .await;

    struct FlakyMe {
        calls: Arc<AtomicUsize>,
    }
    impl Respond for FlakyMe {
        fn respond(&self, _req: &wiremock::Request) -> ResponseTemplate {
            let n = self.calls.fetch_add(1, Ordering::SeqCst);
            if n == 0 {
                // First call simulates transient 502 error before secret/network settles.
                ResponseTemplate::new(502)
            } else {
                ResponseTemplate::new(200).set_body_json(serde_json::json!({
                    "code": 200,
                    "message": "success",
                    "data": { "username": "admin", "role": 2, "permission": 0 }
                }))
            }
        }
    }

    let calls = Arc::new(AtomicUsize::new(0));
    Mock::given(method("GET"))
        .and(path("/api/me"))
        .respond_with(FlakyMe {
            calls: Arc::clone(&calls),
        })
        .mount(&server)
        .await;

    let driver = OpenListProvider::new(openlist_config(&server.uri())).expect("ol");
    // First attempt fails -> fails closed (read-only) without permanently caching it.
    let first = driver.permissions().await.expect("first");
    assert!(first.is_read_only);
    assert!(!first.can_write);
    // Second attempt retries /api/me -> converges to real admin permissions & caches them.
    let second = driver.permissions().await.expect("second");
    assert!(!second.is_read_only);
    assert!(second.can_write);
    assert!(second.can_delete);
    // Third call hits cache (total /api/me calls == 2).
    let third = driver.permissions().await.expect("third");
    assert_eq!(third, second);
    assert_eq!(calls.load(Ordering::SeqCst), 2);
}

#[tokio::test]
async fn openlist_500_object_not_found_maps_to_not_found() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/api/auth/login"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200, "message": "success", "data": { "token": "jwt-ok" }
        })))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/fs/list"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 500,
            "message": "failed get objs: failed get dir: failed to get obj: object not found",
            "data": null
        })))
        .mount(&server)
        .await;

    let driver = OpenListProvider::new(openlist_config(&server.uri())).expect("ol");
    let err = driver
        .list_dir("/stale/cross-site/path", 1, 200, false, None)
        .await
        .expect_err("must map 500 object not found to NotFound");
    assert!(
        matches!(err, CoreError::NotFound(_)),
        "expected CoreError::NotFound, got {err:?}"
    );
}

#[tokio::test]
async fn webdav_stat_returns_self_entry_with_depth_zero() {
    let server = MockServer::start().await;
    let xml = r#"<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/Movies/Demo.mkv</d:href>
    <d:propstat>
      <d:prop>
        <d:getcontentlength>4096</d:getcontentlength>
        <d:getlastmodified>Thu, 02 May 2024 11:30:00 GMT</d:getlastmodified>
        <d:getetag>"etag-stat-1"</d:getetag>
      </d:prop>
      <d:status>HTTP/1.1 200 OK</d:status>
    </d:propstat>
  </d:response>
</d:multistatus>"#;

    Mock::given(method("PROPFIND"))
        .and(path("/Movies/Demo.mkv"))
        .and(header("Depth", "0"))
        .respond_with(ResponseTemplate::new(207).set_body_string(xml))
        .mount(&server)
        .await;

    let entry = dav(&server.uri())
        .stat("/Movies/Demo.mkv", None)
        .await
        .expect("Depth: 0 PROPFIND must return the target entry itself");

    assert_eq!(entry.name, "Demo.mkv");
    assert_eq!(entry.path, "/Movies/Demo.mkv");
    assert!(!entry.is_dir);
    assert_eq!(entry.size, 4096);
    assert_eq!(entry.file_type, FileType::Video);
    assert_eq!(entry.etag.as_deref(), Some("\"etag-stat-1\""));
}

#[tokio::test]
async fn webdav_batch_delete_and_move_execute_all_items() {
    let server = MockServer::start().await;
    Mock::given(method("DELETE"))
        .respond_with(ResponseTemplate::new(204))
        .expect(5)
        .mount(&server)
        .await;
    Mock::given(method("MOVE"))
        .respond_with(ResponseTemplate::new(201))
        .expect(4)
        .mount(&server)
        .await;

    let d = dav(&server.uri());
    d.delete(
        "/a",
        &[
            "1.txt".into(),
            "2.txt".into(),
            "3.txt".into(),
            "4.txt".into(),
            "5.txt".into(),
        ],
    )
    .await
    .expect("batch delete");
    d.move_items(
        "/a",
        "/b",
        &[
            "m1.mkv".into(),
            "m2.mkv".into(),
            "m3.mkv".into(),
            "m4.mkv".into(),
        ],
    )
    .await
    .expect("batch move");
}

#[tokio::test]
async fn webdav_go_static_allow_keeps_write_enabled_and_403_maps_to_permission_denied() {
    let server = MockServer::start().await;
    // Go golang.org/x/net/webdav (OpenList /dav) static OPTIONS Allow omits PUT/MKCOL.
    Mock::given(method("OPTIONS"))
        .respond_with(ResponseTemplate::new(200).insert_header(
            "Allow",
            "OPTIONS, LOCK, DELETE, PROPPATCH, COPY, MOVE, UNLOCK, PROPFIND",
        ))
        .mount(&server)
        .await;
    Mock::given(method("MKCOL"))
        .respond_with(ResponseTemplate::new(403).set_body_string("Forbidden"))
        .mount(&server)
        .await;

    let d = dav(&server.uri());
    let perms = d.permissions().await.expect("permissions");
    assert!(
        perms.can_write,
        "Go x/net/webdav static Allow must not disable can_write"
    );
    assert!(!perms.is_read_only);

    let err = d.mkdir("/denied").await.expect_err("403 must fail");
    assert!(
        matches!(err, CoreError::PermissionDenied(_)),
        "WebDAV 403 should map to PermissionDenied, got {err:?}"
    );

    // Pure read-only Allow header still resolves to read_only().
    let ro = AccountPermissions::from_webdav_allow("OPTIONS, GET, HEAD, PROPFIND").unwrap();
    assert!(ro.is_read_only && !ro.can_write && !ro.can_delete);
}

#[tokio::test]
async fn openlist_search_strips_server_account_base_path_so_hits_resolve() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/api/auth/login"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200,
            "message": "success",
            "data": { "token": "scoped-jwt" }
        })))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/me"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200,
            "message": "success",
            "data": {
                "role": 0,
                "permission": 256,
                "base_path": "/share"
            }
        })))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/fs/search"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200,
            "message": "success",
            "data": {
                "content": [
                    { "parent": "/share/Movies/1917", "name": "1917.mkv", "is_dir": false, "size": 1024 },
                    { "parent": "/share", "name": "root.txt", "is_dir": false, "size": 12 },
                    { "parent": "/share2/Other", "name": "keep.txt", "is_dir": false, "size": 5 }
                ],
                "total": 3
            }
        })))
        .mount(&server)
        .await;

    let p = provider(&server.uri());
    let page = p.search("/", "1917", 1, 50).await.expect("search");
    assert_eq!(page.entries.len(), 3);
    assert_eq!(page.entries[0].path, "/Movies/1917/1917.mkv");
    assert_eq!(page.entries[1].path, "/root.txt");
    // Boundary safety: `/share2` must NOT be corrupted by `/share` prefix.
    assert_eq!(page.entries[2].path, "/share2/Other/keep.txt");
}

#[tokio::test]
async fn webdav_honors_root_path_unescapes_xml_and_preserves_hash_in_href() {
    let server = MockServer::start().await;
    let xml = r#"<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response>
    <D:href>/dav/sub/</D:href>
    <D:propstat>
      <D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
  <D:response>
    <D:href>/dav/sub/Fast%20%26%20Furious%20%231.mkv</D:href>
    <D:propstat>
      <D:prop>
        <D:displayname>Fast &amp; Furious #1.mkv</D:displayname>
        <D:getcontentlength>4096</D:getcontentlength>
      </D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
</D:multistatus>"#;

    Mock::given(method("PROPFIND"))
        .and(path("/dav/sub/"))
        .respond_with(ResponseTemplate::new(207).set_body_string(xml))
        .mount(&server)
        .await;

    let mut cfg = webdav_config(&format!("{}/dav", server.uri()));
    cfg.root_path = "/sub".to_string();
    let p = WebDavProvider::new(cfg).expect("webdav with root_path");
    let page = p.list_dir("/", 1, 50, false, None).await.expect("list_dir");
    assert_eq!(page.entries.len(), 1);
    assert_eq!(page.entries[0].name, "Fast & Furious #1.mkv");
    assert_eq!(page.entries[0].path, "/Fast & Furious #1.mkv");
}

#[tokio::test]
async fn webdav_delete_retries_trailing_slash_and_clears_non_empty_collection() {
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::Arc;
    use wiremock::Respond;

    // Case 1: Strict WebDAV rejects DELETE /folder with 500, succeeds on DELETE /folder/
    let server1 = MockServer::start().await;
    Mock::given(method("DELETE"))
        .and(path("/folder"))
        .respond_with(ResponseTemplate::new(500))
        .mount(&server1)
        .await;
    Mock::given(method("DELETE"))
        .and(path("/folder/"))
        .respond_with(ResponseTemplate::new(204))
        .expect(1)
        .mount(&server1)
        .await;
    let p1 = WebDavProvider::new(webdav_config(&server1.uri())).expect("dav1");
    p1.delete("/", &["folder".to_string()])
        .await
        .expect("trailing slash retry succeeds");

    // Case 2: Non-empty collection rejects DELETE until child file is removed
    let server2 = MockServer::start().await;
    let child_deleted = Arc::new(AtomicBool::new(false));
    let child_flag_for_dir = Arc::clone(&child_deleted);
    let child_flag_for_file = Arc::clone(&child_deleted);

    struct DirDeleteResponder(Arc<AtomicBool>);
    impl Respond for DirDeleteResponder {
        fn respond(&self, _req: &wiremock::Request) -> ResponseTemplate {
            if self.0.load(Ordering::SeqCst) {
                ResponseTemplate::new(204)
            } else {
                ResponseTemplate::new(500)
            }
        }
    }
    struct ChildDeleteResponder(Arc<AtomicBool>);
    impl Respond for ChildDeleteResponder {
        fn respond(&self, _req: &wiremock::Request) -> ResponseTemplate {
            self.0.store(true, Ordering::SeqCst);
            ResponseTemplate::new(204)
        }
    }

    Mock::given(method("DELETE"))
        .and(path("/nonempty"))
        .respond_with(DirDeleteResponder(Arc::clone(&child_flag_for_dir)))
        .mount(&server2)
        .await;
    Mock::given(method("DELETE"))
        .and(path("/nonempty/"))
        .respond_with(DirDeleteResponder(child_flag_for_dir))
        .mount(&server2)
        .await;
    Mock::given(method("DELETE"))
        .and(path("/nonempty/a.txt"))
        .respond_with(ChildDeleteResponder(child_flag_for_file))
        .expect(1)
        .mount(&server2)
        .await;
    Mock::given(method("PROPFIND"))
        .and(path("/nonempty"))
        .respond_with(ResponseTemplate::new(207).set_body_string(
            r#"<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response>
    <D:href>/nonempty/</D:href>
    <D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>
  </D:response>
  <D:response>
    <D:href>/nonempty/a.txt</D:href>
    <D:propstat><D:prop><D:getcontentlength>12</D:getcontentlength></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>
  </D:response>
</D:multistatus>"#,
        ))
        .mount(&server2)
        .await;
    Mock::given(method("PROPFIND"))
        .and(path("/nonempty/"))
        .respond_with(ResponseTemplate::new(207).set_body_string(
            r#"<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response>
    <D:href>/nonempty/</D:href>
    <D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>
  </D:response>
  <D:response>
    <D:href>/nonempty/a.txt</D:href>
    <D:propstat><D:prop><D:getcontentlength>12</D:getcontentlength></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>
  </D:response>
</D:multistatus>"#,
        ))
        .mount(&server2)
        .await;

    let p2 = WebDavProvider::new(webdav_config(&server2.uri())).expect("dav2");
    p2.delete("/", &["nonempty".to_string()])
        .await
        .expect("non-empty dir cleaned recursively");
    assert!(child_deleted.load(Ordering::SeqCst));
}

#[tokio::test]
async fn webdav_conflict_412_and_resolved_overwrite_and_rename() {
    let server = MockServer::start().await;
    let dst_same = format!("{}/Dst/a.mkv", server.uri());
    let dst_renamed = format!("{}/Dst/a%20%281%29.mkv", server.uri());

    // 1. Overwrite: F -> 412 Precondition Failed maps to CoreError::Conflict.
    Mock::given(method("COPY"))
        .and(path("/Src/a.mkv"))
        .and(header("Destination", dst_same.as_str()))
        .and(header("Overwrite", "F"))
        .respond_with(ResponseTemplate::new(412))
        .mount(&server)
        .await;

    // 2. Overwrite: T -> 204 replaces existing target.
    Mock::given(method("COPY"))
        .and(path("/Src/a.mkv"))
        .and(header("Destination", dst_same.as_str()))
        .and(header("Overwrite", "T"))
        .respond_with(ResponseTemplate::new(204))
        .mount(&server)
        .await;

    // 3. Keep Both rename sends renamed Destination with Overwrite: F.
    Mock::given(method("MOVE"))
        .and(path("/Src/a.mkv"))
        .and(header("Destination", dst_renamed.as_str()))
        .and(header("Overwrite", "F"))
        .respond_with(ResponseTemplate::new(201))
        .mount(&server)
        .await;

    let driver = dav(&server.uri());
    let conflict = driver
        .copy_item_resolved("/Src", "/Dst", "a.mkv", "a.mkv", false)
        .await
        .expect_err("412 must map to Conflict");
    assert!(matches!(conflict, CoreError::Conflict(_)));

    driver
        .copy_item_resolved("/Src", "/Dst", "a.mkv", "a.mkv", true)
        .await
        .expect("overwrite T succeeds");

    driver
        .move_item_resolved("/Src", "/Dst", "a.mkv", "a (1).mkv", false)
        .await
        .expect("renamed move succeeds");
}

#[tokio::test]
async fn openlist_2fa_402_short_circuits_retries_then_succeeds_with_otp_and_reuses_persisted_jwt() {
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Arc;
    use wiremock::Respond;

    struct TwoFactorLoginResponder {
        attempts_without_otp: Arc<AtomicUsize>,
    }

    impl Respond for TwoFactorLoginResponder {
        fn respond(&self, req: &wiremock::Request) -> ResponseTemplate {
            let body: serde_json::Value =
                serde_json::from_slice(&req.body).unwrap_or(serde_json::Value::Null);
            let otp = body.get("otp_code").and_then(|v| v.as_str()).unwrap_or("");
            if otp == "654321" {
                ResponseTemplate::new(200).set_body_json(serde_json::json!({
                    "code": 200,
                    "message": "success",
                    "data": { "token": "jwt-2fa-ok" }
                }))
            } else {
                if otp.is_empty() {
                    self.attempts_without_otp.fetch_add(1, Ordering::SeqCst);
                }
                ResponseTemplate::new(200).set_body_json(serde_json::json!({
                    "code": 402,
                    "message": "invalid 2fa code",
                    "data": null
                }))
            }
        }
    }

    let server = MockServer::start().await;
    let attempts_without_otp = Arc::new(AtomicUsize::new(0));
    Mock::given(method("POST"))
        .and(path("/api/auth/login"))
        .respond_with(TwoFactorLoginResponder {
            attempts_without_otp: Arc::clone(&attempts_without_otp),
        })
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/fs/list"))
        .and(header("Authorization", "jwt-2fa-ok"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200,
            "message": "success",
            "data": { "content": [], "total": 0 }
        })))
        .mount(&server)
        .await;

    let driver = provider(&server.uri());
    // 1. First call receives code 402 -> TwoFactorRequired.
    let err1 = driver
        .list_dir("/", 1, 50, false, None)
        .await
        .expect_err("must require 2FA");
    assert!(matches!(err1, CoreError::TwoFactorRequired(_)));

    // 2. Subsequent background/concurrent calls MUST short-circuit without spamming `/api/auth/login`!
    let err2 = driver
        .list_dir("/", 1, 50, false, None)
        .await
        .expect_err("must short-circuit 2FA");
    assert!(matches!(err2, CoreError::TwoFactorRequired(_)));
    assert!(driver.storage_space("/").await.unwrap().is_none());
    assert_eq!(
        attempts_without_otp.load(Ordering::SeqCst),
        1,
        "anti-lockout guard must prevent repeated unauthenticated login attempts after 402"
    );

    // 3. Submitting explicit 6-digit OTP unlocks session and issues JWT.
    let token = driver
        .authenticate_with_otp("654321")
        .await
        .expect("OTP login succeeds");
    assert_eq!(token, "jwt-2fa-ok");
    let page = driver
        .list_dir("/", 1, 50, false, None)
        .await
        .expect("list_dir succeeds with 2FA JWT");
    assert_eq!(page.total, 0);

    // 4. Cold-starting a fresh provider with persisted Keychain JWT makes ZERO login requests.
    let resumed = OpenListProvider::with_client_and_auth(
        openlist_config(&server.uri()),
        reqwest::Client::new(),
        Some("jwt-2fa-ok".to_string()),
        None,
    )
    .expect("resumed provider");
    resumed
        .list_dir("/", 1, 50, false, None)
        .await
        .expect("resumed provider uses persisted JWT directly");
    assert_eq!(attempts_without_otp.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn openlist_auto_totp_secret_authenticates_seamlessly() {
    use wiremock::Respond;

    const SECRET: &str = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ";
    struct AutoTotpResponder;
    impl Respond for AutoTotpResponder {
        fn respond(&self, req: &wiremock::Request) -> ResponseTemplate {
            let body: serde_json::Value =
                serde_json::from_slice(&req.body).unwrap_or(serde_json::Value::Null);
            let otp = body.get("otp_code").and_then(|v| v.as_str()).unwrap_or("");
            let expected = rust_lib_orbis::crypto::generate_current_totp_code(SECRET).unwrap();
            if otp == expected {
                ResponseTemplate::new(200).set_body_json(serde_json::json!({
                    "code": 200,
                    "message": "success",
                    "data": { "token": "jwt-auto-totp" }
                }))
            } else {
                ResponseTemplate::new(200).set_body_json(serde_json::json!({
                    "code": 402,
                    "message": "invalid 2fa code",
                    "data": null
                }))
            }
        }
    }

    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/api/auth/login"))
        .respond_with(AutoTotpResponder)
        .mount(&server)
        .await;
    let driver = OpenListProvider::with_client_and_auth(
        openlist_config(&server.uri()),
        reqwest::Client::new(),
        None,
        Some(SECRET.to_string()),
    )
    .expect("provider with TOTP");
    driver
        .test_connection()
        .await
        .expect("auto-TOTP login succeeds");
    assert_eq!(
        driver.current_auth_token().await.as_deref(),
        Some("jwt-auto-totp")
    );
}

#[tokio::test]
async fn openlist_and_webdav_storage_space_parse_and_deduplicate_correctly() {
    // 1. OpenList multi-mount root aggregation with duplicate partition dedup.
    let ol_server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/api/auth/login"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200, "message": "success", "data": { "token": "jwt-space" }
        })))
        .mount(&ol_server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/fs/get"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200,
            "message": "success",
            "data": { "name": "", "is_dir": true, "size": 0 }
        })))
        .mount(&ol_server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/fs/list"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200,
            "message": "success",
            "data": {
                "content": [
                    {
                        "name": "Movies",
                        "is_dir": true,
                        "mount_details": { "total_space": 1000, "used_space": 400, "free_space": 600 }
                    },
                    {
                        "name": "Music_SameDisk",
                        "is_dir": true,
                        "mount_details": { "total_space": 1000, "used_space": 400, "free_space": 600 }
                    },
                    {
                        "name": "OneDrive",
                        "is_dir": true,
                        "mount_details": { "total_space": 5000, "used_space": 1000, "free_space": 4000 }
                    },
                    {
                        "name": "NoQuota",
                        "is_dir": true
                    }
                ],
                "total": 4
            }
        })))
        .mount(&ol_server)
        .await;

    let ol = provider(&ol_server.uri());
    let ol_space = ol
        .storage_space("/")
        .await
        .expect("ol space")
        .expect("aggregated space");
    assert_eq!(ol_space.total_bytes, 6000);
    assert_eq!(ol_space.used_bytes, 1400);
    assert_eq!(ol_space.free_bytes, 4600);
    assert!(ol_space.is_aggregated);
    assert_eq!(ol_space.mount_count, 2);

    // 2. WebDAV RFC 4331 quota parsing.
    let dav_server = MockServer::start().await;
    Mock::given(method("PROPFIND"))
        .and(header("Depth", "0"))
        .respond_with(ResponseTemplate::new(207).set_body_string(
            r#"<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response>
    <D:href>/</D:href>
    <D:propstat>
      <D:prop>
        <D:quota-available-bytes>7500</D:quota-available-bytes>
        <D:quota-used-bytes>2500</D:quota-used-bytes>
      </D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
</D:multistatus>"#,
        ))
        .mount(&dav_server)
        .await;

    let dav_space = dav(&dav_server.uri())
        .storage_space("/")
        .await
        .expect("dav space")
        .expect("quota present");
    assert_eq!(dav_space.total_bytes, 10_000);
    assert_eq!(dav_space.used_bytes, 2500);
    assert_eq!(dav_space.free_bytes, 7500);
    assert!(!dav_space.is_aggregated);
    assert_eq!(dav_space.mount_count, 1);
}

/// Live end-to-end verification against a real OpenList v4 server with 2FA enabled
/// and mounted Local storages. Env-gated & ignored by default so CI stays offline:
///
/// ```bash
/// ORBIS_LIVE_OPENLIST_URL=http://127.0.0.1:15244 \
/// ORBIS_LIVE_OPENLIST_USER=admin \
/// ORBIS_LIVE_OPENLIST_PASS=... \
/// ORBIS_LIVE_OPENLIST_TOTP_SECRET=... \
/// cargo test --test storage_tests openlist_live_server_2fa_and_space_e2e -- --ignored --nocapture
/// ```
#[tokio::test]
#[ignore = "requires live local OpenList server configured via ORBIS_LIVE_OPENLIST_* env vars"]
async fn openlist_live_server_2fa_and_space_e2e() {
    use rust_lib_orbis::api::core_api;
    use rust_lib_orbis::crypto::generate_current_totp_code;
    use rust_lib_orbis::models::ServerType;
    use tempfile::tempdir;

    let base_url = std::env::var("ORBIS_LIVE_OPENLIST_URL").expect("ORBIS_LIVE_OPENLIST_URL");
    let username = std::env::var("ORBIS_LIVE_OPENLIST_USER").unwrap_or_else(|_| "admin".into());
    let password = std::env::var("ORBIS_LIVE_OPENLIST_PASS").expect("ORBIS_LIVE_OPENLIST_PASS");
    let totp_secret =
        std::env::var("ORBIS_LIVE_OPENLIST_TOTP_SECRET").expect("ORBIS_LIVE_OPENLIST_TOTP_SECRET");

    let live_cfg = || ServerConfig {
        id: "srv-live-openlist".to_string(),
        name: "Live OpenList E2E".to_string(),
        server_type: ServerType::OpenList,
        base_url: base_url.clone(),
        username: username.clone(),
        password: password.clone(),
        root_path: "/".to_string(),
        allow_insecure_tls: false,
        max_concurrency: 4,
        created_at: 0,
        updated_at: 0,
    };

    // 1. Direct provider: 6 repeated calls without OTP -> ALL fail with TwoFactorRequired,
    //    and attempts 2..6 short-circuit in Rust RAM so OpenList LoginCache NEVER locks our IP.
    let p_manual = OpenListProvider::new(live_cfg()).expect("provider");
    for attempt in 1..=6 {
        let err = p_manual
            .list_dir("/", 1, 20, true, None)
            .await
            .expect_err("2FA-enabled account without OTP must fail");
        assert!(
            matches!(err, CoreError::TwoFactorRequired(_)),
            "attempt {attempt}: expected TwoFactorRequired, got {err:?}"
        );
    }

    // 2. Now authenticate with real 6-digit TOTP -> must succeed immediately (proving anti-lockout!).
    let live_code = generate_current_totp_code(&totp_secret).expect("totp generation");
    let real_jwt = p_manual
        .authenticate_with_otp(&live_code)
        .await
        .expect("real 6-digit OTP must authenticate cleanly without IP lockout");
    assert!(
        real_jwt.len() > 20,
        "expected non-trivial JWT from OpenList"
    );

    let root_page = p_manual
        .list_dir("/", 1, 50, true, None)
        .await
        .expect("root listing after 2FA");
    assert!(
        root_page.entries.iter().any(|e| e.name == "local_disk"),
        "expected /local_disk mount in live OpenList root: {:?}",
        root_page.entries
    );
    let disk_page = p_manual
        .list_dir("/local_disk", 1, 50, true, None)
        .await
        .expect("/local_disk listing");
    assert!(
        disk_page.entries.iter().any(|e| e.name == "hello.txt"),
        "expected hello.txt inside /local_disk"
    );

    // 3. Real OpenList mount_details storage space + multi-mount deduplication!
    let root_space = p_manual
        .storage_space("/")
        .await
        .expect("root storage_space call")
        .expect("expected mount_details space when hide_storage_details=false");
    let disk_space = p_manual
        .storage_space("/local_disk")
        .await
        .expect("/local_disk storage_space call")
        .expect("expected single-mount space");
    assert!(root_space.total_bytes > 0 && root_space.free_bytes > 0);
    assert_eq!(
        root_space.total_bytes, disk_space.total_bytes,
        "duplicate mounts on same host disk must deduplicate instead of doubling total_bytes"
    );
    assert_eq!(root_space.mount_count, 1);

    // 4. Cold restart simulation with persisted OS Keychain JWT -> zero 2FA prompt!
    let p_restarted = OpenListProvider::with_client_and_auth(
        live_cfg(),
        reqwest::Client::new(),
        Some(real_jwt.clone()),
        None,
    )
    .expect("restarted provider");
    let perms = p_restarted
        .permissions()
        .await
        .expect("permissions using persisted JWT");
    assert!(perms.can_write && !perms.is_read_only);
    let disk_page_2 = p_restarted
        .list_dir("/local_disk", 1, 50, true, None)
        .await
        .expect("listing with persisted JWT must skip 2FA");
    assert!(disk_page_2.entries.iter().any(|e| e.name == "hello.txt"));

    // 4b. Expired/invalidated JWT on a 2FA account -> 401 triggers refresh -> 402 maps to
    //     TwoFactorRequired and short-circuits subsequent calls without IP lockout, then recovers.
    let stale_jwt = "invalid-expired-session-token";
    let p_expired = OpenListProvider::with_client_and_auth(
        live_cfg(),
        reqwest::Client::new(),
        Some(stale_jwt.to_string()),
        None,
    )
    .expect("expired provider");
    let expired_err = p_expired
        .list_dir("/local_disk", 1, 50, true, None)
        .await
        .expect_err("stale JWT on 2FA account must require 2FA");
    assert!(
        matches!(expired_err, CoreError::TwoFactorRequired(_)),
        "expected TwoFactorRequired on stale JWT, got: {expired_err:?}"
    );
    let recovered_jwt = p_expired
        .authenticate_with_otp(&generate_current_totp_code(&totp_secret).expect("totp"))
        .await
        .expect("recovering from stale JWT with fresh 6-digit OTP");
    assert!(recovered_jwt.len() > 20);
    let recovered_page = p_expired
        .list_dir("/local_disk", 1, 50, true, None)
        .await
        .expect("listing after stale JWT recovery");
    assert!(recovered_page.entries.iter().any(|e| e.name == "hello.txt"));

    // 5. Optional auto-TOTP secret via otpauth:// URI -> zero-prompt fresh authentication!
    let otpauth_uri =
        format!("otpauth://totp/OpenList:{username}?secret={totp_secret}&issuer=OpenList");
    let p_auto_totp = OpenListProvider::with_client_and_auth(
        live_cfg(),
        reqwest::Client::new(),
        None,
        Some(otpauth_uri.clone()),
    )
    .expect("auto-totp provider");
    let disk_page_3 = p_auto_totp
        .list_dir("/local_disk", 1, 50, true, None)
        .await
        .expect("auto-TOTP must authenticate silently");
    assert!(disk_page_3.entries.iter().any(|e| e.name == "hello.txt"));
    assert!(p_auto_totp.current_auth_token().await.is_some());

    // 6. Full CoreApi FFI surface test (init_core -> test_server_connection_with_otp -> upsert ->
    //    submit_server_2fa -> get_storage_space -> set_server_auth_token -> list_directory).
    let tmp = tempdir().expect("tmp core dir");
    core_api::init_core(tmp.path().to_string_lossy().to_string())
        .await
        .expect("init_core");

    // 6a. test_server_connection_with_otp without OTP -> TwoFactorRequired
    let err_no_otp = core_api::test_server_connection_with_otp(live_cfg(), None, None)
        .await
        .expect_err("test_server_connection_with_otp without OTP must require 2FA");
    assert_eq!(
        err_no_otp.code,
        CoreErrorCode::TwoFactorRequired,
        "expected TwoFactorRequired, got: {err_no_otp:?}"
    );

    // 6b. test_server_connection_with_otp with real OTP -> returns capabilities + JWT!
    let fresh_code = generate_current_totp_code(&totp_secret).expect("fresh totp");
    let conn_res = core_api::test_server_connection_with_otp(live_cfg(), Some(fresh_code), None)
        .await
        .expect("test_server_connection_with_otp with real OTP");
    assert!(conn_res.capabilities.supports_thumbnails);
    let verified_jwt = conn_res
        .auth_token
        .expect("verified JWT must be returned for reuse on Save");
    assert!(verified_jwt.len() > 20);

    // 6c. Save scrubbed metadata + hydrate secret & JWT -> list_directory & get_storage_space succeed!
    let mut scrubbed = live_cfg();
    scrubbed.password.clear();
    let stored = core_api::upsert_server(scrubbed)
        .await
        .expect("upsert_server");
    core_api::set_server_secret(stored.id.clone(), password.clone())
        .await
        .expect("set_server_secret");
    core_api::set_server_auth_token(stored.id.clone(), verified_jwt)
        .await
        .expect("set_server_auth_token");

    let ffi_page =
        core_api::list_directory(stored.id.clone(), "/local_disk".into(), 1, 50, true, None)
            .await
            .expect("FFI list_directory with verified JWT");
    assert!(ffi_page.entries.iter().any(|e| e.name == "hello.txt"));

    let ffi_space = core_api::get_storage_space(stored.id.clone(), Some("/".into()))
        .await
        .expect("FFI get_storage_space")
        .expect("FFI space info present");
    assert_eq!(ffi_space.total_bytes, root_space.total_bytes);

    // 6d. Clear JWT -> FFI list_directory fails with [TWO_FACTOR_REQUIRED] -> submit_server_2fa recovers!
    core_api::set_server_auth_token(stored.id.clone(), String::new())
        .await
        .expect("clear jwt");
    let ffi_2fa_err =
        core_api::list_directory(stored.id.clone(), "/local_disk".into(), 1, 50, true, None)
            .await
            .expect_err("cleared JWT must require 2FA");
    assert_eq!(
        ffi_2fa_err.code,
        CoreErrorCode::TwoFactorRequired,
        "expected TwoFactorRequired, got: {ffi_2fa_err:?}"
    );
    let runtime_code = generate_current_totp_code(&totp_secret).expect("runtime totp");
    let runtime_jwt = core_api::submit_server_2fa(stored.id.clone(), runtime_code)
        .await
        .expect("submit_server_2fa");
    assert!(runtime_jwt.len() > 20);
    let ffi_recovered =
        core_api::list_directory(stored.id.clone(), "/local_disk".into(), 1, 50, true, None)
            .await
            .expect("list_directory after submit_server_2fa");
    assert!(ffi_recovered.entries.iter().any(|e| e.name == "hello.txt"));

    // 7. Live OpenList WebDAV (/dav/) sanity check (listing works, unsupported quota returns None).
    let dav_cfg = ServerConfig {
        id: "srv-live-dav".to_string(),
        name: "Live OpenList DAV".to_string(),
        server_type: ServerType::WebDav,
        base_url: format!("{base_url}/dav"),
        username,
        password,
        root_path: "/".to_string(),
        allow_insecure_tls: false,
        max_concurrency: 4,
        created_at: 0,
        updated_at: 0,
    };
    let dav_driver = WebDavProvider::new(dav_cfg).expect("webdav driver");
    let dav_root = dav_driver
        .list_dir("/", 1, 50, true, None)
        .await
        .expect("live OpenList WebDAV root listing");
    assert!(dav_root.entries.iter().any(|e| e.name == "local_disk"));
    let dav_quota = dav_driver
        .storage_space("/")
        .await
        .expect("WebDAV storage_space must not error on 404 quota");
    assert!(dav_quota.is_none());

    println!(
        "LIVE OPENLIST v4.2.10 E2E PASSED! root_space={}/{} GB (deduped mounts={})",
        root_space.used_bytes / (1024 * 1024 * 1024),
        root_space.total_bytes / (1024 * 1024 * 1024),
        root_space.mount_count,
    );
}

#[tokio::test]
async fn openlist_copy_overwrite_preserves_destination_if_copy_fails() {
    let server = MockServer::start().await;
    mount_login(&server).await;

    Mock::given(method("POST"))
        .and(path("/api/fs/mkdir"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 200, "message": "ok", "data": null
        })))
        .mount(&server)
        .await;

    // Staging copy fails (e.g., quota exceeded / 500).
    Mock::given(method("POST"))
        .and(path("/api/fs/copy"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 500, "message": "upstream copy failed", "data": null
        })))
        .mount(&server)
        .await;

    // Staging list returns empty so cleanup removes ONLY the empty staging dir.
    Mock::given(method("POST"))
        .and(path("/api/fs/list"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 200, "message": "ok", "data": { "content": [], "total": 0 }
        })))
        .mount(&server)
        .await;

    // Destination file MUST NEVER be deleted when staging copy fails!
    Mock::given(method("POST"))
        .and(path("/api/fs/remove"))
        .and(body_partial_json(json!({ "names": ["existing.mkv"] })))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 200, "message": "ok", "data": null
        })))
        .expect(0)
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/fs/remove"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "code": 200, "message": "ok", "data": null
        })))
        .mount(&server)
        .await;

    let driver = provider(&server.uri());
    let err = driver
        .copy_item_resolved("/Src", "/Dst", "existing.mkv", "existing.mkv", true)
        .await
        .expect_err("failed staging copy must return Err without deleting destination");
    assert!(
        err.to_string().contains("upstream copy failed"),
        "got {err}"
    );
}

#[tokio::test]
async fn openlist_and_webdav_reject_invalid_entry_names_and_webdav_filters_403_propstat() {
    let ol = provider("http://127.0.0.1:9");
    assert!(ol.rename("/a/file.txt", "../escape").await.is_err());
    assert!(ol.delete("/a", &["sub/file".into()]).await.is_err());
    assert!(ol.copy_items("/a", "/b", &["..".into()]).await.is_err());

    let wd = dav("http://127.0.0.1:9");
    assert!(wd.rename("/a/file.txt", "bad\\name").await.is_err());
    assert!(wd.delete("/a", &[".".into()]).await.is_err());

    // WebDAV XML parser must ignore properties inside non-200 propstat (e.g., 403/404).
    let server = MockServer::start().await;
    let xml = r#"<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response>
    <D:href>/Files/</D:href>
    <D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>
  </D:response>
  <D:response>
    <D:href>/Files/report.pdf</D:href>
    <D:propstat>
      <D:prop><D:getcontentlength>2048</D:getcontentlength></D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
    <D:propstat>
      <D:prop><D:getcontentlength>999999999</D:getcontentlength><D:resourcetype><D:collection/></D:resourcetype></D:prop>
      <D:status>HTTP/1.1 403 Forbidden</D:status>
    </D:propstat>
  </D:response>
</D:multistatus>"#;
    Mock::given(method("PROPFIND"))
        .and(path("/Files/"))
        .respond_with(ResponseTemplate::new(207).set_body_string(xml))
        .mount(&server)
        .await;

    let page = dav(&server.uri())
        .list_dir("/Files", 1, 50, true, None)
        .await
        .expect("propfind");
    assert_eq!(page.entries.len(), 1);
    assert_eq!(page.entries[0].size, 2048);
    assert!(!page.entries[0].is_dir);
}

#[tokio::test]
async fn webdav_batch_copy_move_delete_serialize_writes_to_single_in_flight_request() {
    use axum::http::{Method, StatusCode};
    use axum::Router;
    use std::sync::atomic::{AtomicUsize, Ordering};

    let in_flight = Arc::new(AtomicUsize::new(0));
    let max_in_flight = Arc::new(AtomicUsize::new(0));
    let total_requests = Arc::new(AtomicUsize::new(0));

    let cur = Arc::clone(&in_flight);
    let max = Arc::clone(&max_in_flight);
    let tot = Arc::clone(&total_requests);

    let app = Router::new().fallback(move |method: Method| {
        let cur = Arc::clone(&cur);
        let max = Arc::clone(&max);
        let tot = Arc::clone(&tot);
        async move {
            let active = cur.fetch_add(1, Ordering::SeqCst) + 1;
            max.fetch_max(active, Ordering::SeqCst);
            tot.fetch_add(1, Ordering::SeqCst);
            tokio::time::sleep(std::time::Duration::from_millis(25)).await;
            cur.fetch_sub(1, Ordering::SeqCst);
            if method == Method::DELETE {
                StatusCode::NO_CONTENT
            } else {
                StatusCode::CREATED
            }
        }
    });

    let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
        .await
        .expect("bind local test listener");
    let addr = listener.local_addr().expect("listener addr");
    let handle = tokio::spawn(async move {
        let _ = axum::serve(listener, app).await;
    });

    let provider = dav(&format!("http://{addr}"));
    let batch: Vec<String> = vec![
        "f1.txt".into(),
        "f2.txt".into(),
        "f3.txt".into(),
        "f4.txt".into(),
    ];

    provider
        .copy_items("/src", "/dst", &batch)
        .await
        .expect("batch copy");
    provider
        .move_items("/src", "/dst", &batch)
        .await
        .expect("batch move");
    provider.delete("/dst", &batch).await.expect("batch delete");

    handle.abort();

    assert_eq!(total_requests.load(Ordering::SeqCst), 12);
    assert_eq!(
        max_in_flight.load(Ordering::SeqCst),
        1,
        "multi-item WebDAV COPY/MOVE/DELETE must never overlap concurrent write requests"
    );
    assert_eq!(in_flight.load(Ordering::SeqCst), 0);
}
