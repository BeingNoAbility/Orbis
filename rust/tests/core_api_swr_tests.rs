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

    // 3. Folder cover cache invalidation on parent manual refresh:
    //    Child `/Movies/Dune` initially has no cover (cached in both SQLite dir_cache & cover_misses).
    //    Once `folder.jpg` is added and parent `/Movies` is refreshed (`refresh: true`),
    //    `resolve_folder_cover("/Movies/Dune")` must immediately discover the new cover
    //    without requiring manual `clear_dir_cache()`.
    let cover_server = MockServer::start().await;
    let has_cover = Arc::new(std::sync::atomic::AtomicBool::new(false));
    struct CoverListResponder {
        has_cover: Arc<std::sync::atomic::AtomicBool>,
    }
    impl Respond for CoverListResponder {
        fn respond(&self, req: &Request) -> ResponseTemplate {
            let body: serde_json::Value =
                serde_json::from_slice(&req.body).unwrap_or(serde_json::Value::Null);
            let req_path = body.get("path").and_then(|v| v.as_str()).unwrap_or("/");
            if req_path == "/Movies/Dune" {
                let mut entries = vec![serde_json::json!({
                    "name": "Dune.mkv",
                    "size": 4096,
                    "is_dir": false,
                    "modified": "2026-12-01T00:00:00Z"
                })];
                if self.has_cover.load(Ordering::SeqCst) {
                    entries.push(serde_json::json!({
                        "name": "folder.jpg",
                        "size": 1024,
                        "is_dir": false,
                        "thumb": "https://cdn.example.com/dune-folder.jpg",
                        "modified": "2026-12-02T00:00:00Z"
                    }));
                }
                ResponseTemplate::new(200).set_body_json(serde_json::json!({
                    "code": 200,
                    "message": "success",
                    "data": { "content": entries, "total": entries.len() }
                }))
            } else {
                ResponseTemplate::new(200).set_body_json(serde_json::json!({
                    "code": 200,
                    "message": "success",
                    "data": {
                        "content": [{
                            "name": "Dune",
                            "size": 0,
                            "is_dir": true,
                            "modified": "2026-12-01T00:00:00Z"
                        }],
                        "total": 1
                    }
                }))
            }
        }
    }
    Mock::given(method("POST"))
        .and(path("/api/fs/list"))
        .respond_with(CoverListResponder {
            has_cover: Arc::clone(&has_cover),
        })
        .mount(&cover_server)
        .await;

    let cover_site = core_api::upsert_server(ServerConfig {
        id: "srv-cover-refresh".to_string(),
        name: "Cover Refresh Test".to_string(),
        server_type: ServerType::OpenList,
        base_url: cover_server.uri(),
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

    // First probe caches empty cover in both SQLite dir_cache & RAM cover_misses.
    let initial_cover =
        core_api::resolve_folder_cover(cover_site.id.clone(), "/Movies/Dune".into())
            .await
            .unwrap();
    assert!(initial_cover.is_none());

    // Now add `folder.jpg` on server, then manually refresh parent `/Movies`.
    has_cover.store(true, Ordering::SeqCst);
    core_api::list_directory(cover_site.id.clone(), "/Movies".into(), 1, 50, true, None)
        .await
        .unwrap();

    // Re-probing `/Movies/Dune` immediately picks up the newly added cover!
    let refreshed_cover =
        core_api::resolve_folder_cover(cover_site.id.clone(), "/Movies/Dune".into())
            .await
            .unwrap();
    assert_eq!(
        refreshed_cover.as_deref(),
        Some("https://cdn.example.com/dune-folder.jpg")
    );

    // 4. Async list_local_roots returns valid roots without blocking.
    let roots = core_api::list_local_roots().await.unwrap();
    assert!(!roots.is_empty());

    // 4b. Recursive cross-storage transfer breaks symlink cycles cleanly without looping.
    #[cfg(unix)]
    {
        use rust_lib_orbis::models::{ResolvedTransferItem, LOCAL_SERVER_ID};
        use rust_lib_orbis::storage::local::fs_path_to_local_virtual;
        use std::os::unix::fs::symlink;

        let cycle_dir = tempfile::tempdir().unwrap();
        let src_folder = cycle_dir.path().join("cyclic");
        std::fs::create_dir(&src_folder).unwrap();
        std::fs::write(src_folder.join("only.txt"), b"hello-cycle").unwrap();
        symlink(&src_folder, src_folder.join("loop_back")).unwrap();

        let dav_mock = MockServer::start().await;
        Mock::given(method("PROPFIND"))
            .respond_with(ResponseTemplate::new(404))
            .mount(&dav_mock)
            .await;
        Mock::given(method("MKCOL"))
            .respond_with(ResponseTemplate::new(201))
            .mount(&dav_mock)
            .await;
        Mock::given(method("PUT"))
            .respond_with(ResponseTemplate::new(201))
            .mount(&dav_mock)
            .await;

        let dav_site = core_api::upsert_server(ServerConfig {
            id: "srv-cycle-dav".to_string(),
            name: "Cycle DAV".to_string(),
            server_type: ServerType::WebDav,
            base_url: dav_mock.uri(),
            username: String::new(),
            password: String::new(),
            root_path: "/".to_string(),
            allow_insecure_tls: false,
            max_concurrency: 2,
            created_at: 0,
            updated_at: 0,
        })
        .await
        .unwrap();

        let tasks = core_api::transfer_items_resolved(
            LOCAL_SERVER_ID.to_string(),
            fs_path_to_local_virtual(cycle_dir.path()),
            dav_site.id.clone(),
            "/".to_string(),
            vec![ResolvedTransferItem {
                src_name: "cyclic".to_string(),
                dst_name: "cyclic".to_string(),
                overwrite: true,
            }],
            false,
        )
        .await
        .expect("symlink cycle must terminate cleanly instead of looping infinitely");
        assert_eq!(
            tasks.len(),
            1,
            "symlink cycle must visit directory once and enqueue only the single real file"
        );
    }

    // 5. shutdown_core cleanly tears down AppCore and allows clean re-initialization.
    core_api::shutdown_core().await.unwrap();
    let after_shutdown = core_api::list_servers().await;
    assert!(
        after_shutdown.is_err(),
        "calls after shutdown_core must fail until init_core is invoked again"
    );
    core_api::init_core(dir.path().to_string_lossy().to_string())
        .await
        .unwrap();
    let reinitialized = core_api::list_servers().await.unwrap();
    assert!(
        reinitialized.iter().any(|s| s.id == saved.id),
        "re-initialized core must reopen persisted SQLite state"
    );
}
