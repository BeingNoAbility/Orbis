//! Database integration tests: WAL pragmas, CRUD, cascades and cache behaviour.

use rust_lib_orbis::db::Database;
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

    let fetched = db.get_server("s1").expect("get").expect("present");
    assert_eq!(fetched.name, "Site s1");
    assert_eq!(fetched.server_type, ServerType::OpenList);
    assert_eq!(fetched.username, "admin");

    let mut updated = fetched.clone();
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
        2048,
        4096,
        TransferStatus::Running,
        None,
        1_700_000_001_000,
    )
    .expect("progress");
    let running = db.get_transfer_task("t1").expect("get").expect("present");
    assert_eq!(running.status, TransferStatus::Running);
    assert_eq!(running.transferred_bytes, 2048);
    assert_eq!(running.total_bytes, 4096);

    db.update_transfer_status(
        "t1",
        TransferStatus::Failed,
        Some("boom"),
        1_700_000_002_000,
    )
    .expect("status");
    let failed = db.get_transfer_task("t1").expect("get").expect("present");
    assert_eq!(failed.status, TransferStatus::Failed);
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
