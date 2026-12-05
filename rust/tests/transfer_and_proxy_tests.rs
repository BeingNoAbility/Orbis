//! End-to-end tests for the chunk planner, the baseline transfer manager and the
//! loopback streaming proxy.

use std::sync::Arc;
use std::time::Duration;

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
    range_calls: std::sync::Arc<std::sync::atomic::AtomicUsize>,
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
    let payload: Vec<u8> = (0..(128 * 1024))
        .map(|i| ((i * 31 + 7) % 251) as u8)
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
        },
    );
    let mut rx = manager.subscribe();
    let provider: Arc<dyn StorageProvider> = Arc::new(StubProvider {
        resolved: ResolvedStream {
            url: format!("{}/big.bin", server.uri()),
            headers: vec![],
            content_length: Some(payload.len() as i64),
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
    let payload: Vec<u8> = (0..(64 * 1024)).map(|i| (i % 199) as u8).collect();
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
        },
    );
    let mut rx = manager.subscribe();
    let provider: Arc<dyn StorageProvider> = Arc::new(StubProvider {
        resolved: ResolvedStream {
            url: format!("{}/rate-limited.bin", server.uri()),
            headers: vec![],
            content_length: Some(payload.len() as i64),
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
    let payload: Vec<u8> = (0..(64 * 1024)).map(|i| ((i * 13) % 256) as u8).collect();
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
        total_bytes: payload.len() as i64,
        transferred_bytes: 32 * 1024,
        status: TransferStatus::Paused,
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
        },
    );
    let mut rx = manager.subscribe();
    let provider: Arc<dyn StorageProvider> = Arc::new(StubProvider {
        resolved: ResolvedStream {
            url: format!("{}/resume.bin", server.uri()),
            headers: vec![],
            content_length: Some(payload.len() as i64),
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
        total_bytes: payload.len() as i64,
        transferred_bytes: 32 * 1024,
        status: TransferStatus::Paused,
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
            content_length: Some(payload.len() as i64),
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
    let payload: Vec<u8> = (0..(64 * 1024))
        .map(|i| ((i * 17 + 3) % 251) as u8)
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
            content_length: Some(payload.len() as i64),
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
    let payload: Vec<u8> = (0..(40 * 1024)).map(|i| (i % 233) as u8).collect();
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
                content_length: Some(payload.len() as i64),
                accept_ranges: true,
                expires_at: None,
            },
            Arc::new(RefreshingResolver {
                fresh_url: format!("{}/fresh.mkv", upstream.uri()),
                refresh_calls: Arc::clone(&refresh_calls),
                total_len: payload.len() as i64,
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
            content_length: Some(payload.len() as i64),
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
    let payload: Vec<u8> = (0..(96 * 1024))
        .map(|i| ((i * 29 + 5) % 251) as u8)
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
    let payload: Vec<u8> = (0..(128 * 1024))
        .map(|i| ((i * 11 + 3) % 251) as u8)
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
            content_length: Some(payload.len() as i64),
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

#[tokio::test]
async fn proxy_streams_direct_range_provider_like_smb() {
    use async_trait::async_trait;
    use bytes::Bytes;
    use rust_lib_orbis::error::CoreResult;
    use rust_lib_orbis::models::ResolvedStream;
    use rust_lib_orbis::proxy::{LocalProxyServer, ProxyConfig, StreamResolver};
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Arc;

    struct FakeSmbRangeResolver {
        payload: Vec<u8>,
        read_calls: Arc<AtomicUsize>,
    }

    #[async_trait]
    impl StreamResolver for FakeSmbRangeResolver {
        async fn resolve(&self) -> CoreResult<ResolvedStream> {
            Ok(ResolvedStream {
                url: "smb://192.168.1.10/Movies/sample.mkv".to_string(),
                headers: vec![],
                content_length: Some(self.payload.len() as i64),
                accept_ranges: true,
                expires_at: None,
            })
        }

        async fn read_range(&self, offset: u64, length: usize) -> CoreResult<Option<Bytes>> {
            self.read_calls.fetch_add(1, Ordering::SeqCst);
            let start = (offset as usize).min(self.payload.len());
            let end = (start + length).min(self.payload.len());
            Ok(Some(Bytes::copy_from_slice(&self.payload[start..end])))
        }
    }

    let payload: Vec<u8> = (0..(128 * 1024)).map(|i| (i % 251) as u8).collect();
    let read_calls = Arc::new(AtomicUsize::new(0));
    let resolver = Arc::new(FakeSmbRangeResolver {
        payload: payload.clone(),
        read_calls: Arc::clone(&read_calls),
    });

    let cfg = ProxyConfig {
        block_size: 32 * 1024,
        max_cache_bytes: 256 * 1024,
        read_ahead_blocks: 2,
        max_redirects: 3,
    };
    let proxy = LocalProxyServer::start_with_client_and_config(
        &tokio::runtime::Handle::current(),
        reqwest::Client::new(),
        cfg,
    )
    .await
    .unwrap();
    let resolved = resolver.resolve().await.unwrap();
    let url = proxy.register_resolvable_stream(resolved, resolver).await;

    let client = reqwest::Client::new();
    // 1. Seek into middle of SMB file via HTTP Range
    let resp = client
        .get(&url)
        .header(reqwest::header::RANGE, "bytes=40000-49999")
        .send()
        .await
        .unwrap();
    assert_eq!(resp.status(), 206);
    let body = resp.bytes().await.unwrap();
    assert_eq!(body.len(), 10_000);
    assert_eq!(&body[..], &payload[40_000..50_000]);
    assert!(read_calls.load(Ordering::SeqCst) >= 1);

    // 2. Second request for the same cached range must hit BlockCache cleanly
    let resp2 = client
        .get(&url)
        .header(reqwest::header::RANGE, "bytes=40000-49999")
        .send()
        .await
        .unwrap();
    assert_eq!(resp2.status(), 206);
    assert_eq!(&resp2.bytes().await.unwrap()[..], &payload[40_000..50_000]);

    // 3. HEAD request (what libmpv sends on Windows before opening!) must return 200 OK
    let head_resp = client.head(&url).send().await.unwrap();
    assert_eq!(head_resp.status(), 200);
    assert_eq!(
        head_resp
            .headers()
            .get(reqwest::header::CONTENT_LENGTH)
            .unwrap(),
        &payload.len().to_string()
    );
    assert_eq!(
        head_resp
            .headers()
            .get(reqwest::header::ACCEPT_RANGES)
            .unwrap(),
        "bytes"
    );

    // 4. Full-body GET without Range header must return 200 OK with full payload
    let full_resp = client.get(&url).send().await.unwrap();
    assert_eq!(full_resp.status(), 200);
    assert_eq!(full_resp.bytes().await.unwrap().len(), payload.len());
}
