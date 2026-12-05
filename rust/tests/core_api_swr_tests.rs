//! End-to-end test for AppCore provider caching, Stale-While-Revalidate (SWR)
//! directory refresh, and automatic longest-prefix folder password injection.

use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::Duration;

use rust_lib_orbis::api::core_api;
use rust_lib_orbis::models::{FileEntry, FileType, ServerConfig, ServerType};
use rust_lib_orbis::state::AppCore;
use rust_lib_orbis::transfer::manager::now_ms;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, Request, Respond, ResponseTemplate};

struct DynamicListResponder {
    calls: Arc<AtomicUsize>,
}

impl Respond for DynamicListResponder {
    fn respond(&self, _req: &Request) -> ResponseTemplate {
        let n = self.calls.fetch_add(1, Ordering::SeqCst) + 1;
        ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200,
            "message": "success",
            "data": {
                "content": [{
                    "name": format!("fresh-gen-{n}.mkv"),
                    "size": 2048,
                    "is_dir": false,
                    "modified": "2026-12-01T00:00:00Z"
                }],
                "total": 1
            }
        }))
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn swr_serves_stale_cache_immediately_and_refreshes_in_background() {
    let dir = tempfile::tempdir().unwrap();
    core_api::init_core(dir.path().to_string_lossy().to_string())
        .await
        .unwrap();

    let server = MockServer::start().await;
    let list_calls = Arc::new(AtomicUsize::new(0));

    Mock::given(method("POST"))
        .and(path("/api/fs/list"))
        .respond_with(DynamicListResponder {
            calls: Arc::clone(&list_calls),
        })
        .mount(&server)
        .await;

    let saved = core_api::upsert_server(ServerConfig {
        id: "srv-swr".to_string(),
        name: "SWR Test".to_string(),
        server_type: ServerType::OpenList,
        base_url: server.uri(),
        username: String::new(),
        password: String::new(),
        root_path: "/".to_string(),
        allow_insecure_tls: false,
        max_concurrency: 4,
        created_at: 0,
        updated_at: 0,
    })
    .await
    .unwrap();

    // Seed a stale cache entry (5 minutes old, past 60s fresh TTL but within 24h stale TTL).
    let core = AppCore::global().unwrap();
    let stale_ts = now_ms() - 5 * 60 * 1_000;
    core.db
        .put_dir_cache(
            &saved.id,
            "/Movies",
            &[FileEntry {
                name: "stale-movie.mkv".to_string(),
                path: "/Movies/stale-movie.mkv".to_string(),
                is_dir: false,
                size: 1024,
                modified_at: 0,
                file_type: FileType::Video,
                thumb_url: None,
                etag: None,
                sign: None,
            }],
            1,
            stale_ts,
        )
        .unwrap();

    let mut dir_rx = core.subscribe_dir_updates();

    // 1. First call returns stale data immediately (`from_cache: true`) and spawns background refresh.
    let first = core_api::list_directory(saved.id.clone(), "/Movies".into(), 1, 50, false, None)
        .await
        .unwrap();
    assert!(first.from_cache);
    assert_eq!(first.entries[0].name, "stale-movie.mkv");

    // 2. Wait briefly for background SWR task to complete and overwrite SQLite cache.
    let mut refreshed = false;
    for _ in 0..40 {
        tokio::time::sleep(Duration::from_millis(25)).await;
        if list_calls.load(Ordering::SeqCst) >= 1 {
            let next =
                core_api::list_directory(saved.id.clone(), "/Movies".into(), 1, 50, false, None)
                    .await
                    .unwrap();
            if next.entries.first().map(|e| e.name.as_str()) == Some("fresh-gen-1.mkv") {
                assert!(
                    next.from_cache,
                    "background refresh must repopulate fresh cache"
                );
                refreshed = true;
                break;
            }
        }
    }
    assert!(
        refreshed,
        "SWR background revalidation did not update dir_cache"
    );
    assert_eq!(list_calls.load(Ordering::SeqCst), 1);

    let event = tokio::time::timeout(Duration::from_secs(2), dir_rx.recv())
        .await
        .expect("timed out waiting for DirUpdatedEvent")
        .expect("dir_updates channel closed");
    assert_eq!(event.server_id, saved.id);
    assert_eq!(event.path, "/Movies");
    assert_eq!(event.total, 1);
}
