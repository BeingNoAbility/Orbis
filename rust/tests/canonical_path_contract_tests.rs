//! Cross-layer canonical path contract tests executing 100% of the 73 shared
//! vectors in `test/fixtures/canonical_path_vectors.json`.

use serde::Deserialize;

use rust_lib_orbis::models::{validate_entry_name, validate_virtual_path};
use rust_lib_orbis::storage::local::validate_local_virtual_path_for_platform;

#[derive(Debug, Deserialize)]
struct PathContractFixture {
    virtual_paths: Vec<VirtualPathVector>,
    local_paths: Vec<LocalPathVector>,
    entry_names: Vec<EntryNameVector>,
}

#[derive(Debug, Deserialize)]
struct VirtualPathVector {
    name: String,
    input: String,
    expected: Option<String>,
    expect_err: bool,
}

#[derive(Debug, Deserialize)]
struct LocalPathVector {
    name: String,
    input: String,
    platform: String,
    expected: Option<String>,
    expect_err: bool,
}

#[derive(Debug, Deserialize)]
struct EntryNameVector {
    name: String,
    input: String,
    valid: bool,
}

fn load_fixture() -> PathContractFixture {
    let manifest_dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR"));
    let fixture_path = manifest_dir.join("../test/fixtures/canonical_path_vectors.json");
    let raw = std::fs::read_to_string(&fixture_path)
        .unwrap_or_else(|e| panic!("failed reading {}: {e}", fixture_path.display()));
    serde_json::from_str(&raw).expect("valid canonical_path_vectors.json")
}

#[test]
fn all_73_canonical_path_contract_vectors_pass() {
    let fixture = load_fixture();
    let total = fixture.virtual_paths.len() + fixture.local_paths.len() + fixture.entry_names.len();
    assert_eq!(
        total, 73,
        "expected exactly 73 shared canonical path vectors (got {total})"
    );

    // 1. Layer-1 remote/virtual paths (23 vectors).
    for vec in &fixture.virtual_paths {
        let res = validate_virtual_path(&vec.input);
        if vec.expect_err {
            assert!(
                res.is_err(),
                "virtual_paths[{}] ({:?}) should have failed, got {:?}",
                vec.name,
                vec.input,
                res
            );
        } else {
            let actual = res.unwrap_or_else(|e| {
                panic!(
                    "virtual_paths[{}] ({:?}) unexpectedly failed: {e}",
                    vec.name, vec.input
                )
            });
            assert_eq!(
                Some(actual.as_str()),
                vec.expected.as_deref(),
                "virtual_paths[{}] ({:?}) mismatch",
                vec.name,
                vec.input
            );
        }
    }

    // 2. Layer-2 local paths across any/windows/unix/android (31 vectors).
    for vec in &fixture.local_paths {
        let is_android = vec.platform == "android";
        let res = validate_local_virtual_path_for_platform(&vec.input, is_android);
        if vec.expect_err {
            assert!(
                res.is_err(),
                "local_paths[{}] ({:?}, platform={}) should have failed, got {:?}",
                vec.name,
                vec.input,
                vec.platform,
                res
            );
        } else {
            let actual = res.unwrap_or_else(|e| {
                panic!(
                    "local_paths[{}] ({:?}, platform={}) unexpectedly failed: {e}",
                    vec.name, vec.input, vec.platform
                )
            });
            assert_eq!(
                Some(actual.as_str()),
                vec.expected.as_deref(),
                "local_paths[{}] ({:?}, platform={}) mismatch",
                vec.name,
                vec.input,
                vec.platform
            );
        }
    }

    // 3. Entry basename validation (19 vectors).
    for vec in &fixture.entry_names {
        let res = validate_entry_name(&vec.input);
        assert_eq!(
            res.is_ok(),
            vec.valid,
            "entry_names[{}] ({:?}): expected valid={}, got {:?}",
            vec.name,
            vec.input,
            vec.valid,
            res
        );
    }
}
