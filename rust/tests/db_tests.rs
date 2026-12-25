//! Database integration tests: WAL pragmas, CRUD, cascades and cache behaviour.

use rust_lib_orbis::db::repository::TransferProgressUpdate;
use rust_lib_orbis::db::Database;
use rust_lib_orbis::error::{CoreError, CoreErrorCode};
use rust_lib_orbis::models::{
    infer_file_type, join_virtual_path, normalize_virtual_path, FileEntry, FileType,
    PlaybackProgress, ServerConfig, ServerType, TransferDirection, TransferStatus, TransferTask,
};

fn sample_server(id: &str) -> ServerConfig {
    ServerConfig {
        id: id.to_string(),
        name: format!("Site {id}"),
        server_type: ServerType::OpenList,
        base_url: "http://127.0.0.1:5244/".to_string(),
        username: "admin".to_string(),
        password: "secret".to_string(),
        root_path: String::new(),
        allow_insecure_tls: false,
        max_concurrency: 0,
        created_at: 1_700_000_000_000,
        updated_at: 1_700_000_000_000,
    }
}

fn sample_entry(name: &str) -> FileEntry {
    FileEntry {
        name: name.to_string(),
        path: join_virtual_path("/Movies", name),
        is_dir: false,
        size: 1024,
        modified_at: 1_700_000_000,
        file_type: infer_file_type(name, false),
        thumb_url: None,
        etag: None,
        sign: None,
    }
}

fn sample_task(id: &str, server_id: &str) -> TransferTask {
    TransferTask {
        id: id.to_string(),
        server_id: server_id.to_string(),
        direction: TransferDirection::Download,
        remote_path: "/Movies/demo.mkv".to_string(),
        local_path: "/tmp/demo.mkv".to_string(),
        file_name: "demo.mkv".to_string(),
        total_bytes: 4096,
        transferred_bytes: 0,
        status: TransferStatus::Pending,
        error_code: None,
        error_message: None,
        etag: Some("\"abc\"".to_string()),
        created_at: 1_700_000_000_000,
        updated_at: 1_700_000_000_000,
    }
}

#[test]
fn opens_with_wal_and_foreign_keys() {
    let dir = tempfile::tempdir().expect("tempdir");
    let path = dir.path().join("nested").join("orbis.db");
    let db = Database::open(&path).expect("open database");
    assert_eq!(
        db.journal_mode().expect("journal mode").to_lowercase(),
        "wal"
    );
    assert!(db.foreign_keys_enabled().expect("foreign keys"));
    assert!(path.exists(), "database file must be created");
}

#[test]
fn server_crud_round_trip() {
    let db = Database::open_in_memory().expect("memory db");
    assert!(db.list_servers().expect("list empty").is_empty());

    let stored = db.upsert_server(&sample_server("s1")).expect("insert");
    assert_eq!(stored.base_url, "http://127.0.0.1:5244");
    assert_eq!(stored.root_path, "/");
    assert_eq!(stored.max_concurrency, 4);
    assert!(
        stored.password.is_empty(),
        "upsert_server must scrub plaintext password before SQLite storage"
    );

    let fetched = db.get_server("s1").expect("get").expect("present");
    assert_eq!(fetched.name, "Site s1");
    assert_eq!(fetched.server_type, ServerType::OpenList);
    assert_eq!(fetched.username, "admin");
    assert!(fetched.password.is_empty());

    let mut updated = fetched;
    updated.name = "Renamed".to_string();
    updated.server_type = ServerType::WebDav;
    updated.updated_at = 1_700_000_100_000;
    db.upsert_server(&updated).expect("update");

    let servers = db.list_servers().expect("list");
    assert_eq!(servers.len(), 1);
    assert_eq!(servers[0].name, "Renamed");
    assert_eq!(servers[0].server_type, ServerType::WebDav);
    assert_eq!(servers[0].created_at, 1_700_000_000_000);

    db.delete_server("s1").expect("delete");
    assert!(db.get_server("s1").expect("get after delete").is_none());
    assert!(db.list_servers().expect("list after delete").is_empty());
}

#[test]
fn rejects_empty_server_id() {
    let db = Database::open_in_memory().expect("memory db");
    let mut cfg = sample_server("s1");
    cfg.id = "   ".to_string();
    assert!(db.upsert_server(&cfg).is_err());
}

