//! End-to-end tests for the chunk planner, the baseline transfer manager and the
//! loopback streaming proxy.

use std::sync::Arc;

use async_trait::async_trait;
use rust_lib_orbis::db::Database;
use rust_lib_orbis::models::{
    Capabilities, DirPage, FileEntry, HeaderPair, ResolvedStream, ServerConfig, ServerType,
    TransferStatus,
};
use rust_lib_orbis::proxy::LocalProxyServer;
use rust_lib_orbis::storage::provider::StorageProvider;
use rust_lib_orbis::transfer::manager::{part_path_for, TransferManager};
use rust_lib_orbis::transfer::planner::{plan_chunks, ChunkPlan};
use wiremock::matchers::{header, method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

/// A provider that always resolves to one fixed upstream URL plus headers.
struct StubProvider {
    resolved: ResolvedStream,
}

#[async_trait]
impl StorageProvider for StubProvider {
    fn capabilities(&self) -> Capabilities {
        Capabilities {
            supports_pagination: false,
            supports_server_search: false,
            supports_thumbnails: false,
            supports_direct_link: true,
            supports_offline_dl: true,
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
            entries: Vec::new(),
            total: 0,
            page: 1,
            per_page: 0,
            has_more: false,
            from_cache: false,
        })
    }

    async fn stat(
        &self,
        path: &str,
        _password: Option<&str>,
    ) -> rust_lib_orbis::error::CoreResult<FileEntry> {
        Ok(FileEntry {
            name: path.to_string(),
            path: path.to_string(),
            is_dir: false,
            size: 0,
            modified_at: 0,
            file_type: rust_lib_orbis::models::FileType::Other,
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

fn server_config(id: &str) -> ServerConfig {
    ServerConfig {
        id: id.to_string(),
        name: "Test".into(),
        server_type: ServerType::OpenList,
        base_url: "http://127.0.0.1:9".into(),
        username: String::new(),
        password: String::new(),
        root_path: "/".into(),
        allow_insecure_tls: false,
        max_concurrency: 4,
        created_at: 0,
        updated_at: 0,
    }
}

fn http_client() -> reqwest::Client {
    reqwest::Client::builder()
        .connect_timeout(std::time::Duration::from_secs(5))
        .build()
        .expect("client")
}

// ---------------------------------------------------------------------------
// 1. plan_chunks boundaries
// ---------------------------------------------------------------------------

#[test]
fn plan_chunks_handles_every_boundary() {
    assert!(plan_chunks(0, 1024, 4).is_empty());
    assert_eq!(
        plan_chunks(1, 1024, 4),
        vec![ChunkPlan {
            index: 0,
            start: 0,
            end: 0
        }]
    );
    assert_eq!(plan_chunks(1000, 1024, 4).len(), 1);

    let even = plan_chunks(4096, 1024, 4);
    assert_eq!(even.len(), 4);
    assert_eq!(
        even[0],
        ChunkPlan {
            index: 0,
            start: 0,
            end: 1023
        }
    );
    assert_eq!(
        even[3],
        ChunkPlan {
            index: 3,
            start: 3072,
            end: 4095
        }
    );

    let tail = plan_chunks(10, 3, 3);
    assert_eq!(
        tail.last().expect("non-empty"),
        &ChunkPlan {
            index: 2,
            start: 8,
            end: 9
        }
    );
    assert_eq!(tail.iter().map(|c| c.end - c.start + 1).sum::<i64>(), 10);

    assert_eq!(plan_chunks(5000, 1024, 0).len(), 1);
    assert_eq!(plan_chunks(5000, 1024, -7).len(), 1);
    assert_eq!(plan_chunks(4096, 0, 4).len(), 4);
}

// ---------------------------------------------------------------------------
// 2. TransferManager single-stream download
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn transfer_manager_downloads_file_and_renames_part() {
    let upstream = MockServer::start().await;
    let payload: Vec<u8> = (0..4096u32).map(|i| (i % 251) as u8).collect();
    let payload_for_mock = payload.clone();

    Mock::given(method("GET"))
        .and(path("/file.bin"))
        .and(header("X-Custom-Auth", "stub-value"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("Content-Type", "application/octet-stream")
                .insert_header("ETag", "\"etag-download\"")
                .set_body_bytes(payload_for_mock),
        )
        .mount(&upstream)
        .await;

    let db = Arc::new(Database::open_in_memory().expect("db"));
    db.upsert_server(&server_config("srv-1")).expect("server");
    let manager = TransferManager::new(Arc::clone(&db), http_client());

    let provider: Arc<dyn StorageProvider> = Arc::new(StubProvider {
        resolved: ResolvedStream {
            url: format!("{}/file.bin", upstream.uri()),
            headers: vec![HeaderPair {
                name: "X-Custom-Auth".into(),
                value: "stub-value".into(),
            }],
            content_length: Some(4096),
            accept_ranges: true,
            expires_at: None,
        },
    });

    let dir = tempfile::tempdir().expect("tempdir");
    let local_path = dir.path().join("download.bin");
    let local_string = local_path.to_string_lossy().to_string();

    let mut progress = manager.subscribe();
    let task = manager
        .enqueue_download(
            &tokio::runtime::Handle::current(),
            &server_config("srv-1"),
            provider,
            "/remote/file.bin".to_string(),
            local_string.clone(),
        )
        .expect("enqueue");

    assert_eq!(task.status, TransferStatus::Pending);
    assert_eq!(task.file_name, "file.bin");

    // Wait for the terminal event.
    let mut final_status = TransferStatus::Pending;
    let wait = tokio::time::timeout(std::time::Duration::from_secs(20), async {
        while let Ok(event) = progress.recv().await {
            if event.task_id == task.id && event.status.is_terminal() {
                final_status = event.status;
                return;
            }
        }
    })
    .await;
    assert!(wait.is_ok(), "transfer did not finish in time");

    assert_eq!(final_status, TransferStatus::Completed);
    let bytes = std::fs::read(&local_path).expect("downloaded file");
    assert_eq!(
        bytes, payload,
        "downloaded bytes must match upstream exactly"
    );
    assert!(
        !std::path::Path::new(&part_path_for(&local_string)).exists(),
        "the .part staging file must be gone after the atomic rename"
    );

    let stored = db
        .get_transfer_task(&task.id)
        .expect("read task")
        .expect("task exists");
    assert_eq!(stored.status, TransferStatus::Completed);
    assert_eq!(stored.transferred_bytes, 4096);
    assert_eq!(stored.total_bytes, 4096);
    assert_eq!(stored.etag.as_deref(), Some("\"etag-download\""));

    let listed = manager.list_tasks().expect("list tasks");
    assert_eq!(listed.len(), 1);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn transfer_manager_marks_failures_with_ffi_prefix() {
    let upstream = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/missing.bin"))
        .respond_with(ResponseTemplate::new(404).set_body_string("nope"))
        .mount(&upstream)
        .await;

    let db = Arc::new(Database::open_in_memory().expect("db"));
    db.upsert_server(&server_config("srv-1")).expect("server");
    let manager = TransferManager::new(Arc::clone(&db), http_client());
    let provider: Arc<dyn StorageProvider> = Arc::new(StubProvider {
        resolved: ResolvedStream {
            url: format!("{}/missing.bin", upstream.uri()),
            headers: Vec::new(),
            content_length: None,
            accept_ranges: false,
            expires_at: None,
        },
    });

    let dir = tempfile::tempdir().expect("tempdir");
    let local = dir.path().join("missing.bin").to_string_lossy().to_string();
    let task = manager
        .enqueue_download(
            &tokio::runtime::Handle::current(),
            &server_config("srv-1"),
            provider,
            "/remote/missing.bin".to_string(),
            local.clone(),
        )
        .expect("enqueue");

    let mut deadline = 0;
    let mut status = TransferStatus::Pending;
    while deadline < 200 {
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        status = db
            .get_transfer_task(&task.id)
            .expect("read")
            .expect("exists")
            .status;
        if status.is_terminal() {
            break;
        }
        deadline += 1;
    }
    assert_eq!(status, TransferStatus::Failed);
    let stored = db
        .get_transfer_task(&task.id)
        .expect("read")
        .expect("exists");
    assert!(stored
        .error_message
        .as_deref()
        .unwrap_or_default()
        .starts_with("[ERROR]"));
    assert!(!std::path::Path::new(&part_path_for(&local)).exists());
}

// ---------------------------------------------------------------------------
// 3. LocalProxyServer forwards Range + custom headers
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn proxy_forwards_range_and_custom_headers() {
    let upstream = MockServer::start().await;
    let full: Vec<u8> = (0..64u32).map(|i| i as u8).collect();
    let first_ten = full[0..10].to_vec();

    Mock::given(method("GET"))
        .and(path("/media.mkv"))
        .and(header("X-Custom-Auth", "proxy-secret"))
        .and(header("Range", "bytes=0-9"))
        .respond_with(
            ResponseTemplate::new(206)
                .insert_header("Content-Type", "video/x-matroska")
                .insert_header("Content-Range", "bytes 0-9/64")
                .insert_header("Accept-Ranges", "bytes")
                .insert_header("ETag", "\"etag-proxy\"")
                .set_body_bytes(first_ten.clone()),
        )
        .mount(&upstream)
        .await;

    let runtime = tokio::runtime::Handle::current();
    let proxy = LocalProxyServer::start_with_client(&runtime, http_client())
        .await
        .expect("start proxy");
    assert!(proxy.port() > 0);
    assert!(!proxy.access_token().is_empty());

    let url = proxy
        .register_stream(ResolvedStream {
            url: format!("{}/media.mkv", upstream.uri()),
            headers: vec![HeaderPair {
                name: "X-Custom-Auth".into(),
                value: "proxy-secret".into(),
            }],
            content_length: Some(64),
            accept_ranges: true,
            expires_at: None,
        })
        .await;
    assert!(url.starts_with(&format!("http://127.0.0.1:{}", proxy.port())));
    assert!(url.contains(proxy.access_token()));
    assert_eq!(proxy.session_count().await, 1);

    let response = http_client()
        .get(&url)
        .header("Range", "bytes=0-9")
        .send()
        .await
        .expect("proxy request");

    assert_eq!(response.status().as_u16(), 206);
    assert_eq!(
        response
            .headers()
            .get("content-type")
            .and_then(|v| v.to_str().ok()),
        Some("video/x-matroska")
    );
    assert_eq!(
        response
            .headers()
            .get("content-range")
            .and_then(|v| v.to_str().ok()),
        Some("bytes 0-9/64")
    );
    assert_eq!(
        response.headers().get("etag").and_then(|v| v.to_str().ok()),
        Some("\"etag-proxy\"")
    );
    let body = response.bytes().await.expect("body");
    assert_eq!(body.len(), 10, "exactly ten bytes must come back");
    assert_eq!(body.as_ref(), first_ten.as_slice());
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn proxy_rejects_wrong_token_and_unknown_session() {
    let runtime = tokio::runtime::Handle::current();
    let proxy = LocalProxyServer::start_with_client(&runtime, http_client())
        .await
        .expect("start proxy");

    let bad_token = format!(
        "http://127.0.0.1:{}/stream/deadbeefdeadbeef/deadbeefdeadbeefdeadbeefdeadbeef",
        proxy.port()
    );
    let response = http_client().get(&bad_token).send().await.expect("request");
    assert_eq!(response.status().as_u16(), 403);

    let unknown_session = format!(
        "http://127.0.0.1:{}/stream/{}/00000000000000000000000000000000",
        proxy.port(),
        proxy.access_token()
    );
    let response = http_client()
        .get(&unknown_session)
        .send()
        .await
        .expect("request");
    assert_eq!(response.status().as_u16(), 404);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn proxy_streams_full_body_without_range() {
    let upstream = MockServer::start().await;
    let payload = b"orbis-proxy-payload".to_vec();
    Mock::given(method("GET"))
        .and(path("/full.bin"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("Content-Type", "application/octet-stream")
                .set_body_bytes(payload.clone()),
        )
        .mount(&upstream)
        .await;

    let runtime = tokio::runtime::Handle::current();
    let proxy = LocalProxyServer::start_with_client(&runtime, http_client())
        .await
        .expect("start proxy");
    let url = proxy
        .register_stream(ResolvedStream {
            url: format!("{}/full.bin", upstream.uri()),
            headers: Vec::new(),
            content_length: Some(payload.len() as i64),
            accept_ranges: true,
            expires_at: None,
        })
        .await;

    let response = http_client().get(&url).send().await.expect("request");
    assert_eq!(response.status().as_u16(), 200);
    assert_eq!(
        response.bytes().await.expect("body").as_ref(),
        payload.as_slice()
    );
}
