//! Integration tests for Sprint F3:
//! - First-class `LocalStorageProvider` CRUD, recursive copy, move, search, and roots
//! - `LocalProxyServer` `local://` direct HTTP 200 & 206 Range streaming
//! - Zero-disk streaming cross-site Relay (including move-only-after-success guarantee)

use std::sync::Arc;

use rust_lib_orbis::db::Database;
use rust_lib_orbis::error::CoreError;
use rust_lib_orbis::models::{ServerConfig, ServerType, TransferDirection, TransferStatus};
use rust_lib_orbis::proxy::LocalProxyServer;
use rust_lib_orbis::storage::local::{
    fs_path_to_local_virtual, list_local_roots, LocalStorageProvider,
};
use rust_lib_orbis::storage::provider::StorageProvider;
use rust_lib_orbis::storage::webdav::WebDavProvider;
use rust_lib_orbis::transfer::context::RelayParams;
use rust_lib_orbis::transfer::manager::TransferManager;
use tempfile::tempdir;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

#[tokio::test]
async fn local_storage_provider_crud_recursive_copy_move_and_search() {
    let tmp = tempdir().expect("tempdir");
    let root_v = fs_path_to_local_virtual(tmp.path());
    let local = LocalStorageProvider::new();

    // 1. mkdir + create files
    let sub_a = format!("{root_v}/folder_a");
    let sub_b = format!("{root_v}/folder_b");
    local.mkdir(&sub_a).await.expect("mkdir a");
    local.mkdir(&sub_b).await.expect("mkdir b");
    std::fs::write(tmp.path().join("folder_a/hello.txt"), b"hello orbis local").expect("write");

    // 2. list_dir & stat
    let listing = local
        .list_dir(&root_v, 1, 100, true, None)
        .await
        .expect("list_dir");
    assert_eq!(listing.entries.len(), 2);
    let st = local
        .stat(&format!("{sub_a}/hello.txt"), None)
        .await
        .expect("stat");
    assert_eq!(st.size, 17);

    // 3. recursive copy folder_a -> folder_b/folder_a
    local
        .copy_items(&root_v, &sub_b, &["folder_a".to_string()])
        .await
        .expect("recursive copy");
    assert_eq!(
        std::fs::read(tmp.path().join("folder_b/folder_a/hello.txt")).expect("read copied"),
        b"hello orbis local"
    );

    // 4. rename & move
    local
        .rename(&format!("{sub_a}/hello.txt"), "renamed.txt")
        .await
        .expect("rename");
    local
        .move_items(&sub_a, &sub_b, &["renamed.txt".to_string()])
        .await
        .expect("move");
    assert!(tmp.path().join("folder_b/renamed.txt").exists());
    assert!(!tmp.path().join("folder_a/renamed.txt").exists());

    // 5. search
    let found = local
        .search(&root_v, "RENAMED", 1, 20)
        .await
        .expect("search");
    assert_eq!(found.entries.len(), 1);
    assert_eq!(found.entries[0].name, "renamed.txt");

    // 6. delete recursive folder
    local
        .delete(&root_v, &["folder_b".to_string()])
        .await
        .expect("delete dir");
    assert!(!tmp.path().join("folder_b").exists());

    // 7. list_local_roots returns at least one valid root on Linux/macOS/Windows
    assert!(!list_local_roots().is_empty());
}