#[test]
fn deleting_server_cascades_dir_cache_and_transfers() {
    let db = Database::open_in_memory().expect("memory db");
    db.set_folder_key([0x11u8; 32]).expect("set folder key");
    db.upsert_server(&sample_server("s1"))
        .expect("insert server");

    db.put_dir_cache(
        "s1",
        "/Movies",
        &[sample_entry("demo.mkv")],
        1,
        1_700_000_000_000,
    )
    .expect("put cache");
    db.save_folder_password("s1", "/Movies", "pw", 1_700_000_000_000)
        .expect("save password");
    db.upsert_transfer_task(&sample_task("t1", "s1"))
        .expect("insert task");
    db.save_transfer_chunks("t1", &[(0, 0, 2047), (1, 2048, 4095)])
        .expect("save chunks");
    db.save_playback_progress(&PlaybackProgress {
        server_id: "s1".to_string(),
        remote_path: "/Movies/demo.mkv".to_string(),
        position_ms: 1000,
        duration_ms: 2000,
        updated_at: 1_700_000_000_000,
    })
    .expect("save progress");

    db.delete_server("s1").expect("delete server");

    assert!(db
        .get_dir_cache("s1", "/Movies", 1_700_000_000_000, None)
        .expect("cache read")
        .is_none());
    assert!(db
        .get_folder_password("s1", "/Movies")
        .expect("password read")
        .is_none());
    assert!(db.get_transfer_task("t1").expect("task read").is_none());
    assert!(db
        .list_transfer_chunks("t1")
        .expect("chunks read")
        .is_empty());
    assert!(db
        .get_playback_progress("s1", "/Movies/demo.mkv")
        .expect("progress read")
        .is_none());
}

#[test]
fn dir_cache_read_write_and_invalidation() {
    let db = Database::open_in_memory().expect("memory db");
    db.upsert_server(&sample_server("s1"))
        .expect("insert server");

    let entries = vec![
        sample_entry("demo.mkv"),
        sample_entry("poster.jpg"),
        sample_entry("notes.txt"),
    ];
    db.put_dir_cache("s1", "/Movies", &entries, 3, 1_700_000_000_000)
        .expect("put cache");

    let hit = db
        .get_dir_cache("s1", "/Movies", 1_700_000_030_000, Some(60_000))
        .expect("cache read")
        .expect("cache hit");
    assert_eq!(hit.entries.len(), 3);
    assert_eq!(hit.total, 3);
    assert_eq!(hit.entries[0].file_type, FileType::Video);
    assert_eq!(hit.entries[1].file_type, FileType::Image);
    assert_eq!(hit.entries[2].file_type, FileType::Text);

    let page = hit.to_dir_page(1, 2);
    assert!(page.from_cache);
    assert!(
        page.has_more,
        "3 entries with per_page=2 must report more pages"
    );
    assert_eq!(page.path, "/Movies");

    // Stale read past the TTL must miss.
    assert!(db
        .get_dir_cache("s1", "/Movies", 1_700_000_500_000, Some(60_000))
        .expect("stale read")
        .is_none());

    // Invalidate one directory.
    db.invalidate_dir_cache("s1", Some("/Movies"))
        .expect("invalidate one");
    assert!(db
        .get_dir_cache("s1", "/Movies", 1_700_000_000_000, None)
        .expect("read after invalidate")
        .is_none());

    // Invalidate every directory of the server.
    db.put_dir_cache("s1", "/Music", &[], 0, 1_700_000_000_000)
        .expect("put music cache");
    let (count_before, bytes_before) = db.dir_cache_stats().expect("stats before");
    assert_eq!(count_before, 1);
    assert!(bytes_before >= 2);
    let cleared = db.clear_all_dir_cache().expect("clear all dir cache");
    assert_eq!(cleared, 1);
    let (count_after, bytes_after) = db.dir_cache_stats().expect("stats after");
    assert_eq!(count_after, 0);
    assert_eq!(bytes_after, 0);
    // Servers remain untouched after clearing directory cache.
    assert!(db.get_server("s1").expect("get server").is_some());
}

