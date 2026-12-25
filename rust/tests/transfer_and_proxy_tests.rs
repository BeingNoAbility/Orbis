//! End-to-end tests for the chunk planner, the baseline transfer manager and the
//! loopback streaming proxy.

use std::sync::Arc;
use std::time::Duration;

use async_trait::async_trait;
use rust_lib_orbis::db::Database;
use rust_lib_orbis::error::CoreErrorCode;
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
        .connect_timeout(Duration::from_secs(5))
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
    let payload: Vec<u8> = (0..4096_u32)
        .map(|i| u8::try_from(i % 251).unwrap())
        .collect();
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
    let wait = tokio::time::timeout(Duration::from_secs(20), async {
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
        tokio::time::sleep(Duration::from_millis(50)).await;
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
    assert_eq!(stored.error_code, Some(CoreErrorCode::Upstream));
    assert!(
        stored
            .error_message
            .as_deref()
            .is_some_and(|m| !m.is_empty()),
        "failed task must record diagnostic error_message"
    );
    assert!(!std::path::Path::new(&part_path_for(&local)).exists());
}

// ---------------------------------------------------------------------------
// 3. LocalProxyServer forwards Range + custom headers
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn proxy_forwards_range_and_custom_headers() {
    let upstream = MockServer::start().await;
    let full: Vec<u8> = (0..64_u8).collect();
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
            content_length: Some(i64::try_from(payload.len()).unwrap()),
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

// ---------------------------------------------------------------- Stage 2 transfer tests

fn stage2_server(id: &str, base_url: &str) -> ServerConfig {
    ServerConfig {
        id: id.to_string(),
        name: id.to_string(),
        server_type: ServerType::OpenList,
        base_url: base_url.to_string(),
        username: String::new(),
        password: String::new(),
        root_path: "/".to_string(),
        allow_insecure_tls: false,
        max_concurrency: 4,
        created_at: 1,
        updated_at: 1,
    }
}

struct RangeResponder {
    payload: Vec<u8>,
    etag: String,
    range_calls: Arc<std::sync::atomic::AtomicUsize>,
    fail_429_first_n: usize,
}

impl wiremock::Respond for RangeResponder {
    fn respond(&self, req: &wiremock::Request) -> ResponseTemplate {
        if req.method.as_str() == "HEAD" {
            return ResponseTemplate::new(200)
                .insert_header("content-length", self.payload.len().to_string().as_str())
                .insert_header("accept-ranges", "bytes")
                .insert_header("etag", self.etag.as_str());
        }
        let call_no = self
            .range_calls
            .fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        if call_no < self.fail_429_first_n {
            return ResponseTemplate::new(429);
        }
        if let Some(range_val) = req.headers.get("range").and_then(|v| v.to_str().ok()) {
            if let Some(spec) = range_val.strip_prefix("bytes=") {
                if let Some((s, e)) = spec.split_once('-') {
                    if let (Ok(start), Ok(end)) = (s.parse::<usize>(), e.parse::<usize>()) {
                        let end = end.min(self.payload.len().saturating_sub(1));
                        let slice = self.payload[start..=end].to_vec();
                        let cr = format!("bytes {start}-{end}/{}", self.payload.len());
                        return ResponseTemplate::new(206)
                            .insert_header("content-range", cr.as_str())
                            .insert_header("content-length", slice.len().to_string().as_str())
                            .insert_header("accept-ranges", "bytes")
                            .insert_header("etag", self.etag.as_str())
                            .set_body_bytes(slice);
                    }
                }
            }
        }
        ResponseTemplate::new(200)
            .insert_header("content-length", self.payload.len().to_string().as_str())
            .insert_header("etag", self.etag.as_str())
            .set_body_bytes(self.payload.clone())
    }
}

#[tokio::test]
async fn transfer_manager_concurrent_range_chunks_match_byte_for_byte() {
    use rust_lib_orbis::transfer::manager::TransferConfig;
    use std::sync::atomic::{AtomicUsize, Ordering};

    let server = MockServer::start().await;
    let payload: Vec<u8> = (0..(128 * 1024_usize))
        .map(|i| u8::try_from((i * 31 + 7) % 251).unwrap())
        .collect();
    let range_calls = Arc::new(AtomicUsize::new(0));

    Mock::given(path("/big.bin"))
        .respond_with(RangeResponder {
            payload: payload.clone(),
            etag: "\"v1-etag\"".to_string(),
            range_calls: Arc::clone(&range_calls),
            fail_429_first_n: 0,
        })
        .mount(&server)
        .await;

    let db = Arc::new(Database::open_in_memory().unwrap());
    let mut cfg = stage2_server("s-chunk", &server.uri());
    cfg.max_concurrency = 4;
    db.upsert_server(&cfg).unwrap();

    let manager = TransferManager::with_config(
        Arc::clone(&db),
        reqwest::Client::new(),
        TransferConfig {
            min_chunk_size: 32 * 1024,
            stall_timeout: Duration::from_secs(5),
            max_chunk_retries: 3,
            base_backoff: Duration::from_millis(10),
            ..TransferConfig::default()
        },
    );
    let mut rx = manager.subscribe();
    let provider: Arc<dyn StorageProvider> = Arc::new(StubProvider {
        resolved: ResolvedStream {
            url: format!("{}/big.bin", server.uri()),
            headers: vec![],
            content_length: Some(i64::try_from(payload.len()).unwrap()),
            accept_ranges: true,
            expires_at: None,
        },
    });

    let dir = tempfile::tempdir().unwrap();
    let target = dir.path().join("big.bin");
    let task = manager
        .enqueue_download(
            &tokio::runtime::Handle::current(),
            &cfg,
            provider,
            "/big.bin".to_string(),
            target.to_string_lossy().to_string(),
        )
        .unwrap();

    let mut completed = false;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    while tokio::time::Instant::now() < deadline {
        if let Ok(Ok(event)) = tokio::time::timeout(Duration::from_millis(500), rx.recv()).await {
            if event.task_id == task.id && event.status == TransferStatus::Completed {
                completed = true;
                break;
            }
        }
    }
    assert!(completed, "concurrent chunked download did not complete");
    assert_eq!(range_calls.load(Ordering::SeqCst), 4);
    assert_eq!(std::fs::read(&target).unwrap(), payload);
    assert!(!std::path::Path::new(&part_path_for(&target.to_string_lossy())).exists());

    let chunks = db.list_transfer_chunks(&task.id).unwrap();
    assert_eq!(chunks.len(), 4);
    assert!(chunks.iter().all(|(_, _, _, done)| *done));
}

#[tokio::test]
async fn transfer_manager_aimd_429_backoff_recovers_and_completes() {
    use rust_lib_orbis::transfer::manager::TransferConfig;
    use std::sync::atomic::{AtomicUsize, Ordering};

    let server = MockServer::start().await;
    let payload: Vec<u8> = (0..(64 * 1024_usize))
        .map(|i| u8::try_from(i % 199).unwrap())
        .collect();
    let range_calls = Arc::new(AtomicUsize::new(0));

    // First 2 Range requests hit HTTP 429; AIMD backs off and retries.
    Mock::given(path("/rate-limited.bin"))
        .respond_with(RangeResponder {
            payload: payload.clone(),
            etag: "\"rl-1\"".to_string(),
            range_calls: Arc::clone(&range_calls),
            fail_429_first_n: 2,
        })
        .mount(&server)
        .await;

    let db = Arc::new(Database::open_in_memory().unwrap());
    let mut cfg = stage2_server("s-rl", &server.uri());
    cfg.max_concurrency = 4;
    db.upsert_server(&cfg).unwrap();

    let manager = TransferManager::with_config(
        Arc::clone(&db),
        reqwest::Client::new(),
        TransferConfig {
            min_chunk_size: 16 * 1024,
            stall_timeout: Duration::from_secs(5),
            max_chunk_retries: 5,
            base_backoff: Duration::from_millis(10),
            ..TransferConfig::default()
        },
    );
    let mut rx = manager.subscribe();
    let provider: Arc<dyn StorageProvider> = Arc::new(StubProvider {
        resolved: ResolvedStream {
            url: format!("{}/rate-limited.bin", server.uri()),
            headers: vec![],
            content_length: Some(i64::try_from(payload.len()).unwrap()),
            accept_ranges: true,
            expires_at: None,
        },
    });

    let dir = tempfile::tempdir().unwrap();
    let target = dir.path().join("rate-limited.bin");
    let task = manager
        .enqueue_download(
            &tokio::runtime::Handle::current(),
            &cfg,
            provider,
            "/rate-limited.bin".to_string(),
            target.to_string_lossy().to_string(),
        )
        .unwrap();

    let mut completed = false;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    while tokio::time::Instant::now() < deadline {
        if let Ok(Ok(event)) = tokio::time::timeout(Duration::from_millis(500), rx.recv()).await {
            if event.task_id == task.id && event.status == TransferStatus::Completed {
                completed = true;
                break;
            }
        }
    }
    assert!(
        completed,
        "429-throttled download should recover and complete"
    );
    assert_eq!(range_calls.load(Ordering::SeqCst), 6); // 2 x 429 + 4 successful chunks
    assert_eq!(std::fs::read(&target).unwrap(), payload);
}

#[tokio::test]
async fn transfer_manager_resumes_matching_etag_and_restarts_on_mismatch() {
    use rust_lib_orbis::models::{TransferDirection, TransferTask};
    use rust_lib_orbis::transfer::manager::TransferConfig;
    use std::sync::atomic::{AtomicUsize, Ordering};

    let server = MockServer::start().await;
    let payload: Vec<u8> = (0..(64 * 1024_usize))
        .map(|i| u8::try_from((i * 13) % 256).unwrap())
        .collect();
    let range_calls = Arc::new(AtomicUsize::new(0));

    Mock::given(path("/resume.bin"))
        .respond_with(RangeResponder {
            payload: payload.clone(),
            etag: "\"etag-match\"".to_string(),
            range_calls: Arc::clone(&range_calls),
            fail_429_first_n: 0,
        })
        .mount(&server)
        .await;

    let db = Arc::new(Database::open_in_memory().unwrap());
    let mut cfg = stage2_server("s-res", &server.uri());
    cfg.max_concurrency = 4;
    db.upsert_server(&cfg).unwrap();

    let dir = tempfile::tempdir().unwrap();
    let target = dir.path().join("resume.bin");
    let part = part_path_for(&target.to_string_lossy());

    // Pre-seed `.part` with the first 2 chunks (32 KiB) already written & verified.
    let mut seeded = vec![0u8; payload.len()];
    seeded[..32 * 1024].copy_from_slice(&payload[..32 * 1024]);
    std::fs::write(&part, &seeded).unwrap();

    let task = TransferTask {
        id: "task-resume-1".to_string(),
        server_id: cfg.id.clone(),
        direction: TransferDirection::Download,
        remote_path: "/resume.bin".to_string(),
        local_path: target.to_string_lossy().to_string(),
        file_name: "resume.bin".to_string(),
        total_bytes: i64::try_from(payload.len()).unwrap(),
        transferred_bytes: 32 * 1024,
        status: TransferStatus::Paused,
        error_code: None,
        error_message: None,
        etag: Some("\"etag-match\"".to_string()),
        created_at: 1,
        updated_at: 1,
    };
    db.upsert_transfer_task(&task).unwrap();
    db.save_transfer_chunks(
        &task.id,
        &[
            (0, 0, 16 * 1024 - 1),
            (1, 16 * 1024, 32 * 1024 - 1),
            (2, 32 * 1024, 48 * 1024 - 1),
            (3, 48 * 1024, 64 * 1024 - 1),
        ],
    )
    .unwrap();
    db.update_transfer_chunk_progress(&task.id, 0, 16 * 1024, true)
        .unwrap();
    db.update_transfer_chunk_progress(&task.id, 1, 16 * 1024, true)
        .unwrap();

    let manager = TransferManager::with_config(
        Arc::clone(&db),
        reqwest::Client::new(),
        TransferConfig {
            min_chunk_size: 16 * 1024,
            stall_timeout: Duration::from_secs(5),
            max_chunk_retries: 3,
            base_backoff: Duration::from_millis(10),
            ..TransferConfig::default()
        },
    );
    let mut rx = manager.subscribe();
    let provider: Arc<dyn StorageProvider> = Arc::new(StubProvider {
        resolved: ResolvedStream {
            url: format!("{}/resume.bin", server.uri()),
            headers: vec![],
            content_length: Some(i64::try_from(payload.len()).unwrap()),
            accept_ranges: true,
            expires_at: None,
        },
    });

    manager
        .resume_download(&tokio::runtime::Handle::current(), &cfg, provider, &task.id)
        .unwrap();

    let mut completed = false;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    while tokio::time::Instant::now() < deadline {
        if let Ok(Ok(event)) = tokio::time::timeout(Duration::from_millis(500), rx.recv()).await {
            if event.task_id == task.id && event.status == TransferStatus::Completed {
                completed = true;
                break;
            }
        }
    }
    assert!(completed);
    // Only chunks 2 and 3 should have been requested!
    assert_eq!(range_calls.load(Ordering::SeqCst), 2);
    assert_eq!(std::fs::read(&target).unwrap(), payload);

    // Now test ETag mismatch: stale `.part` with garbage bytes + old ETag must be discarded.
    let range_calls_v2 = Arc::new(AtomicUsize::new(0));
    Mock::given(path("/resume-v2.bin"))
        .respond_with(RangeResponder {
            payload: payload.clone(),
            etag: "\"etag-new\"".to_string(),
            range_calls: Arc::clone(&range_calls_v2),
            fail_429_first_n: 0,
        })
        .mount(&server)
        .await;

    let target2 = dir.path().join("resume-v2.bin");
    let part2 = part_path_for(&target2.to_string_lossy());
    std::fs::write(&part2, vec![0xFFu8; payload.len()]).unwrap();
    let task2 = TransferTask {
        id: "task-resume-2".to_string(),
        server_id: cfg.id.clone(),
        direction: TransferDirection::Download,
        remote_path: "/resume-v2.bin".to_string(),
        local_path: target2.to_string_lossy().to_string(),
        file_name: "resume-v2.bin".to_string(),
        total_bytes: i64::try_from(payload.len()).unwrap(),
        transferred_bytes: 32 * 1024,
        status: TransferStatus::Paused,
        error_code: None,
        error_message: None,
        etag: Some("\"etag-old\"".to_string()),
        created_at: 2,
        updated_at: 2,
    };
    db.upsert_transfer_task(&task2).unwrap();
    db.save_transfer_chunks(
        &task2.id,
        &[
            (0, 0, 16 * 1024 - 1),
            (1, 16 * 1024, 32 * 1024 - 1),
            (2, 32 * 1024, 48 * 1024 - 1),
            (3, 48 * 1024, 64 * 1024 - 1),
        ],
    )
    .unwrap();
    db.update_transfer_chunk_progress(&task2.id, 0, 16 * 1024, true)
        .unwrap();

    let provider2: Arc<dyn StorageProvider> = Arc::new(StubProvider {
        resolved: ResolvedStream {
            url: format!("{}/resume-v2.bin", server.uri()),
            headers: vec![],
            content_length: Some(i64::try_from(payload.len()).unwrap()),
            accept_ranges: true,
            expires_at: None,
        },
    });
    manager
        .resume_download(
            &tokio::runtime::Handle::current(),
            &cfg,
            provider2,
            &task2.id,
        )
        .unwrap();

    let mut completed2 = false;
    let deadline2 = tokio::time::Instant::now() + Duration::from_secs(5);
    while tokio::time::Instant::now() < deadline2 {
        if let Ok(Ok(event)) = tokio::time::timeout(Duration::from_millis(500), rx.recv()).await {
            if event.task_id == task2.id && event.status == TransferStatus::Completed {
                completed2 = true;
                break;
            }
        }
    }
    assert!(completed2);
    // All 4 chunks must be re-fetched because ETag changed!
    assert_eq!(range_calls_v2.load(Ordering::SeqCst), 4);
    assert_eq!(std::fs::read(&target2).unwrap(), payload);
}

// ---------------------------------------------------------------- Stage 2 proxy tests

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn proxy_sliding_window_caches_and_prefetches_blocks() {
    use rust_lib_orbis::proxy::ProxyConfig;
    use std::sync::atomic::{AtomicUsize, Ordering};

    let upstream = MockServer::start().await;
    let payload: Vec<u8> = (0..(64 * 1024_usize))
        .map(|i| u8::try_from((i * 17 + 3) % 251).unwrap())
        .collect();
    let range_calls = Arc::new(AtomicUsize::new(0));

    Mock::given(path("/movie.mkv"))
        .respond_with(RangeResponder {
            payload: payload.clone(),
            etag: "\"movie-v1\"".to_string(),
            range_calls: Arc::clone(&range_calls),
            fail_429_first_n: 0,
        })
        .mount(&upstream)
        .await;

    let runtime = tokio::runtime::Handle::current();
    let proxy = LocalProxyServer::start_with_client_and_config(
        &runtime,
        reqwest::Client::builder()
            .redirect(reqwest::redirect::Policy::none())
            .build()
            .unwrap(),
        ProxyConfig {
            block_size: 16 * 1024,
            max_cache_bytes: 64 * 1024,
            read_ahead_blocks: 2,
            max_redirects: 3,
        },
    )
    .await
    .unwrap();

    let url = proxy
        .register_stream(ResolvedStream {
            url: format!("{}/movie.mkv", upstream.uri()),
            headers: vec![],
            content_length: Some(i64::try_from(payload.len()).unwrap()),
            accept_ranges: true,
            expires_at: None,
        })
        .await;

    // 1. Read first 4 KiB (fetches block 0 and prefetches blocks 1 & 2).
    let r1 = http_client()
        .get(&url)
        .header("Range", "bytes=0-4095")
        .send()
        .await
        .unwrap();
    assert_eq!(r1.status().as_u16(), 206);
    assert_eq!(
        r1.headers()
            .get("content-range")
            .and_then(|v| v.to_str().ok()),
        Some("bytes 0-4095/65536")
    );
    assert_eq!(r1.bytes().await.unwrap().as_ref(), &payload[0..4096]);

    // Give read-ahead tasks a brief moment to populate blocks 1 & 2.
    tokio::time::sleep(Duration::from_millis(60)).await;
    let calls_after_first = range_calls.load(Ordering::SeqCst);
    assert!(
        (1..=3).contains(&calls_after_first),
        "expected block 0 + up to 2 read-ahead blocks, got {calls_after_first}"
    );

    // 2. Read next 4 KiB inside block 0 -> MUST be served from cache (no new fetch for block 0).
    let r2 = http_client()
        .get(&url)
        .header("Range", "bytes=4096-8191")
        .send()
        .await
        .unwrap();
    assert_eq!(r2.status().as_u16(), 206);
    assert_eq!(r2.bytes().await.unwrap().as_ref(), &payload[4096..8192]);

    // 3. Cross-block Range spanning block 0 and block 1.
    let r3 = http_client()
        .get(&url)
        .header("Range", "bytes=15000-20000")
        .send()
        .await
        .unwrap();
    assert_eq!(r3.status().as_u16(), 206);
    assert_eq!(r3.bytes().await.unwrap().as_ref(), &payload[15000..=20000]);

    // 4. Seek to the very end (block 3) -> exact bytes returned.
    let r4 = http_client()
        .get(&url)
        .header("Range", "bytes=60000-65535")
        .send()
        .await
        .unwrap();
    assert_eq!(r4.status().as_u16(), 206);
    assert_eq!(r4.bytes().await.unwrap().as_ref(), &payload[60000..65536]);

    // Total upstream calls should be at most 4 (one per 16 KiB block in the 64 KiB file).
    assert!(
        range_calls.load(Ordering::SeqCst) <= 4,
        "sliding window cache should avoid duplicate block fetches, got {}",
        range_calls.load(Ordering::SeqCst)
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn proxy_transparently_refreshes_expired_403_link() {
    use rust_lib_orbis::proxy::{ProxyConfig, StreamResolver};
    use std::sync::atomic::{AtomicUsize, Ordering};

    struct RefreshingResolver {
        fresh_url: String,
        refresh_calls: Arc<AtomicUsize>,
        total_len: i64,
    }

    #[async_trait]
    impl StreamResolver for RefreshingResolver {
        async fn resolve(&self) -> rust_lib_orbis::error::CoreResult<ResolvedStream> {
            self.refresh_calls.fetch_add(1, Ordering::SeqCst);
            Ok(ResolvedStream {
                url: self.fresh_url.clone(),
                headers: vec![HeaderPair {
                    name: "X-Fresh-Auth".to_string(),
                    value: "renewed-token".to_string(),
                }],
                content_length: Some(self.total_len),
                accept_ranges: true,
                expires_at: None,
            })
        }
    }

    let upstream = MockServer::start().await;
    let payload: Vec<u8> = (0..(40 * 1024_usize))
        .map(|i| u8::try_from(i % 233).unwrap())
        .collect();
    let range_calls = Arc::new(AtomicUsize::new(0));

    // Expired link returns 403 Forbidden.
    Mock::given(method("GET"))
        .and(path("/expired.mkv"))
        .respond_with(ResponseTemplate::new(403))
        .mount(&upstream)
        .await;

    // Renewed link requires the refreshed header and serves 206 Partial Content.
    Mock::given(method("GET"))
        .and(path("/fresh.mkv"))
        .and(header("X-Fresh-Auth", "renewed-token"))
        .respond_with(RangeResponder {
            payload: payload.clone(),
            etag: "\"fresh-1\"".to_string(),
            range_calls: Arc::clone(&range_calls),
            fail_429_first_n: 0,
        })
        .mount(&upstream)
        .await;

    let refresh_calls = Arc::new(AtomicUsize::new(0));
    let runtime = tokio::runtime::Handle::current();
    let proxy = LocalProxyServer::start_with_client_and_config(
        &runtime,
        reqwest::Client::builder()
            .redirect(reqwest::redirect::Policy::none())
            .build()
            .unwrap(),
        ProxyConfig {
            block_size: 16 * 1024,
            max_cache_bytes: 64 * 1024,
            read_ahead_blocks: 1,
            max_redirects: 3,
        },
    )
    .await
    .unwrap();

    let url = proxy
        .register_resolvable_stream(
            ResolvedStream {
                url: format!("{}/expired.mkv", upstream.uri()),
                headers: vec![],
                content_length: Some(i64::try_from(payload.len()).unwrap()),
                accept_ranges: true,
                expires_at: None,
            },
            Arc::new(RefreshingResolver {
                fresh_url: format!("{}/fresh.mkv", upstream.uri()),
                refresh_calls: Arc::clone(&refresh_calls),
                total_len: i64::try_from(payload.len()).unwrap(),
            }),
        )
        .await;

    let resp = http_client()
        .get(&url)
        .header("Range", "bytes=0-1023")
        .send()
        .await
        .unwrap();
    assert_eq!(resp.status().as_u16(), 206);
    assert_eq!(resp.bytes().await.unwrap().as_ref(), &payload[0..1024]);
    assert_eq!(refresh_calls.load(Ordering::SeqCst), 1);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn proxy_manual_redirect_preserves_custom_headers_and_supports_head() {
    let upstream = MockServer::start().await;
    let payload = b"redirected-stream-bytes".to_vec();

    Mock::given(method("GET"))
        .and(path("/redirect.mkv"))
        .respond_with(ResponseTemplate::new(302).insert_header(
            "Location",
            format!("{}/cdn/media.mkv", upstream.uri()).as_str(),
        ))
        .mount(&upstream)
        .await;

    Mock::given(method("GET"))
        .and(path("/cdn/media.mkv"))
        .and(header("X-Referer-Guard", "must-survive-302"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("Content-Type", "video/mp4")
                .insert_header("Accept-Ranges", "bytes")
                .set_body_bytes(payload.clone()),
        )
        .mount(&upstream)
        .await;

    Mock::given(method("HEAD"))
        .and(path("/redirect.mkv"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("Content-Length", payload.len().to_string().as_str())
                .insert_header("Accept-Ranges", "bytes"),
        )
        .mount(&upstream)
        .await;

    let runtime = tokio::runtime::Handle::current();
    let proxy = LocalProxyServer::start(&runtime).await.unwrap();
    let url = proxy
        .register_stream(ResolvedStream {
            url: format!("{}/redirect.mkv", upstream.uri()),
            headers: vec![HeaderPair {
                name: "X-Referer-Guard".to_string(),
                value: "must-survive-302".to_string(),
            }],
            content_length: Some(i64::try_from(payload.len()).unwrap()),
            accept_ranges: true,
            expires_at: None,
        })
        .await;

    let head = http_client().head(&url).send().await.unwrap();
    assert_eq!(head.status().as_u16(), 200);
    assert_eq!(
        head.headers()
            .get("accept-ranges")
            .and_then(|v| v.to_str().ok()),
        Some("bytes")
    );

    let get = http_client().get(&url).send().await.unwrap();
    assert_eq!(get.status().as_u16(), 200);
    assert_eq!(get.bytes().await.unwrap().as_ref(), payload.as_slice());
}

// ---------------------------------------------------------------- P0 hardening tests

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn transfer_manager_streaming_upload_openlist_and_webdav() {
    use rust_lib_orbis::models::{ServerType, TransferDirection};
    use rust_lib_orbis::storage::openlist::OpenListProvider;
    use rust_lib_orbis::storage::webdav::WebDavProvider;
    use wiremock::matchers::body_bytes;

    let server = MockServer::start().await;
    let payload: Vec<u8> = (0..(96 * 1024_usize))
        .map(|i| u8::try_from((i * 29 + 5) % 251).unwrap())
        .collect();

    // OpenList PUT /api/fs/put with File-Path header.
    Mock::given(method("PUT"))
        .and(path("/api/fs/put"))
        .and(header("File-Path", "/Uploads/hello%20world.bin"))
        .and(body_bytes(payload.clone()))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200,
            "message": "success",
            "data": {}
        })))
        .mount(&server)
        .await;

    // WebDAV PUT /dav/hello%20world.bin.
    Mock::given(method("PUT"))
        .and(path("/dav/hello%20world.bin"))
        .and(body_bytes(payload.clone()))
        .respond_with(ResponseTemplate::new(201))
        .mount(&server)
        .await;

    let dir = tempfile::tempdir().unwrap();
    let local_file = dir.path().join("upload.bin");
    std::fs::write(&local_file, &payload).unwrap();

    let db = Arc::new(Database::open_in_memory().unwrap());
    let ol_cfg = stage2_server("s-up-ol", &server.uri());
    let mut wd_cfg = stage2_server("s-up-wd", &format!("{}/dav", server.uri()));
    wd_cfg.server_type = ServerType::WebDav;
    db.upsert_server(&ol_cfg).unwrap();
    db.upsert_server(&wd_cfg).unwrap();

    let manager = TransferManager::new(Arc::clone(&db), reqwest::Client::new());
    let mut rx = manager.subscribe();

    let ol_provider: Arc<dyn StorageProvider> =
        Arc::new(OpenListProvider::new(ol_cfg.clone()).unwrap());
    let ol_task = manager
        .enqueue_upload(
            &tokio::runtime::Handle::current(),
            &ol_cfg,
            ol_provider,
            local_file.to_string_lossy().to_string(),
            "/Uploads/hello world.bin".to_string(),
        )
        .unwrap();
    assert_eq!(ol_task.direction, TransferDirection::Upload);

    let mut ol_done = false;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    while tokio::time::Instant::now() < deadline {
        if let Ok(Ok(ev)) = tokio::time::timeout(Duration::from_millis(500), rx.recv()).await {
            if ev.task_id == ol_task.id && ev.status == TransferStatus::Completed {
                ol_done = true;
                break;
            }
        }
    }
    assert!(ol_done, "OpenList streaming upload did not complete");

    let wd_provider: Arc<dyn StorageProvider> =
        Arc::new(WebDavProvider::new(wd_cfg.clone()).unwrap());
    let wd_task = manager
        .enqueue_upload(
            &tokio::runtime::Handle::current(),
            &wd_cfg,
            wd_provider,
            local_file.to_string_lossy().to_string(),
            "/hello world.bin".to_string(),
        )
        .unwrap();

    let mut wd_done = false;
    let deadline2 = tokio::time::Instant::now() + Duration::from_secs(5);
    while tokio::time::Instant::now() < deadline2 {
        if let Ok(Ok(ev)) = tokio::time::timeout(Duration::from_millis(500), rx.recv()).await {
            if ev.task_id == wd_task.id && ev.status == TransferStatus::Completed {
                wd_done = true;
                break;
            }
        }
    }
    assert!(wd_done, "WebDAV streaming upload did not complete");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn transfer_manager_pause_preserves_part_and_speed_limit_throttles() {
    use rust_lib_orbis::transfer::manager::TransferConfig;
    use std::sync::atomic::AtomicUsize;

    let server = MockServer::start().await;
    let payload: Vec<u8> = (0..(128 * 1024_usize))
        .map(|i| u8::try_from((i * 11 + 3) % 251).unwrap())
        .collect();
    let range_calls = Arc::new(AtomicUsize::new(0));

    Mock::given(path("/throttled.bin"))
        .respond_with(RangeResponder {
            payload: payload.clone(),
            etag: "\"throttle-v1\"".to_string(),
            range_calls: Arc::clone(&range_calls),
            fail_429_first_n: 0,
        })
        .mount(&server)
        .await;

    let db = Arc::new(Database::open_in_memory().unwrap());
    let mut cfg = stage2_server("s-pause", &server.uri());
    cfg.max_concurrency = 2;
    db.upsert_server(&cfg).unwrap();

    let manager = TransferManager::with_config(
        Arc::clone(&db),
        reqwest::Client::new(),
        TransferConfig {
            min_chunk_size: 32 * 1024,
            stall_timeout: Duration::from_secs(5),
            max_chunk_retries: 3,
            base_backoff: Duration::from_millis(10),
            ..TransferConfig::default()
        },
    );
    // Throttle to 64 KiB/s so we have a clean window to pause mid-transfer.
    manager.set_speed_limit_bytes_per_sec(64 * 1024);
    assert_eq!(manager.speed_limit_bytes_per_sec(), 64 * 1024);

    let mut rx = manager.subscribe();
    let provider: Arc<dyn StorageProvider> = Arc::new(StubProvider {
        resolved: ResolvedStream {
            url: format!("{}/throttled.bin", server.uri()),
            headers: vec![],
            content_length: Some(i64::try_from(payload.len()).unwrap()),
            accept_ranges: true,
            expires_at: None,
        },
    });

    let dir = tempfile::tempdir().unwrap();
    let target = dir.path().join("throttled.bin");
    let started = tokio::time::Instant::now();
    let task = manager
        .enqueue_download(
            &tokio::runtime::Handle::current(),
            &cfg,
            Arc::clone(&provider),
            "/throttled.bin".to_string(),
            target.to_string_lossy().to_string(),
        )
        .unwrap();

    tokio::time::sleep(Duration::from_millis(120)).await;
    manager.pause_task(&task.id).unwrap();

    let mut saw_paused = false;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(3);
    while tokio::time::Instant::now() < deadline {
        if let Ok(Ok(ev)) = tokio::time::timeout(Duration::from_millis(250), rx.recv()).await {
            if ev.task_id == task.id && ev.status == TransferStatus::Paused {
                saw_paused = true;
                break;
            }
        }
    }
    assert!(saw_paused, "expected task to transition to Paused");
    assert!(
        std::path::Path::new(&part_path_for(&target.to_string_lossy())).exists(),
        "pause_task must preserve .part file for resume"
    );

    // Lift speed limit and resume to completion.
    manager.set_speed_limit_bytes_per_sec(0);
    manager
        .resume_download(&tokio::runtime::Handle::current(), &cfg, provider, &task.id)
        .unwrap();

    let mut completed = false;
    let deadline2 = tokio::time::Instant::now() + Duration::from_secs(5);
    while tokio::time::Instant::now() < deadline2 {
        if let Ok(Ok(ev)) = tokio::time::timeout(Duration::from_millis(250), rx.recv()).await {
            if ev.task_id == task.id && ev.status == TransferStatus::Completed {
                completed = true;
                break;
            }
        }
    }
    assert!(completed, "resumed task did not complete");
    assert!(started.elapsed() >= Duration::from_millis(120));
    assert_eq!(std::fs::read(&target).unwrap(), payload);
}

// ---------------------------------------------------------------- Sprint H1 Hardening Tests

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn proxy_open_ended_range_triggers_concurrent_read_ahead() {
    use axum::extract::State;
    use axum::http::{HeaderMap, HeaderValue, StatusCode};
    use axum::response::{IntoResponse, Response};
    use axum::routing::get;
    use axum::Router;
    use rust_lib_orbis::proxy::ProxyConfig;
    use std::sync::atomic::{AtomicUsize, Ordering};

    // 6 blocks of 32 KiB = 192 KiB.
    let payload: Arc<Vec<u8>> = Arc::new(
        (0..(6 * 32 * 1024_usize))
            .map(|i| u8::try_from((i * 19 + 7) % 251).unwrap())
            .collect(),
    );
    let max_concurrent = Arc::new(AtomicUsize::new(0));
    let active_now = Arc::new(AtomicUsize::new(0));
    let total_calls = Arc::new(AtomicUsize::new(0));

    #[derive(Clone)]
    struct UpstreamState {
        payload: Arc<Vec<u8>>,
        active: Arc<AtomicUsize>,
        max_concurrent: Arc<AtomicUsize>,
        total_calls: Arc<AtomicUsize>,
    }

    async fn serve_remux(State(st): State<UpstreamState>, headers: HeaderMap) -> Response {
        st.total_calls.fetch_add(1, Ordering::SeqCst);
        let cur = st.active.fetch_add(1, Ordering::SeqCst) + 1;
        let _ = st.max_concurrent.fetch_max(cur, Ordering::SeqCst);
        tokio::time::sleep(Duration::from_millis(60)).await;
        st.active.fetch_sub(1, Ordering::SeqCst);

        let range = headers
            .get(axum::http::header::RANGE)
            .and_then(|v| v.to_str().ok())
            .unwrap_or("bytes=0-");
        let spec = range.trim_start_matches("bytes=");
        let (s, e) = spec.split_once('-').unwrap();
        let start: usize = s.parse().unwrap();
        let end: usize = if e.is_empty() {
            st.payload.len() - 1
        } else {
            e.parse::<usize>().unwrap().min(st.payload.len() - 1)
        };
        let slice = st.payload[start..=end].to_vec();
        let mut resp = Response::new(axum::body::Body::from(slice));
        *resp.status_mut() = StatusCode::PARTIAL_CONTENT;
        resp.headers_mut().insert(
            axum::http::header::ACCEPT_RANGES,
            HeaderValue::from_static("bytes"),
        );
        resp.headers_mut().insert(
            axum::http::header::CONTENT_RANGE,
            HeaderValue::from_str(&format!("bytes {start}-{end}/{}", st.payload.len())).unwrap(),
        );
        resp.headers_mut().insert(
            axum::http::header::CONTENT_TYPE,
            HeaderValue::from_static("video/x-matroska"),
        );
        resp.into_response()
    }

    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let upstream_port = listener.local_addr().unwrap().port();
    let app = Router::new()
        .route("/remux.mkv", get(serve_remux))
        .with_state(UpstreamState {
            payload: Arc::clone(&payload),
            active: Arc::clone(&active_now),
            max_concurrent: Arc::clone(&max_concurrent),
            total_calls: Arc::clone(&total_calls),
        });
    let server_task = tokio::spawn(async move {
        let _ = axum::serve(listener, app).await;
    });

    let cfg = ProxyConfig {
        block_size: 32 * 1024,
        max_cache_bytes: 256 * 1024,
        read_ahead_blocks: 3,
        max_redirects: 3,
    };
    let proxy = LocalProxyServer::start_with_client_and_config(
        &tokio::runtime::Handle::current(),
        reqwest::Client::new(),
        cfg,
    )
    .await
    .unwrap();
    let url = proxy
        .register_stream(ResolvedStream {
            url: format!("http://127.0.0.1:{upstream_port}/remux.mkv"),
            headers: vec![],
            content_length: Some(i64::try_from(payload.len()).unwrap()),
            accept_ranges: true,
            expires_at: None,
        })
        .await;

    // Real video players send open-ended `Range: bytes=0-`!
    let resp = http_client()
        .get(&url)
        .header(reqwest::header::RANGE, "bytes=0-")
        .send()
        .await
        .unwrap();
    assert_eq!(resp.status().as_u16(), 206);
    let body = resp.bytes().await.unwrap();
    server_task.abort();

    assert_eq!(body.as_ref(), payload.as_slice());
    assert!(
        max_concurrent.load(Ordering::SeqCst) >= 3,
        "expected open-ended Range: bytes=0- to trigger concurrent read-ahead (max_concurrent={})",
        max_concurrent.load(Ordering::SeqCst)
    );
    assert_eq!(total_calls.load(Ordering::SeqCst), 6);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn proxy_strips_authorization_on_cross_origin_302_but_keeps_referer() {
    let origin_a = MockServer::start().await;
    let origin_b = MockServer::start().await;
    let payload = b"cdn-stream-payload-ok".to_vec();

    // Origin A redirects to Origin B (different port = different origin).
    Mock::given(method("GET"))
        .and(path("/dav/video.mp4"))
        .and(header("Authorization", "Basic c2VjcmV0OnBhc3M="))
        .respond_with(
            ResponseTemplate::new(302)
                .insert_header("Location", format!("{}/signed/video.mp4", origin_b.uri())),
        )
        .mount(&origin_a)
        .await;

    // Origin B asserts Authorization was STRIPPED while Referer survived!
    struct CrossOriginCheck {
        payload: Vec<u8>,
    }
    impl wiremock::Respond for CrossOriginCheck {
        fn respond(&self, request: &wiremock::Request) -> ResponseTemplate {
            if request.headers.get("authorization").is_some() {
                return ResponseTemplate::new(400)
                    .set_body_string("LEAKED Authorization across origin!");
            }
            let referer = request
                .headers
                .get("referer")
                .and_then(|v| v.to_str().ok())
                .unwrap_or("");
            if referer != "https://pan.example.com/" {
                return ResponseTemplate::new(403).set_body_string("missing Referer");
            }
            ResponseTemplate::new(200)
                .insert_header("Content-Type", "video/mp4")
                .set_body_bytes(self.payload.clone())
        }
    }

    Mock::given(method("GET"))
        .and(path("/signed/video.mp4"))
        .respond_with(CrossOriginCheck {
            payload: payload.clone(),
        })
        .mount(&origin_b)
        .await;

    let proxy = LocalProxyServer::start(&tokio::runtime::Handle::current())
        .await
        .unwrap();
    let url = proxy
        .register_stream(ResolvedStream {
            url: format!("{}/dav/video.mp4", origin_a.uri()),
            headers: vec![
                HeaderPair {
                    name: "Authorization".to_string(),
                    value: "Basic c2VjcmV0OnBhc3M=".to_string(),
                },
                HeaderPair {
                    name: "Referer".to_string(),
                    value: "https://pan.example.com/".to_string(),
                },
            ],
            content_length: Some(i64::try_from(payload.len()).unwrap()),
            accept_ranges: true,
            expires_at: None,
        })
        .await;

    let resp = http_client().get(&url).send().await.unwrap();
    assert_eq!(resp.status().as_u16(), 200);
    assert_eq!(resp.bytes().await.unwrap().as_ref(), payload.as_slice());
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn proxy_passthrough_artwork_does_not_evict_active_media_session() {
    let upstream = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/movie.mkv"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(b"movie-alive".to_vec()))
        .mount(&upstream)
        .await;

    let proxy = LocalProxyServer::start(&tokio::runtime::Handle::current())
        .await
        .unwrap();
    let media_url = proxy
        .register_stream(ResolvedStream {
            url: format!("{}/movie.mkv", upstream.uri()),
            headers: vec![],
            content_length: Some(11),
            accept_ranges: true,
            expires_at: None,
        })
        .await;

    // Register 300 passthrough image/thumbnail sessions (> MAX_PASSTHROUGH_SESSIONS=256).
    for i in 0..300 {
        let _ = proxy
            .register_passthrough_stream(
                ResolvedStream {
                    url: format!("{}/img_{i}.jpg", upstream.uri()),
                    headers: vec![],
                    content_length: Some(1024),
                    accept_ranges: true,
                    expires_at: None,
                },
                None,
                false,
            )
            .await;
    }

    assert_eq!(proxy.media_session_count().await, 1);
    let resp = http_client().get(&media_url).send().await.unwrap();
    assert_eq!(resp.status().as_u16(), 200);
    assert_eq!(resp.bytes().await.unwrap().as_ref(), b"movie-alive");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn proxy_concurrent_same_block_no_deadlock_on_cancel() {
    use rust_lib_orbis::proxy::ProxyConfig;

    let upstream = MockServer::start().await;
    let payload: Vec<u8> = (0..(96 * 1024_usize))
        .map(|i| u8::try_from(i % 251).unwrap())
        .collect();
    Mock::given(method("GET"))
        .and(path("/shared.mkv"))
        .respond_with(
            ResponseTemplate::new(206)
                .set_delay(Duration::from_millis(60))
                .insert_header("Accept-Ranges", "bytes")
                .insert_header("Content-Range", format!("bytes 0-32767/{}", payload.len()))
                .set_body_bytes(payload[0..32768].to_vec()),
        )
        .mount(&upstream)
        .await;

    let cfg = ProxyConfig {
        block_size: 32 * 1024,
        max_cache_bytes: 128 * 1024,
        read_ahead_blocks: 0,
        max_redirects: 2,
    };
    let proxy = LocalProxyServer::start_with_client_and_config(
        &tokio::runtime::Handle::current(),
        reqwest::Client::new(),
        cfg,
    )
    .await
    .unwrap();
    let url = proxy
        .register_stream(ResolvedStream {
            url: format!("{}/shared.mkv", upstream.uri()),
            headers: vec![],
            content_length: Some(i64::try_from(payload.len()).unwrap()),
            accept_ranges: true,
            expires_at: None,
        })
        .await;

    // Launch 6 concurrent requests for block 0; abort the first one mid-flight.
    let first_url = url.clone();
    let victim = tokio::spawn(async move {
        let _ = http_client()
            .get(&first_url)
            .header(reqwest::header::RANGE, "bytes=0-1023")
            .send()
            .await;
    });
    tokio::time::sleep(Duration::from_millis(10)).await;
    victim.abort();

    let mut handles = Vec::new();
    for _ in 0..5 {
        let u = url.clone();
        handles.push(tokio::spawn(async move {
            let r = http_client()
                .get(&u)
                .header(reqwest::header::RANGE, "bytes=0-1023")
                .send()
                .await
                .unwrap();
            assert_eq!(r.status().as_u16(), 206);
            r.bytes().await.unwrap()
        }));
    }

    let joined = tokio::time::timeout(Duration::from_secs(5), async {
        for h in handles {
            let bytes = h.await.unwrap();
            assert_eq!(bytes.as_ref(), &payload[0..1024]);
        }
    })
    .await;
    assert!(
        joined.is_ok(),
        "concurrent waiters must never deadlock on cancel"
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn resume_task_on_upload_reuploads_instead_of_downloading() {
    use rust_lib_orbis::models::{TransferDirection, TransferTask};
    use rust_lib_orbis::storage::openlist::OpenListProvider;

    let server = MockServer::start().await;
    let payload = b"resumed-upload-bytes".to_vec();
    Mock::given(method("PUT"))
        .and(path("/api/fs/put"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200, "message": "success", "data": {}
        })))
        .mount(&server)
        .await;

    let dir = tempfile::tempdir().unwrap();
    let local = dir.path().join("up.bin");
    std::fs::write(&local, &payload).unwrap();

    let db = Arc::new(Database::open_in_memory().unwrap());
    let cfg = stage2_server("s-up-resume", &server.uri());
    db.upsert_server(&cfg).unwrap();

    let failed_upload = TransferTask {
        id: "up-1".to_string(),
        server_id: cfg.id.clone(),
        direction: TransferDirection::Upload,
        remote_path: "/up.bin".to_string(),
        local_path: local.to_string_lossy().to_string(),
        file_name: "up.bin".to_string(),
        total_bytes: i64::try_from(payload.len()).unwrap(),
        transferred_bytes: 0,
        status: TransferStatus::Failed,
        error_code: Some(CoreErrorCode::Network),
        error_message: Some("timeout".to_string()),
        etag: None,
        created_at: 1,
        updated_at: 1,
    };
    db.upsert_transfer_task(&failed_upload).unwrap();

    let manager = TransferManager::new(Arc::clone(&db), reqwest::Client::new());
    let mut rx = manager.subscribe();
    let provider: Arc<dyn StorageProvider> = Arc::new(OpenListProvider::new(cfg.clone()).unwrap());

    manager
        .resume_task(&tokio::runtime::Handle::current(), &cfg, provider, "up-1")
        .unwrap();

    let mut done = false;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    while tokio::time::Instant::now() < deadline {
        if let Ok(Ok(ev)) = tokio::time::timeout(Duration::from_millis(250), rx.recv()).await {
            if ev.task_id == "up-1" && ev.status == TransferStatus::Completed {
                done = true;
                break;
            }
        }
    }
    assert!(
        done,
        "resumed upload task must complete via PUT, not fail trying to download"
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn buffered_multichunk_download_preserves_exact_bytes_across_256k_flushes() {
    use rust_lib_orbis::transfer::manager::TransferConfig;
    use wiremock::Respond;

    struct RangeFileResponder {
        data: Arc<Vec<u8>>,
    }

    impl Respond for RangeFileResponder {
        fn respond(&self, req: &wiremock::Request) -> ResponseTemplate {
            if let Some(range) = req.headers.get("range").and_then(|v| v.to_str().ok()) {
                if let Some(spec) = range.strip_prefix("bytes=") {
                    if let Some((s, e)) = spec.split_once('-') {
                        if let (Ok(start), Ok(end)) = (s.parse::<usize>(), e.parse::<usize>()) {
                            let end = end.min(self.data.len() - 1);
                            let slice = self.data[start..=end].to_vec();
                            return ResponseTemplate::new(206)
                                .insert_header("accept-ranges", "bytes")
                                .insert_header(
                                    "content-range",
                                    format!("bytes {start}-{end}/{}", self.data.len()).as_str(),
                                )
                                .set_body_bytes(slice);
                        }
                    }
                }
            }
            ResponseTemplate::new(200)
                .insert_header("accept-ranges", "bytes")
                .set_body_bytes((*self.data).clone())
        }
    }

    // 700 KiB payload (> 2 * 256 KiB flush threshold + partial tail) split over multiple chunks.
    let payload: Vec<u8> = (0..(700 * 1024_usize))
        .map(|i| u8::try_from((i * 31 + 17) & 0xFF).unwrap())
        .collect();
    let upstream = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/large.bin"))
        .respond_with(RangeFileResponder {
            data: Arc::new(payload.clone()),
        })
        .mount(&upstream)
        .await;

    let db = Arc::new(Database::open_in_memory().unwrap());
    let cfg = server_config("srv-buf");
    db.upsert_server(&cfg).unwrap();

    let manager = TransferManager::with_config(
        Arc::clone(&db),
        http_client(),
        TransferConfig {
            min_chunk_size: 300 * 1024, // Multi-chunk >= 2 chunks -> exercises 256 KiB flush + partial tail flush
            ..TransferConfig::default()
        },
    );
    let provider: Arc<dyn StorageProvider> = Arc::new(StubProvider {
        resolved: ResolvedStream {
            url: format!("{}/large.bin", upstream.uri()),
            headers: vec![],
            content_length: Some(i64::try_from(payload.len()).unwrap()),
            accept_ranges: true,
            expires_at: None,
        },
    });

    let dir = tempfile::tempdir().unwrap();
    let local = dir.path().join("large.bin");
    let task = manager
        .enqueue_download(
            &tokio::runtime::Handle::current(),
            &cfg,
            provider,
            "/large.bin".to_string(),
            local.to_string_lossy().to_string(),
        )
        .unwrap();

    let deadline = tokio::time::Instant::now() + Duration::from_secs(10);
    let mut final_status = TransferStatus::Pending;
    while tokio::time::Instant::now() < deadline {
        final_status = db.get_transfer_task(&task.id).unwrap().unwrap().status;
        if final_status.is_terminal() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
    assert_eq!(final_status, TransferStatus::Completed);
    let downloaded = std::fs::read(&local).unwrap();
    assert_eq!(downloaded.len(), payload.len());
    assert_eq!(downloaded, payload);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn transfer_manager_enforces_global_max_concurrent_tasks_cap() {
    use axum::{extract::State, routing::get, Router};
    use rust_lib_orbis::transfer::manager::TransferConfig;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use tokio::net::TcpListener;
    use tokio::sync::Barrier;

    #[derive(Clone)]
    struct CapState {
        in_flight: Arc<AtomicUsize>,
        peak: Arc<AtomicUsize>,
        wave1_barrier: Arc<Barrier>,
        wave2_barrier: Arc<Barrier>,
        seq: Arc<AtomicUsize>,
    }

    async fn serve_probe(State(st): State<CapState>) -> Vec<u8> {
        let cur = st.in_flight.fetch_add(1, Ordering::SeqCst) + 1;
        st.peak.fetch_max(cur, Ordering::SeqCst);
        let idx = st.seq.fetch_add(1, Ordering::SeqCst);
        // Deterministic synchronization: each wave of 2 concurrent downloads meets at a barrier
        // (zero arbitrary sleeps, guaranteed to exercise full cap=2 concurrency without exceeding it).
        if idx < 2 {
            st.wave1_barrier.wait().await;
        } else {
            st.wave2_barrier.wait().await;
        }
        st.in_flight.fetch_sub(1, Ordering::SeqCst);
        vec![0x42u8; 4096]
    }

    let in_flight = Arc::new(AtomicUsize::new(0));
    let peak = Arc::new(AtomicUsize::new(0));
    let app = Router::new()
        .route("/{name}", get(serve_probe))
        .with_state(CapState {
            in_flight: Arc::clone(&in_flight),
            peak: Arc::clone(&peak),
            wave1_barrier: Arc::new(Barrier::new(2)),
            wave2_barrier: Arc::new(Barrier::new(2)),
            seq: Arc::new(AtomicUsize::new(0)),
        });
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let server_task = tokio::spawn(async move {
        let _ = axum::serve(listener, app).await;
    });

    let db = Arc::new(Database::open_in_memory().unwrap());
    let cfg = server_config("srv-cap");
    db.upsert_server(&cfg).unwrap();

    let manager = TransferManager::with_config(
        Arc::clone(&db),
        http_client(),
        TransferConfig {
            max_concurrent_tasks: 2,
            ..TransferConfig::default()
        },
    );

    let mut rx = manager.subscribe();
    let dir = tempfile::tempdir().unwrap();
    let mut ids = std::collections::HashSet::new();
    for i in 0..4 {
        let provider: Arc<dyn StorageProvider> = Arc::new(StubProvider {
            resolved: ResolvedStream {
                url: format!("http://{addr}/file-{i}.bin"),
                headers: vec![],
                content_length: None,
                accept_ranges: false,
                expires_at: None,
            },
        });
        let local = dir.path().join(format!("file-{i}.bin"));
        let task = manager
            .enqueue_download(
                &tokio::runtime::Handle::current(),
                &cfg,
                provider,
                format!("/file-{i}.bin"),
                local.to_string_lossy().to_string(),
            )
            .unwrap();
        ids.insert(task.id);
    }

    let mut remaining = ids.clone();
    let waited = tokio::time::timeout(Duration::from_secs(10), async {
        while !remaining.is_empty() {
            if let Ok(ev) = rx.recv().await {
                if ev.status == TransferStatus::Completed {
                    remaining.remove(&ev.task_id);
                }
            }
        }
    })
    .await;
    server_task.abort();
    assert!(waited.is_ok(), "all 4 downloads must complete cleanly");

    for id in &ids {
        assert_eq!(
            db.get_transfer_task(id).unwrap().unwrap().status,
            TransferStatus::Completed
        );
    }
    assert_eq!(
        peak.load(Ordering::SeqCst),
        2,
        "peak concurrent tasks must be capped at exactly 2"
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn proxy_caps_streaming_read_when_upstream_ignores_range_with_200_ok() {
    use axum::{body::Body, routing::get, Router};
    use futures_util::stream;
    use tokio::net::TcpListener;

    // Simulate a rogue/non-range upstream that responds 200 OK with an infinite stream
    // when asked for `Range: bytes=0-...`. Without streaming truncation, `resp.bytes().await`
    // would OOM or hang forever.
    let app = Router::new().route(
        "/huge.mkv",
        get(|| async {
            let chunk = bytes::Bytes::from(vec![0x5Au8; 64 * 1024]);
            let infinite = stream::repeat_with(move || Ok::<_, std::io::Error>(chunk.clone()));
            axum::response::Response::builder()
                .status(200)
                .header("Content-Type", "video/x-matroska")
                .body(Body::from_stream(infinite))
                .unwrap()
        }),
    );
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let server_task = tokio::spawn(async move {
        let _ = axum::serve(listener, app).await;
    });

    let proxy = LocalProxyServer::start(&tokio::runtime::Handle::current())
        .await
        .unwrap();
    let url = proxy
        .register_stream(ResolvedStream {
            url: format!("http://{addr}/huge.mkv"),
            headers: vec![],
            content_length: Some(100 * 1024 * 1024),
            accept_ranges: true,
            expires_at: None,
        })
        .await;

    let resp = tokio::time::timeout(
        Duration::from_secs(5),
        http_client()
            .get(&url)
            .header("Range", "bytes=0-1023")
            .send(),
    )
    .await
    .expect("proxy must not hang buffering infinite 200 OK stream")
    .unwrap();
    assert_eq!(resp.status().as_u16(), 206);
    let body = resp.bytes().await.unwrap();
    assert_eq!(body.len(), 1024);
    assert!(body.iter().all(|&b| b == 0x5A));
    server_task.abort();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn single_stream_rejects_premature_eof_and_preserves_remote_source_on_move() {
    use std::sync::atomic::{AtomicUsize, Ordering};
    use tokio::io::AsyncWriteExt;
    use tokio::net::TcpListener;

    // Raw TCP listener that promises Content-Length: 4096 but closes the socket after 100 bytes.
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let tcp_task = tokio::spawn(async move {
        while let Ok((mut stream, _)) = listener.accept().await {
            let mut req_buf = [0u8; 512];
            let _ = tokio::io::AsyncReadExt::read(&mut stream, &mut req_buf).await;
            let header = "HTTP/1.1 200 OK\r\nContent-Length: 4096\r\nConnection: close\r\n\r\n";
            let _ = stream.write_all(header.as_bytes()).await;
            let _ = stream.write_all(&[0xABu8; 100]).await;
            let _ = stream.shutdown().await;
        }
    });

    struct CountingDeleteProvider {
        resolved: ResolvedStream,
        delete_calls: Arc<AtomicUsize>,
    }

    #[async_trait]
    impl StorageProvider for CountingDeleteProvider {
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
            path: &str,
            _password: Option<&str>,
        ) -> rust_lib_orbis::error::CoreResult<FileEntry> {
            Ok(FileEntry {
                name: path.into(),
                path: path.into(),
                is_dir: false,
                size: 4096,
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
        async fn rename(
            &self,
            _path: &str,
            _new_name: &str,
        ) -> rust_lib_orbis::error::CoreResult<()> {
            Ok(())
        }
        async fn delete(
            &self,
            _dir_path: &str,
            _names: &[String],
        ) -> rust_lib_orbis::error::CoreResult<()> {
            self.delete_calls.fetch_add(1, Ordering::SeqCst);
            Ok(())
        }
    }

    let db = Arc::new(Database::open_in_memory().unwrap());
    let cfg = server_config("srv-eof");
    db.upsert_server(&cfg).unwrap();
    let manager = TransferManager::new(Arc::clone(&db), http_client());
    let mut rx = manager.subscribe();

    let delete_calls = Arc::new(AtomicUsize::new(0));
    let provider: Arc<dyn StorageProvider> = Arc::new(CountingDeleteProvider {
        resolved: ResolvedStream {
            url: format!("http://{addr}/truncated.bin"),
            headers: vec![],
            content_length: Some(4096),
            accept_ranges: false,
            expires_at: None,
        },
        delete_calls: Arc::clone(&delete_calls),
    });

    let dir = tempfile::tempdir().unwrap();
    let target = dir.path().join("truncated.bin");
    let task = manager
        .enqueue_download_with_options(
            &tokio::runtime::Handle::current(),
            &cfg,
            provider,
            "/truncated.bin".to_string(),
            target.to_string_lossy().to_string(),
            true,
        )
        .unwrap();

    let mut final_status = TransferStatus::Pending;
    let _ = tokio::time::timeout(Duration::from_secs(5), async {
        while let Ok(ev) = rx.recv().await {
            if ev.task_id == task.id && ev.status.is_terminal() {
                final_status = ev.status;
                break;
            }
        }
    })
    .await;
    tcp_task.abort();

    assert_eq!(
        final_status,
        TransferStatus::Failed,
        "premature EOF must fail instead of silently finalizing a truncated file"
    );
    assert!(
        !target.exists(),
        "truncated .part must never be renamed to final target path"
    );
    assert_eq!(
        delete_calls.load(Ordering::SeqCst),
        0,
        "source file must NEVER be deleted on truncated Cut+Paste download"
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn proxy_shutdown_stops_listener_and_rejects_requests() {
    let runtime = tokio::runtime::Handle::current();
    let proxy = LocalProxyServer::start(&runtime).await.unwrap();
    let probe_url = format!(
        "http://127.0.0.1:{}/stream/{}/00000000000000000000000000000000",
        proxy.port(),
        proxy.access_token()
    );
    assert_eq!(
        http_client()
            .get(&probe_url)
            .send()
            .await
            .unwrap()
            .status()
            .as_u16(),
        404
    );
    proxy.shutdown();
    let mut refused = false;
    for _ in 0..20 {
        if http_client().get(&probe_url).send().await.is_err() {
            refused = true;
            break;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    assert!(refused, "proxy listener must close after shutdown()");
}