#[tokio::test]
async fn local_proxy_streams_local_files_with_http_206_range() {
    let tmp = tempdir().expect("tempdir");
    let payload: Vec<u8> = (0..4096_usize)
        .map(|i| u8::try_from(i % 251).unwrap())
        .collect();
    let file_path = tmp.path().join("sample.bin");
    std::fs::write(&file_path, &payload).expect("write");

    let local = LocalStorageProvider::new();
    let vpath = fs_path_to_local_virtual(&file_path);
    let resolved = local.resolve_stream(&vpath, None).await.expect("resolve");
    assert!(resolved.url.starts_with("local://"));

    let runtime = tokio::runtime::Handle::current();
    let proxy = LocalProxyServer::start(&runtime).await.expect("proxy");
    let url = proxy.register_stream(resolved).await;

    let client = reqwest::Client::new();
    let head = client.head(&url).send().await.expect("HEAD");
    assert_eq!(head.status().as_u16(), 200);
    assert_eq!(head.headers().get("accept-ranges").unwrap(), "bytes");
    assert_eq!(head.headers().get("content-length").unwrap(), "4096");

    let range_resp = client
        .get(&url)
        .header("Range", "bytes=100-199")
        .send()
        .await
        .expect("Range GET");
    assert_eq!(range_resp.status().as_u16(), 206);
    assert_eq!(
        range_resp.headers().get("content-range").unwrap(),
        "bytes 100-199/4096"
    );
    let slice = range_resp.bytes().await.expect("bytes");
    assert_eq!(slice.as_ref(), &payload[100..200]);
}