#[test]
fn transfer_task_lifecycle_and_chunks() {
    let db = Database::open_in_memory().expect("memory db");
    db.upsert_server(&sample_server("s1"))
        .expect("insert server");
    db.upsert_transfer_task(&sample_task("t1", "s1"))
        .expect("insert task");

    let task = db.get_transfer_task("t1").expect("get").expect("present");
    assert_eq!(task.status, TransferStatus::Pending);
    assert_eq!(task.direction, TransferDirection::Download);
    assert_eq!(task.etag.as_deref(), Some("\"abc\""));

    db.update_transfer_progress(
        "t1",
        &TransferProgressUpdate {
            transferred_bytes: 2048,
            total_bytes: 4096,
            status: TransferStatus::Running,
            error_code: None,
            error_message: None,
            updated_at: 1_700_000_001_000,
        },
    )
    .expect("progress");
    let running = db.get_transfer_task("t1").expect("get").expect("present");
    assert_eq!(running.status, TransferStatus::Running);
    assert_eq!(running.transferred_bytes, 2048);
    assert_eq!(running.total_bytes, 4096);

    db.update_transfer_status(
        "t1",
        TransferStatus::Failed,
        Some(CoreErrorCode::Io),
        Some("boom"),
        1_700_000_002_000,
    )
    .expect("status");
    let failed = db.get_transfer_task("t1").expect("get").expect("present");
    assert_eq!(failed.status, TransferStatus::Failed);
    assert_eq!(failed.error_code, Some(CoreErrorCode::Io));
    assert_eq!(failed.error_message.as_deref(), Some("boom"));
    assert_eq!(
        failed.transferred_bytes, 2048,
        "progress must survive status change"
    );

    db.save_transfer_chunks("t1", &[(0, 0, 1023), (1, 1024, 4095)])
        .expect("chunks");
    let chunks = db.list_transfer_chunks("t1").expect("list chunks");
    assert_eq!(chunks.len(), 2);
    assert_eq!(chunks[1], (1, 1024, 4095, false));

    let all = db.list_transfer_tasks().expect("list tasks");
    assert_eq!(all.len(), 1);
    assert_eq!(all[0].id, "t1");
}

#[test]
fn playback_progress_round_trip() {
    let db = Database::open_in_memory().expect("memory db");
    db.upsert_server(&sample_server("s1"))
        .expect("insert server");

    assert!(db
        .get_playback_progress("s1", "/Movies/demo.mkv")
        .expect("empty read")
        .is_none());

    db.save_playback_progress(&PlaybackProgress {
        server_id: "s1".to_string(),
        remote_path: "/Movies/demo.mkv".to_string(),
        position_ms: 61_000,
        duration_ms: 7_200_000,
        updated_at: 1_700_000_000_000,
    })
    .expect("save");

    let stored = db
        .get_playback_progress("s1", "/Movies/demo.mkv")
        .expect("read")
        .expect("present");
    assert_eq!(stored.position_ms, 61_000);
    assert_eq!(stored.duration_ms, 7_200_000);

    db.save_playback_progress(&PlaybackProgress {
        server_id: "s1".to_string(),
        remote_path: "/Movies/demo.mkv".to_string(),
        position_ms: 120_000,
        duration_ms: 7_200_000,
        updated_at: 1_700_000_100_000,
    })
    .expect("update");

    let updated = db
        .get_playback_progress("s1", "/Movies/demo.mkv")
        .expect("read")
        .expect("present");
    assert_eq!(updated.position_ms, 120_000);
}

#[test]
fn folder_password_round_trip() {
    let db = Database::open_in_memory().expect("memory db");
    db.set_folder_key([0x22u8; 32]).expect("set folder key");
    db.upsert_server(&sample_server("s1"))
        .expect("insert server");

    assert!(db
        .get_folder_password("s1", "/Movies")
        .expect("empty read")
        .is_none());
    db.save_folder_password("s1", "/Movies", "pw1", 1)
        .expect("save");
    assert_eq!(
        db.get_folder_password("s1", "/Movies")
            .expect("read")
            .as_deref(),
        Some("pw1")
    );
    db.save_folder_password("s1", "/Movies", "pw2", 2)
        .expect("update");
    assert_eq!(
        db.get_folder_password("s1", "/Movies")
            .expect("read")
            .as_deref(),
        Some("pw2")
    );
}

#[test]
fn path_helpers_stay_normalized() {
    assert_eq!(normalize_virtual_path("//a//b//"), "/a/b");
    assert_eq!(join_virtual_path("/a", "b"), "/a/b");
    assert_eq!(infer_file_type("x.mkv", false), FileType::Video);
}

#[test]
fn folder_password_longest_prefix_match() {
    let db = Database::open_in_memory().unwrap();
    db.set_folder_key([0x33u8; 32]).unwrap();
    db.upsert_server(&sample_server("s1")).unwrap();
    db.save_folder_password("s1", "/Private", "root-secret", 100)
        .unwrap();
    db.save_folder_password("s1", "/Private/Vault", "vault-secret", 200)
        .unwrap();

    assert_eq!(
        db.get_folder_password_for_path("s1", "/Private").unwrap(),
        Some("root-secret".to_string())
    );
    assert_eq!(
        db.get_folder_password_for_path("s1", "/Private/Docs/a.pdf")
            .unwrap(),
        Some("root-secret".to_string())
    );
    assert_eq!(
        db.get_folder_password_for_path("s1", "/Private/Vault/2026/video.mkv")
            .unwrap(),
        Some("vault-secret".to_string())
    );
    // Must not falsely match sibling prefix `/Private2`
    assert_eq!(
        db.get_folder_password_for_path("s1", "/Private2/file.txt")
            .unwrap(),
        None
    );
}

#[test]
fn folder_password_is_sealed_at_rest_when_vault_key_is_set() {
    let dir = tempfile::tempdir().unwrap();
    let db_path = dir.path().join("vault.sqlite3");
    let db = Database::open(&db_path).unwrap();
    let key = [0xA5u8; 32];
    db.set_folder_key(key).unwrap();
    db.upsert_server(&sample_server("s1")).unwrap();
    db.save_folder_password("s1", "/Secret", "ultra-secret-folder-pass", 500)
        .unwrap();

    // Verify plaintext does not appear in raw SQLite bytes.
    let raw_bytes = std::fs::read(&db_path).unwrap();
    let needle = b"ultra-secret-folder-pass";
    assert!(
        !raw_bytes.windows(needle.len()).any(|w| w == needle),
        "folder password must not be stored plaintext in SQLite when vault key is set"
    );

    // Verify round-trip read with the same key succeeds.
    assert_eq!(
        db.get_folder_password("s1", "/Secret").unwrap().as_deref(),
        Some("ultra-secret-folder-pass")
    );
    assert_eq!(
        db.get_folder_password_for_path("s1", "/Secret/Sub/movie.mkv")
            .unwrap()
            .as_deref(),
        Some("ultra-secret-folder-pass")
    );
}

#[test]
fn local_playback_progress_and_transfer_crash_recovery_work() {
    use rust_lib_orbis::models::LOCAL_SERVER_ID;

    let db = Database::open_in_memory().unwrap();
    let local_prog = PlaybackProgress {
        server_id: LOCAL_SERVER_ID.to_string(),
        remote_path: "/home/user/movie.mkv".to_string(),
        position_ms: 95_000,
        duration_ms: 3_600_000,
        updated_at: 2_000,
    };
    db.save_playback_progress(&local_prog).unwrap();
    let got = db
        .get_playback_progress(LOCAL_SERVER_ID, "/home/user/movie.mkv")
        .unwrap()
        .expect("local progress must persist");
    assert_eq!(got.position_ms, 95_000);
    let recent = db
        .list_recent_playback_progress(LOCAL_SERVER_ID, 10)
        .unwrap();
    assert_eq!(recent.len(), 1);

    db.upsert_server(&sample_server("s1")).unwrap();
    let mut running = sample_task("t-run", "s1");
    running.status = TransferStatus::Running;
    db.upsert_transfer_task(&running).unwrap();
    db.set_transfer_delete_source("t-run", true).unwrap();
    assert!(db.get_transfer_delete_source("t-run").unwrap());

    let recovered = db.recover_interrupted_transfers(9_999).unwrap();
    assert_eq!(recovered, 1);
    assert_eq!(
        db.get_transfer_task("t-run").unwrap().unwrap().status,
        TransferStatus::Paused
    );
}