#[tokio::test]
async fn streaming_relay_transfers_bytes_and_preserves_source_on_failure() {
    let src_mock = MockServer::start().await;
    let dst_mock = MockServer::start().await;
    let payload = b"streaming cross-site relay payload 0123456789".to_vec();

    Mock::given(method("HEAD"))
        .and(path("/movie.txt"))
        .respond_with(
            ResponseTemplate::new(200).insert_header("Content-Length", payload.len().to_string()),
        )
        .mount(&src_mock)
        .await;

    Mock::given(method("GET"))
        .and(path("/movie.txt"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("Content-Length", payload.len().to_string())
                .set_body_bytes(payload.clone()),
        )
        .mount(&src_mock)
        .await;

    Mock::given(method("PUT"))
        .and(path("/copied.txt"))
        .respond_with(ResponseTemplate::new(201))
        .expect(1)
        .mount(&dst_mock)
        .await;

    Mock::given(method("DELETE"))
        .and(path("/movie.txt"))
        .respond_with(ResponseTemplate::new(204))
        .expect(1)
        .mount(&src_mock)
        .await;

    let db = Arc::new(Database::open_in_memory().expect("db"));
    let src_cfg = ServerConfig {
        id: "srv-src".into(),
        name: "Src".into(),
        server_type: ServerType::WebDav,
        base_url: src_mock.uri(),
        username: String::new(),
        password: String::new(),
        root_path: "/".into(),
        allow_insecure_tls: false,
        max_concurrency: 2,
        created_at: 1,
        updated_at: 1,
    };
    let dst_cfg = ServerConfig {
        id: "srv-dst".into(),
        name: "Dst".into(),
        server_type: ServerType::WebDav,
        base_url: dst_mock.uri(),
        username: String::new(),
        password: String::new(),
        root_path: "/".into(),
        allow_insecure_tls: false,
        max_concurrency: 2,
        created_at: 1,
        updated_at: 1,
    };
    db.upsert_server(&src_cfg).expect("upsert src");
    db.upsert_server(&dst_cfg).expect("upsert dst");

    let src_provider: Arc<dyn StorageProvider> =
        Arc::new(WebDavProvider::new(src_cfg.clone()).expect("src dav"));
    let dst_provider: Arc<dyn StorageProvider> =
        Arc::new(WebDavProvider::new(dst_cfg.clone()).expect("dst dav"));

    let staging_dir = tempdir().expect("staging tempdir");
    let manager = TransferManager::new(Arc::clone(&db), reqwest::Client::new())
        .with_staging_dir(staging_dir.path().to_path_buf());
    let mut rx = manager.subscribe();
    let task = manager
        .enqueue_relay(
            &tokio::runtime::Handle::current(),
            RelayParams {
                src_server: src_cfg.clone(),
                dst_server: dst_cfg.clone(),
                src_provider,
                dst_provider,
                src_path: "/movie.txt".into(),
                dst_path: "/copied.txt".into(),
                move_source: true,
            },
        )
        .expect("enqueue_relay");
    assert_eq!(task.direction, TransferDirection::Relay);

    loop {
        let ev = tokio::time::timeout(std::time::Duration::from_secs(5), rx.recv())
            .await
            .expect("relay timeout")
            .expect("recv");
        if ev.task_id == task.id {
            if ev.status == TransferStatus::Failed {
                panic!("relay failed unexpectedly: {:?}", ev.error_message);
            }
            if ev.status == TransferStatus::Completed {
                assert_eq!(ev.transferred_bytes, i64::try_from(payload.len()).unwrap());
                break;
            }
        }
    }

    // Verify failure safety: when destination fails (500), move_source=true NEVER deletes source.
    let fail_src = MockServer::start().await;
    let fail_dst = MockServer::start().await;
    Mock::given(method("HEAD"))
        .and(path("/precious.bin"))
        .respond_with(ResponseTemplate::new(200).insert_header("Content-Length", "5"))
        .mount(&fail_src)
        .await;
    Mock::given(method("GET"))
        .and(path("/precious.bin"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("Content-Length", "5")
                .set_body_bytes(b"12345".to_vec()),
        )
        .mount(&fail_src)
        .await;
    Mock::given(method("PUT"))
        .and(path("/precious.bin"))
        .respond_with(ResponseTemplate::new(500))
        .mount(&fail_dst)
        .await;
    Mock::given(method("DELETE"))
        .and(path("/precious.bin"))
        .respond_with(ResponseTemplate::new(204))
        .expect(0)
        .mount(&fail_src)
        .await;

    let fail_src_cfg = ServerConfig {
        id: "srv-fail-src".into(),
        base_url: fail_src.uri(),
        ..src_cfg.clone()
    };
    let fail_dst_cfg = ServerConfig {
        id: "srv-fail-dst".into(),
        base_url: fail_dst.uri(),
        ..dst_cfg.clone()
    };
    db.upsert_server(&fail_src_cfg).expect("upsert fail src");
    db.upsert_server(&fail_dst_cfg).expect("upsert fail dst");
    let fail_task = manager
        .enqueue_relay(
            &tokio::runtime::Handle::current(),
            RelayParams {
                src_server: fail_src_cfg.clone(),
                dst_server: fail_dst_cfg.clone(),
                src_provider: Arc::new(WebDavProvider::new(fail_src_cfg).unwrap()),
                dst_provider: Arc::new(WebDavProvider::new(fail_dst_cfg).unwrap()),
                src_path: "/precious.bin".into(),
                dst_path: "/precious.bin".into(),
                move_source: true,
            },
        )
        .expect("enqueue fail relay");
    loop {
        let ev = tokio::time::timeout(std::time::Duration::from_secs(5), rx.recv())
            .await
            .expect("fail relay timeout")
            .expect("recv");
        if ev.task_id == fail_task.id && ev.status == TransferStatus::Failed {
            break;
        }
    }
}

#[tokio::test]
async fn local_path_permissions_detects_writable_and_read_only_directories() {
    let dir = tempdir().expect("tempdir");
    let writable_dir = dir.path().join("writable");
    let ro_dir = dir.path().join("readonly_dir");
    std::fs::create_dir_all(&writable_dir).expect("mkdir writable");
    std::fs::create_dir_all(&ro_dir).expect("mkdir readonly");

    let provider = LocalStorageProvider::new();
    let writable_vpath = fs_path_to_local_virtual(&writable_dir);
    let writable_perms = provider
        .path_permissions(&writable_vpath)
        .await
        .expect("writable perms");
    assert!(!writable_perms.is_read_only);
    assert!(writable_perms.can_write);
    assert!(writable_perms.can_delete);

    let mut perms = std::fs::metadata(&ro_dir).expect("meta").permissions();
    perms.set_readonly(true);
    std::fs::set_permissions(&ro_dir, perms).expect("set readonly");

    let ro_vpath = fs_path_to_local_virtual(&ro_dir);
    let ro_perms = provider
        .path_permissions(&ro_vpath)
        .await
        .expect("ro perms");

    // Restore writability before tempdir drop so cleanup always succeeds.
    let mut restore = std::fs::metadata(&ro_dir).expect("meta").permissions();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        restore.set_mode(0o755);
    }
    #[cfg(not(unix))]
    #[allow(clippy::permissions_set_readonly_false)]
    {
        restore.set_readonly(false);
    }
    let _ = std::fs::set_permissions(&ro_dir, restore);

    // On Unix, `set_readonly(true)` clears write bits (0o555) -> truly read-only.
    // On Windows, `FILE_ATTRIBUTE_READONLY` on a directory is purely Explorer's
    // `desktop.ini` flag (Desktop/Documents/Downloads) and does NOT block writes!
    #[cfg(unix)]
    {
        assert!(ro_perms.is_read_only);
        assert!(!ro_perms.can_write);
        assert!(!ro_perms.can_move);
        assert!(!ro_perms.can_delete);

        // Regression: an unreadable `0000` subdirectory inside a writable parent
        // must NEVER walk up to the writable parent and falsely report writable.
        use std::os::unix::fs::PermissionsExt;
        let denied_dir = writable_dir.join("denied_000");
        std::fs::create_dir_all(&denied_dir).expect("mkdir denied");
        std::fs::set_permissions(&denied_dir, std::fs::Permissions::from_mode(0o000))
            .expect("chmod 000");
        let denied_perms = provider
            .path_permissions(&fs_path_to_local_virtual(&denied_dir))
            .await
            .expect("denied perms");
        let _ = std::fs::set_permissions(&denied_dir, std::fs::Permissions::from_mode(0o755));
        assert!(denied_perms.is_read_only);
        assert!(!denied_perms.can_write);
    }
    #[cfg(windows)]
    {
        assert!(!ro_perms.is_read_only);
        assert!(ro_perms.can_write);
    }
}

#[tokio::test]
async fn local_conflict_resolved_copy_and_move_supports_overwrite_keep_both_and_safety() {
    let dir = tempdir().expect("tempdir");
    let src_dir = dir.path().join("src");
    let dst_dir = dir.path().join("dst");
    std::fs::create_dir_all(&src_dir).expect("mkdir src");
    std::fs::create_dir_all(&dst_dir).expect("mkdir dst");
    std::fs::write(src_dir.join("doc.txt"), b"new-content").expect("write src");
    std::fs::write(dst_dir.join("doc.txt"), b"old-content").expect("write dst");

    let provider = LocalStorageProvider::new();
    let src_v = fs_path_to_local_virtual(&src_dir);
    let dst_v = fs_path_to_local_virtual(&dst_dir);

    // 1. Default overwrite=false raises Conflict without clobbering destination.
    let err = provider
        .copy_item_resolved(&src_v, &dst_v, "doc.txt", "doc.txt", false)
        .await
        .expect_err("must report conflict");
    assert!(matches!(err, CoreError::Conflict(_)));
    assert_eq!(
        std::fs::read(dst_dir.join("doc.txt")).unwrap(),
        b"old-content"
    );

    // 2. Keep Both (renamed dst_name) preserves existing file and writes copy alongside it.
    provider
        .copy_item_resolved(&src_v, &dst_v, "doc.txt", "doc (1).txt", false)
        .await
        .expect("keep both copy");
    assert_eq!(
        std::fs::read(dst_dir.join("doc.txt")).unwrap(),
        b"old-content"
    );
    assert_eq!(
        std::fs::read(dst_dir.join("doc (1).txt")).unwrap(),
        b"new-content"
    );

    // 3. Overwrite=true replaces existing destination file cleanly.
    provider
        .copy_item_resolved(&src_v, &dst_v, "doc.txt", "doc.txt", true)
        .await
        .expect("overwrite copy");
    assert_eq!(
        std::fs::read(dst_dir.join("doc.txt")).unwrap(),
        b"new-content"
    );

    // 4. Same-directory Keep Both duplicates file without touching original.
    provider
        .copy_item_resolved(&src_v, &src_v, "doc.txt", "doc (1).txt", false)
        .await
        .expect("same-dir keep both");
    assert_eq!(
        std::fs::read(src_dir.join("doc.txt")).unwrap(),
        b"new-content"
    );
    assert_eq!(
        std::fs::read(src_dir.join("doc (1).txt")).unwrap(),
        b"new-content"
    );

    // 5. Move with overwrite replaces destination and removes source.
    std::fs::write(src_dir.join("mv.txt"), b"moved-v2").expect("write mv src");
    std::fs::write(dst_dir.join("mv.txt"), b"moved-v1").expect("write mv dst");
    provider
        .move_item_resolved(&src_v, &dst_v, "mv.txt", "mv.txt", true)
        .await
        .expect("overwrite move");
    assert!(!src_dir.join("mv.txt").exists());
    assert_eq!(std::fs::read(dst_dir.join("mv.txt")).unwrap(), b"moved-v2");
}

#[tokio::test]
async fn local_copy_rejects_self_nesting_into_subdirectory() {
    let dir = tempdir().expect("tempdir");
    let src_root = dir.path().join("parent");
    let sub_dir = src_root.join("child");
    std::fs::create_dir_all(&sub_dir).expect("mkdir sub");
    std::fs::write(src_root.join("note.txt"), b"hello").expect("write");

    let provider = LocalStorageProvider::new();
    let src_parent_vpath = fs_path_to_local_virtual(dir.path());
    let dst_child_vpath = fs_path_to_local_virtual(&sub_dir);

    let err = provider
        .copy_items(&src_parent_vpath, &dst_child_vpath, &["parent".to_string()])
        .await
        .expect_err("copying a directory into its own descendant must be rejected");
    let msg = err.to_string().to_lowercase();
    assert!(
        msg.contains("inside itself") || msg.contains("invalid") || msg.contains("sub"),
        "unexpected error: {msg}"
    );
}

#[tokio::test]
async fn local_storage_space_reports_real_volume_capacity() {
    let dir = tempdir().expect("tempdir");
    let provider = LocalStorageProvider::new();
    let vpath = fs_path_to_local_virtual(dir.path());
    let space = provider
        .storage_space(&vpath)
        .await
        .expect("storage_space")
        .expect("host filesystem must report real capacity");
    assert!(space.total_bytes > 0);
    assert!(space.free_bytes >= 0);
    assert!(space.used_bytes >= 0);
    assert!(space.used_bytes <= space.total_bytes);
    assert!(space.free_bytes <= space.total_bytes);
    assert!(!space.is_aggregated);
    assert_eq!(space.mount_count, 1);
}

#[cfg(unix)]
#[tokio::test]
async fn local_copy_rejects_self_nesting_through_symlink_into_uncreated_descendant() {
    use std::os::unix::fs::symlink;

    let dir = tempdir().expect("tempdir");
    let src_root = dir.path().join("alpha");
    let child = src_root.join("inner");
    std::fs::create_dir_all(&child).expect("mkdir child");
    std::fs::write(src_root.join("data.txt"), b"keep").expect("write");

    // Create a symlink outside `alpha` pointing INTO `alpha/inner`.
    let alias_link = dir.path().join("alias_to_inner");
    symlink(&child, &alias_link).expect("symlink");

    let provider = LocalStorageProvider::new();
    let src_parent = fs_path_to_local_virtual(dir.path());
    let dst_via_symlink = fs_path_to_local_virtual(&alias_link);

    let err = provider
        .copy_item_resolved(&src_parent, &dst_via_symlink, "alpha", "new_sub", false)
        .await
        .expect_err("copying alpha into symlinked descendant must be rejected");
    assert!(
        matches!(err, CoreError::InvalidArgument(_)),
        "expected InvalidArgument for symlink self-nesting, got {err:?}"
    );
}