#[test]
fn migrates_legacy_v0_schema_to_current_user_version_with_dedicated_reader() {
    use rust_lib_orbis::db::CURRENT_SCHEMA_VERSION;

    let dir = tempfile::tempdir().unwrap();
    let db_path = dir.path().join("legacy_v0.sqlite3");

    // Seed a legacy v0 schema (user_version == 0, no local_playback_progress, no delete_source).
    {
        let raw = rusqlite::Connection::open(&db_path).unwrap();
        raw.execute_batch(
            r#"
            CREATE TABLE servers (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                server_type TEXT NOT NULL,
                base_url TEXT NOT NULL,
                username TEXT NOT NULL DEFAULT '',
                password TEXT NOT NULL DEFAULT '',
                root_path TEXT NOT NULL DEFAULT '/',
                allow_insecure_tls INTEGER NOT NULL DEFAULT 0,
                max_concurrency INTEGER NOT NULL DEFAULT 4,
                created_at INTEGER NOT NULL DEFAULT 0,
                updated_at INTEGER NOT NULL DEFAULT 0
            );
            CREATE TABLE transfer_tasks (
                id TEXT PRIMARY KEY,
                server_id TEXT NOT NULL,
                direction TEXT NOT NULL,
                remote_path TEXT NOT NULL,
                local_path TEXT NOT NULL,
                file_name TEXT NOT NULL,
                total_bytes INTEGER NOT NULL DEFAULT 0,
                transferred_bytes INTEGER NOT NULL DEFAULT 0,
                status TEXT NOT NULL DEFAULT 'pending',
                error_message TEXT,
                etag TEXT,
                created_at INTEGER NOT NULL DEFAULT 0,
                updated_at INTEGER NOT NULL DEFAULT 0
            );
            "#,
        )
        .unwrap();
        raw.execute(
            "INSERT INTO servers (id, name, server_type, base_url) VALUES ('s-legacy', 'Legacy', 'openlist', 'http://localhost')",
            [],
        )
        .unwrap();
    }

    let db = Database::open(&db_path).expect("upgrade open");
    assert_eq!(db.schema_version().unwrap(), CURRENT_SCHEMA_VERSION);
    assert!(
        db.has_dedicated_reader(),
        "file-backed WAL database must open a dedicated read-only reader connection"
    );
    let legacy = db.get_server("s-legacy").unwrap().expect("preserved row");
    assert_eq!(legacy.name, "Legacy");

    // Verify v2 + v3 migrated objects work cleanly.
    db.save_playback_progress(&PlaybackProgress {
        server_id: rust_lib_orbis::models::LOCAL_SERVER_ID.to_string(),
        remote_path: "/tmp/a.mkv".to_string(),
        position_ms: 42_000,
        duration_ms: 100_000,
        updated_at: 10,
    })
    .unwrap();
    let task = sample_task("t-mig", "s-legacy");
    db.upsert_transfer_task(&task).unwrap();
    db.set_transfer_delete_source("t-mig", true).unwrap();
    assert!(db.get_transfer_delete_source("t-mig").unwrap());
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn wal_read_write_split_handles_concurrent_blocking_stress() {
    use std::sync::Arc;

    let dir = tempfile::tempdir().unwrap();
    let db = Arc::new(Database::open(&dir.path().join("stress.sqlite3")).unwrap());
    db.upsert_server(&sample_server("s1")).unwrap();

    let mut handles = Vec::new();
    for w in 0_i32..4 {
        let db = Arc::clone(&db);
        handles.push(tokio::spawn(async move {
            for i in 0_i32..25 {
                let path = format!("/Movies/w{w}_{i}.mkv");
                let p = PlaybackProgress {
                    server_id: "s1".to_string(),
                    remote_path: path,
                    position_ms: i64::from(i + 1) * 1000,
                    duration_ms: 60_000,
                    updated_at: i64::from(w * 100 + i),
                };
                db.run_blocking(move |d| d.save_playback_progress(&p))
                    .await
                    .unwrap();
            }
        }));
    }
    for _ in 0..8 {
        let db = Arc::clone(&db);
        handles.push(tokio::spawn(async move {
            for _ in 0..40 {
                let _ = db
                    .run_blocking(|d| d.list_recent_playback_progress("s1", 20))
                    .await
                    .unwrap();
                let _ = db.run_blocking(|d| d.list_servers()).await.unwrap();
            }
        }));
    }
    for h in handles {
        h.await.unwrap();
    }

    let recent = db
        .run_blocking(|d| d.list_recent_playback_progress("s1", 50))
        .await
        .unwrap();
    assert_eq!(recent.len(), 50);
}

#[test]
fn server_sort_order_migrates_cleanly_preserves_edit_position_and_reorders() {
    let db = Database::open_in_memory().expect("memory db");
    let mut s1 = sample_server("s1");
    s1.name = "Alpha".into();
    s1.created_at = 100;
    let mut s2 = sample_server("s2");
    s2.name = "Beta".into();
    s2.created_at = 200;
    let mut s3 = sample_server("s3");
    s3.name = "Gamma".into();
    s3.created_at = 300;
    db.upsert_server(&s1).unwrap();
    db.upsert_server(&s2).unwrap();
    db.upsert_server(&s3).unwrap();

    let initial_ids: Vec<String> = db
        .list_servers()
        .unwrap()
        .into_iter()
        .map(|s| s.id)
        .collect();
    assert_eq!(initial_ids, vec!["s1", "s2", "s3"]);

    // Reorder: Gamma -> Alpha -> Beta
    db.reorder_servers(&["s3".into(), "s1".into(), "s2".into()])
        .unwrap();
    let reordered: Vec<String> = db
        .list_servers()
        .unwrap()
        .into_iter()
        .map(|s| s.id)
        .collect();
    assert_eq!(reordered, vec!["s3", "s1", "s2"]);

    // Updating an existing server preserves its custom sort_order slot.
    s3.name = "Gamma Edited".into();
    db.upsert_server(&s3).unwrap();
    let after_edit: Vec<String> = db
        .list_servers()
        .unwrap()
        .into_iter()
        .map(|s| s.id)
        .collect();
    assert_eq!(after_edit, vec!["s3", "s1", "s2"]);

    // Inserting a brand-new server appends after MAX(sort_order).
    let mut s4 = sample_server("s4");
    s4.name = "Delta".into();
    s4.created_at = 50; // even with smaller created_at, sort_order places it at the tail
    db.upsert_server(&s4).unwrap();
    let after_add: Vec<String> = db
        .list_servers()
        .unwrap()
        .into_iter()
        .map(|s| s.id)
        .collect();
    assert_eq!(after_add, vec!["s3", "s1", "s2", "s4"]);
}

#[test]
fn dir_cache_subtree_and_direct_children_invalidation_escapes_wildcards() {
    let db = Database::open_in_memory().unwrap();
    db.upsert_server(&sample_server("s1")).unwrap();
    let sample_entry = vec![FileEntry {
        name: "a.mkv".into(),
        path: "/a.mkv".into(),
        is_dir: false,
        size: 10,
        modified_at: 1,
        file_type: FileType::Video,
        thumb_url: None,
        etag: None,
        sign: None,
    }];
    let paths = [
        "/Movies_100%",
        "/Movies_100%/Dune",
        "/Movies_100%/Dune/Extras",
        "/MoviesX100%/Other",
        "/Shows",
    ];
    for p in paths {
        db.put_dir_cache("s1", p, &sample_entry, 1, 1_000).unwrap();
    }

    // 1. Direct-children invalidation on `/Movies_100%` clears itself + depth+1 `/Movies_100%/Dune`,
    //    while keeping depth+2 `/Movies_100%/Dune/Extras`, wildcard-adjacent `/MoviesX100%/Other`, and `/Shows`.
    db.invalidate_direct_children_dir_cache("s1", "/Movies_100%")
        .unwrap();
    assert!(db
        .get_dir_cache("s1", "/Movies_100%", 2_000, None)
        .unwrap()
        .is_none());
    assert!(db
        .get_dir_cache("s1", "/Movies_100%/Dune", 2_000, None)
        .unwrap()
        .is_none());
    assert!(db
        .get_dir_cache("s1", "/Movies_100%/Dune/Extras", 2_000, None)
        .unwrap()
        .is_some());
    assert!(db
        .get_dir_cache("s1", "/MoviesX100%/Other", 2_000, None)
        .unwrap()
        .is_some());
    assert!(db
        .get_dir_cache("s1", "/Shows", 2_000, None)
        .unwrap()
        .is_some());

    // 2. Subtree invalidation on `/Movies_100%/Dune` clears depth+2 `/Movies_100%/Dune/Extras`
    //    without touching `/MoviesX100%/Other` or `/Shows`.
    db.put_dir_cache("s1", "/Movies_100%/Dune", &sample_entry, 1, 1_000)
        .unwrap();
    db.invalidate_dir_cache_subtree("s1", "/Movies_100%/Dune")
        .unwrap();
    assert!(db
        .get_dir_cache("s1", "/Movies_100%/Dune", 2_000, None)
        .unwrap()
        .is_none());
    assert!(db
        .get_dir_cache("s1", "/Movies_100%/Dune/Extras", 2_000, None)
        .unwrap()
        .is_none());
    assert!(db
        .get_dir_cache("s1", "/MoviesX100%/Other", 2_000, None)
        .unwrap()
        .is_some());
    assert!(db
        .get_dir_cache("s1", "/Shows", 2_000, None)
        .unwrap()
        .is_some());
}

#[test]
fn folder_password_fails_closed_without_vault_key() {
    let db = Database::open_in_memory().unwrap();
    db.upsert_server(&sample_server("s1")).unwrap();
    let err = db
        .save_folder_password("s1", "/Private", "never-plaintext", 100)
        .expect_err("saving folder password without vault key must fail closed");
    assert!(matches!(err, CoreError::InvalidArgument(_)), "got {err:?}");
}

#[test]
fn folder_password_v2_aad_prevents_row_swap_and_upgrades_legacy_rows() {
    let dir = tempfile::tempdir().unwrap();
    let db_path = dir.path().join("reseal.sqlite3");
    let db = Database::open(&db_path).unwrap();
    db.upsert_server(&sample_server("s1")).unwrap();

    let key = [0x7Bu8; 32];
    {
        let raw = rusqlite::Connection::open(&db_path).unwrap();
        raw.execute(
            "INSERT INTO folder_passwords (server_id, path_prefix, password, updated_at)
             VALUES ('s1', '/LegacyPlain', 'plain-legacy-pw', 100)",
            [],
        )
        .unwrap();
    }

    let upgraded = db.set_folder_key(key).expect("set_folder_key reseal");
    assert_eq!(upgraded, 1);
    assert_eq!(
        db.get_folder_password("s1", "/LegacyPlain")
            .unwrap()
            .as_deref(),
        Some("plain-legacy-pw")
    );

    {
        let raw = rusqlite::Connection::open(&db_path).unwrap();
        let stored_blob: String = raw
            .query_row(
                "SELECT password FROM folder_passwords WHERE server_id = 's1' AND path_prefix = '/LegacyPlain'",
                [],
                |row| row.get(0),
            )
            .unwrap();
        assert!(
            stored_blob.starts_with("enc:v2:"),
            "resealed row must use enc:v2:, got {stored_blob}"
        );
        raw.execute(
            "INSERT INTO folder_passwords (server_id, path_prefix, password, updated_at)
             VALUES ('s1', '/SwappedRow', ?1, 200)",
            rusqlite::params![stored_blob],
        )
        .unwrap();
    }
    assert!(
        db.get_folder_password("s1", "/SwappedRow")
            .unwrap()
            .is_none(),
        "transplanting enc:v2: ciphertext to a different path_prefix must fail AAD authentication"
    );
}

#[test]
fn database_rejects_future_schema_downgrade() {
    let dir = tempfile::tempdir().unwrap();
    let db_path = dir.path().join("future.sqlite3");
    {
        let _db = Database::open(&db_path).unwrap();
    }
    {
        let raw = rusqlite::Connection::open(&db_path).unwrap();
        raw.pragma_update(None, "user_version", 999_i32).unwrap();
    }
    let err = Database::open(&db_path)
        .expect_err("opening a database with newer user_version must fail closed");
    assert!(
        err.to_string().contains("999"),
        "expected future version diagnostic, got: {err}"
    );
}

#[test]
fn upsert_server_scrubs_password_in_sqlite() {
    let dir = tempfile::tempdir().unwrap();
    let db_path = dir.path().join("scrub.sqlite3");
    let db = Database::open(&db_path).unwrap();
    let mut cfg = sample_server("s-scrub");
    cfg.password = "super-sensitive-plaintext".to_string();
    let stored = db.upsert_server(&cfg).unwrap();
    assert!(stored.password.is_empty());

    let raw = rusqlite::Connection::open(&db_path).unwrap();
    let raw_pw: String = raw
        .query_row(
            "SELECT password FROM servers WHERE id = 's-scrub'",
            [],
            |row| row.get(0),
        )
        .unwrap();
    assert!(
        raw_pw.is_empty(),
        "servers.password column in SQLite must always be empty"
    );
}
