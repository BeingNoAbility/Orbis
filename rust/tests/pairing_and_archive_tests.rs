//! Integration tests for Android TV LAN QR pairing server and HTTP Range ZIP/CBZ peeker.

use std::io::Write;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::Duration;

use flate2::write::DeflateEncoder;
use flate2::Compression;
use rust_lib_orbis::archive::{extract_zip_entry, peek_zip_entries};
use rust_lib_orbis::models::{ResolvedStream, ServerType};
use rust_lib_orbis::proxy::pairing::PairingServer;
use wiremock::matchers::path;
use wiremock::{Mock, MockServer, Request, Respond, ResponseTemplate};

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn pairing_server_validates_token_pin_and_blocks_replay() {
    let runtime = tokio::runtime::Handle::current();
    let server = PairingServer::start(&runtime, "127.0.0.1:0").await.unwrap();
    let url = server.pairing_url("127.0.0.1");
    let client = reqwest::Client::new();

    // Wrong token -> 403
    let bad_url = format!("http://127.0.0.1:{}/pair/wrongtoken", server.port());
    assert_eq!(
        client.get(&bad_url).send().await.unwrap().status().as_u16(),
        403
    );

    // Valid GET -> 200 bilingual HTML form (Chinese + English)
    let form_resp = client.get(&url).send().await.unwrap();
    assert_eq!(form_resp.status().as_u16(), 200);
    let html = form_resp.text().await.unwrap();
    assert!(html.contains("Orbis TV"));
    assert!(html.contains("配对媒体站点到 Orbis TV"));

    // Wrong PIN with Accept-Language: zh-CN -> localized Chinese 401 message
    let bad_pin = client
        .post(&url)
        .header("Accept-Language", "zh-CN")
        .json(&serde_json::json!({
            "pin": "000000",
            "name": "Home NAS",
            "server_type": "openlist",
            "base_url": "http://192.168.1.50:5244",
            "username": "admin",
            "password": "secret"
        }))
        .send()
        .await
        .unwrap();
    // If random PIN happened to be 000000, use 111111 instead.
    if server.pin() != "000000" {
        assert_eq!(bad_pin.status().as_u16(), 401);
        assert!(bad_pin.text().await.unwrap().contains("配对码不正确"));
    }

    // Valid PIN -> 200 and notifies TV waiter
    let ok_resp = client
        .post(&url)
        .json(&serde_json::json!({
            "pin": server.pin(),
            "name": "Living Room OpenList",
            "server_type": "openlist",
            "base_url": "http://192.168.1.50:5244/",
            "username": "admin",
            "password": "tv-password"
        }))
        .send()
        .await
        .unwrap();
    assert_eq!(ok_resp.status().as_u16(), 200);

    let paired = tokio::time::timeout(Duration::from_secs(2), server.wait_for_config())
        .await
        .unwrap()
        .unwrap();
    assert_eq!(paired.name, "Living Room OpenList");
    assert_eq!(paired.server_type, ServerType::OpenList);
    assert_eq!(paired.base_url, "http://192.168.1.50:5244");
    assert_eq!(paired.password, "tv-password");

    // Replay -> 410 Gone
    let replay = client
        .post(&url)
        .json(&serde_json::json!({
            "pin": server.pin(),
            "name": "Replay",
            "server_type": "openlist",
            "base_url": "http://192.168.1.50:5244"
        }))
        .send()
        .await
        .unwrap();
    assert_eq!(replay.status().as_u16(), 410);
}

/// Builds a minimal valid ZIP archive containing STORE and DEFLATE entries.
fn build_test_zip(entries: &[(&str, &[u8], bool)]) -> Vec<u8> {
    let mut out = Vec::new();
    let mut cd = Vec::new();

    for &(name, data, deflate) in entries {
        let local_offset = u32::try_from(out.len()).unwrap();
        let (method, payload): (u16, Vec<u8>) = if deflate {
            let mut enc = DeflateEncoder::new(Vec::new(), Compression::default());
            enc.write_all(data).unwrap();
            (8, enc.finish().unwrap())
        } else {
            (0, data.to_vec())
        };
        let name_bytes = name.as_bytes();
        let comp_len = u32::try_from(payload.len()).unwrap();
        let uncomp_len = u32::try_from(data.len()).unwrap();
        let name_len = u16::try_from(name_bytes.len()).unwrap();
        let crc = crc32fast::hash(data);

        // Local file header
        out.extend_from_slice(&0x0403_4b50u32.to_le_bytes());
        out.extend_from_slice(&20u16.to_le_bytes()); // version
        out.extend_from_slice(&0u16.to_le_bytes()); // flags
        out.extend_from_slice(&method.to_le_bytes());
        out.extend_from_slice(&0u16.to_le_bytes()); // time
        out.extend_from_slice(&0u16.to_le_bytes()); // date
        out.extend_from_slice(&crc.to_le_bytes()); // real IEEE 802.3 CRC-32
        out.extend_from_slice(&comp_len.to_le_bytes());
        out.extend_from_slice(&uncomp_len.to_le_bytes());
        out.extend_from_slice(&name_len.to_le_bytes());
        out.extend_from_slice(&0u16.to_le_bytes()); // extra len
        out.extend_from_slice(name_bytes);
        out.extend_from_slice(&payload);

        // Central directory header
        cd.extend_from_slice(&0x0201_4b50u32.to_le_bytes());
        cd.extend_from_slice(&20u16.to_le_bytes()); // version made by
        cd.extend_from_slice(&20u16.to_le_bytes()); // version needed
        cd.extend_from_slice(&0u16.to_le_bytes()); // flags
        cd.extend_from_slice(&method.to_le_bytes());
        cd.extend_from_slice(&0u16.to_le_bytes()); // time
        cd.extend_from_slice(&0u16.to_le_bytes()); // date
        cd.extend_from_slice(&crc.to_le_bytes()); // crc32
        cd.extend_from_slice(&comp_len.to_le_bytes());
        cd.extend_from_slice(&uncomp_len.to_le_bytes());
        cd.extend_from_slice(&name_len.to_le_bytes());
        cd.extend_from_slice(&0u16.to_le_bytes()); // extra len
        cd.extend_from_slice(&0u16.to_le_bytes()); // comment len
        cd.extend_from_slice(&0u16.to_le_bytes()); // disk start
        cd.extend_from_slice(&0u16.to_le_bytes()); // internal attr
        cd.extend_from_slice(&0u32.to_le_bytes()); // external attr
        cd.extend_from_slice(&local_offset.to_le_bytes());
        cd.extend_from_slice(name_bytes);
    }

    let cd_offset = u32::try_from(out.len()).unwrap();
    let cd_size = u32::try_from(cd.len()).unwrap();
    out.extend_from_slice(&cd);

    // End of Central Directory (EOCD)
    let count = u16::try_from(entries.len()).unwrap();
    out.extend_from_slice(&0x0605_4b50u32.to_le_bytes());
    out.extend_from_slice(&0u16.to_le_bytes()); // disk
    out.extend_from_slice(&0u16.to_le_bytes()); // cd disk
    out.extend_from_slice(&count.to_le_bytes());
    out.extend_from_slice(&count.to_le_bytes());
    out.extend_from_slice(&cd_size.to_le_bytes());
    out.extend_from_slice(&cd_offset.to_le_bytes());
    out.extend_from_slice(&0u16.to_le_bytes()); // comment len
    out
}

struct ZipRangeResponder {
    archive: Vec<u8>,
    bytes_served: Arc<AtomicUsize>,
}

impl Respond for ZipRangeResponder {
    fn respond(&self, req: &Request) -> ResponseTemplate {
        if let Some(range) = req.headers.get("range").and_then(|v| v.to_str().ok()) {
            if let Some(spec) = range.strip_prefix("bytes=") {
                if let Some((s, e)) = spec.split_once('-') {
                    if let (Ok(start), Ok(end)) = (s.parse::<usize>(), e.parse::<usize>()) {
                        let end = end.min(self.archive.len() - 1);
                        let slice = self.archive[start..=end].to_vec();
                        self.bytes_served.fetch_add(slice.len(), Ordering::SeqCst);
                        return ResponseTemplate::new(206)
                            .insert_header(
                                "content-range",
                                format!("bytes {start}-{end}/{}", self.archive.len()).as_str(),
                            )
                            .set_body_bytes(slice);
                    }
                }
            }
        }
        ResponseTemplate::new(200).set_body_bytes(self.archive.clone())
    }
}

#[tokio::test]
async fn zip_peeker_lists_and_extracts_entries_over_http_range() {
    let big_page = vec![0xABu8; 100 * 1024]; // 100 KiB stored image
    let comic_text =
        b"Chapter 1: Orbis HTTP Range Archive Peeker works without downloading the full CBZ!";
    let archive = build_test_zip(&[
        ("chapter01/", &[], false),
        ("chapter01/001.jpg", &big_page, false),
        ("chapter01/notes.txt", comic_text, true),
    ]);

    let server = MockServer::start().await;
    let bytes_served = Arc::new(AtomicUsize::new(0));
    Mock::given(path("/manga.cbz"))
        .respond_with(ZipRangeResponder {
            archive: archive.clone(),
            bytes_served: Arc::clone(&bytes_served),
        })
        .mount(&server)
        .await;

    let stream = ResolvedStream {
        url: format!("{}/manga.cbz", server.uri()),
        headers: vec![],
        content_length: Some(i64::try_from(archive.len()).unwrap()),
        accept_ranges: true,
        expires_at: None,
    };
    let client = reqwest::Client::new();

    let entries = peek_zip_entries(&client, &stream).await.unwrap();
    assert_eq!(entries.len(), 3);
    assert!(entries[0].is_dir);
    assert_eq!(entries[1].name, "chapter01/001.jpg");
    assert_eq!(entries[1].uncompressed_size, 100 * 1024);
    assert_eq!(entries[2].name, "chapter01/notes.txt");
    assert_eq!(entries[2].compression_method, 8); // DEFLATE

    // Peeking must NOT download the entire 100+ KiB archive!
    assert!(
        bytes_served.load(Ordering::SeqCst) < archive.len(),
        "peeking should only fetch the tail 64 KiB, served {} of {}",
        bytes_served.load(Ordering::SeqCst),
        archive.len()
    );

    // On-demand single-entry DEFLATE extraction
    let extracted_txt = extract_zip_entry(&client, &stream, &entries[2])
        .await
        .unwrap();
    assert_eq!(extracted_txt, comic_text);

    // On-demand single-entry STORE extraction
    let extracted_img = extract_zip_entry(&client, &stream, &entries[1])
        .await
        .unwrap();
    assert_eq!(extracted_img, big_page);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn pairing_server_shutdown_releases_listener_and_exits_waiter() {
    let runtime = tokio::runtime::Handle::current();
    let server = Arc::new(PairingServer::start(&runtime, "127.0.0.1:0").await.unwrap());
    let port = server.port();

    let wait_task = tokio::spawn({
        let s = Arc::clone(&server);
        async move { s.wait_for_config().await }
    });
    tokio::time::sleep(Duration::from_millis(30)).await;

    server.shutdown();

    let wait_res = tokio::time::timeout(Duration::from_secs(2), wait_task)
        .await
        .expect("wait_for_config must exit promptly after shutdown")
        .expect("wait task must not panic");
    assert!(
        wait_res.is_none(),
        "shutdown without pairing submission must resolve None"
    );

    // Confirm the bound TCP port was actually released (no leaked accept loop).
    let mut rebound = false;
    for _ in 0..20 {
        if tokio::net::TcpListener::bind(("127.0.0.1", port))
            .await
            .is_ok()
        {
            rebound = true;
            break;
        }
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
    assert!(
        rebound,
        "TCP port {port} must be released after PairingServer::shutdown"
    );
}

#[tokio::test]
async fn zip_extract_enforces_64mib_decompression_cap() {
    use rust_lib_orbis::archive::ArchiveEntry;

    // A declared uncompressed size above 64 MiB must fail immediately before reading.
    let oversized_entry = ArchiveEntry {
        name: "bomb.bin".to_string(),
        compressed_size: 1024,
        uncompressed_size: 65 * 1024 * 1024,
        compression_method: 8,
        local_header_offset: 0,
        is_dir: false,
        crc32: 0,
    };
    let stream = ResolvedStream {
        url: "http://127.0.0.1:1/unused.zip".to_string(),
        headers: vec![],
        content_length: Some(4096),
        accept_ranges: true,
        expires_at: None,
    };
    let client = reqwest::Client::new();
    let err = extract_zip_entry(&client, &stream, &oversized_entry)
        .await
        .expect_err("oversized entry must be rejected by 64 MiB zip-bomb guard");
    assert!(
        err.to_string().contains("64 MiB"),
        "expected 64 MiB limit message, got: {err}"
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn pairing_server_shutdown_releases_tcp_port_immediately() {
    let runtime = tokio::runtime::Handle::current();
    let server = PairingServer::start(&runtime, "127.0.0.1:0").await.unwrap();
    let url = server.pairing_url("127.0.0.1");
    let client = reqwest::Client::new();

    assert_eq!(
        client.get(&url).send().await.unwrap().status().as_u16(),
        200
    );
    server.shutdown();
    tokio::time::sleep(Duration::from_millis(50)).await;
    assert!(
        client.get(&url).send().await.is_err(),
        "pairing port must refuse connections immediately after shutdown()"
    );
}

#[test]
fn zip_decodes_gbk_shift_jis_and_zip64_extra_field() {
    use rust_lib_orbis::archive::{decode_zip_filename, parse_central_directory};

    // 1. Legacy non-UTF8 GBK Chinese filename
    let (gbk_bytes, _, _) = encoding_rs::GB18030.encode("漫画/第一话.jpg");
    assert_eq!(decode_zip_filename(&gbk_bytes, 0), "漫画/第一话.jpg");

    // 2. Legacy non-UTF8 Shift-JIS Japanese filename
    let (sjis_bytes, _, _) = encoding_rs::SHIFT_JIS.encode("アニメ/テスト.txt");
    assert_eq!(decode_zip_filename(&sjis_bytes, 0), "アニメ/テスト.txt");

    // 3. Synthetic Central Directory entry using ZIP64 (0x0001) extra field for >4 GiB values
    let name = b"big_4k_movie.mkv";
    let uncomp64: u64 = 6_000_000_000; // ~5.6 GiB
    let comp64: u64 = 5_500_000_000;
    let offset64: u64 = 4_500_000_000;
    let mut extra = Vec::new();
    extra.extend_from_slice(&0x0001u16.to_le_bytes()); // ZIP64 tag
    extra.extend_from_slice(&24u16.to_le_bytes()); // 3 x u64
    extra.extend_from_slice(&uncomp64.to_le_bytes());
    extra.extend_from_slice(&comp64.to_le_bytes());
    extra.extend_from_slice(&offset64.to_le_bytes());

    let mut cd = Vec::new();
    cd.extend_from_slice(&0x0201_4b50u32.to_le_bytes()); // CD signature
    cd.extend_from_slice(&45u16.to_le_bytes()); // version made by
    cd.extend_from_slice(&45u16.to_le_bytes()); // version needed
    cd.extend_from_slice(&0x0800u16.to_le_bytes()); // UTF-8 flag
    cd.extend_from_slice(&0u16.to_le_bytes()); // STORE
    cd.extend_from_slice(&0u16.to_le_bytes()); // mod time
    cd.extend_from_slice(&0u16.to_le_bytes()); // mod date
    cd.extend_from_slice(&0xDEAD_BEEFu32.to_le_bytes()); // crc32
    cd.extend_from_slice(&0xFFFF_FFFFu32.to_le_bytes()); // comp sentinel
    cd.extend_from_slice(&0xFFFF_FFFFu32.to_le_bytes()); // uncomp sentinel
    cd.extend_from_slice(&u16::try_from(name.len()).unwrap().to_le_bytes());
    cd.extend_from_slice(&u16::try_from(extra.len()).unwrap().to_le_bytes());
    cd.extend_from_slice(&0u16.to_le_bytes()); // comment len
    cd.extend_from_slice(&0u16.to_le_bytes()); // disk start
    cd.extend_from_slice(&0u16.to_le_bytes()); // internal attrs
    cd.extend_from_slice(&0u32.to_le_bytes()); // external attrs
    cd.extend_from_slice(&0xFFFF_FFFFu32.to_le_bytes()); // offset sentinel
    cd.extend_from_slice(name);
    cd.extend_from_slice(&extra);

    let entries = parse_central_directory(&cd).expect("parse zip64 cd");
    assert_eq!(entries.len(), 1);
    assert_eq!(entries[0].name, "big_4k_movie.mkv");
    assert_eq!(
        entries[0].uncompressed_size,
        i64::try_from(uncomp64).unwrap()
    );
    assert_eq!(entries[0].compressed_size, i64::try_from(comp64).unwrap());
    assert_eq!(
        entries[0].local_header_offset,
        i64::try_from(offset64).unwrap()
    );
    assert_eq!(entries[0].crc32, 0xDEAD_BEEF);
}

#[tokio::test]
async fn zip_extract_rejects_corrupted_crc32() {
    let payload = b"integrity-checked-payload".to_vec();
    let mut archive = build_test_zip(&[("check.txt", &payload[..], false)]);
    // Corrupt one payload byte inside the local file data without updating header CRC-32.
    let needle = b"integrity-checked-payload";
    let pos = archive
        .windows(needle.len())
        .position(|w| w == needle)
        .expect("payload bytes");
    archive[pos] ^= 0xFF;

    let server = MockServer::start().await;
    let bytes_served = Arc::new(AtomicUsize::new(0));
    Mock::given(path("/corrupt.zip"))
        .respond_with(ZipRangeResponder {
            archive: archive.clone(),
            bytes_served,
        })
        .mount(&server)
        .await;

    let stream = ResolvedStream {
        url: format!("{}/corrupt.zip", server.uri()),
        headers: vec![],
        content_length: Some(i64::try_from(archive.len()).unwrap()),
        accept_ranges: true,
        expires_at: None,
    };
    let client = reqwest::Client::new();
    let entries = peek_zip_entries(&client, &stream).await.unwrap();
    let err = extract_zip_entry(&client, &stream, &entries[0])
        .await
        .expect_err("corrupted byte must fail CRC-32 verification");
    assert!(
        err.to_string().contains("CRC-32"),
        "expected CRC-32 error message, got: {err}"
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn pairing_server_rejects_oversized_body_and_unknown_server_type() {
    let runtime = tokio::runtime::Handle::current();
    let server = PairingServer::start(&runtime, "127.0.0.1:0").await.unwrap();
    let url = server.pairing_url("127.0.0.1");
    let client = reqwest::Client::new();

    // Unknown server_type must return 400 (never silently default to WebDAV).
    let bad_type = client
        .post(&url)
        .json(&serde_json::json!({
            "pin": server.pin(),
            "name": "Bad Type",
            "server_type": "ftp",
            "base_url": "http://192.168.1.50:5244"
        }))
        .send()
        .await
        .unwrap();
    assert_eq!(bad_type.status().as_u16(), 400);

    // Body exceeding 8 KiB cap must return 413 Payload Too Large.
    let huge_body = serde_json::json!({
        "pin": server.pin(),
        "name": "A".repeat(16 * 1024),
        "server_type": "openlist",
        "base_url": "http://192.168.1.50:5244"
    });
    let oversized = client.post(&url).json(&huge_body).send().await.unwrap();
    assert_eq!(oversized.status().as_u16(), 413);
}

#[tokio::test]
async fn zip_peeker_rejects_non_2xx_head_and_zero_crc32_on_non_empty_entry() {
    use wiremock::matchers::method;

    let server = MockServer::start().await;
    Mock::given(method("HEAD"))
        .and(path("/missing.zip"))
        .respond_with(ResponseTemplate::new(404).insert_header("Content-Length", "128"))
        .mount(&server)
        .await;

    let missing_stream = ResolvedStream {
        url: format!("{}/missing.zip", server.uri()),
        headers: vec![],
        content_length: None,
        accept_ranges: true,
        expires_at: None,
    };
    let client = reqwest::Client::new();
    let head_err = peek_zip_entries(&client, &missing_stream)
        .await
        .expect_err("non-2xx HEAD must fail instead of trusting error page Content-Length");
    assert!(
        head_err.to_string().contains("404"),
        "expected HTTP 404 error, got: {head_err}"
    );

    // Non-empty entry with forged crc32 == 0 in BOTH local header and central directory
    // must NOT bypass CRC-32 verification!
    let mut archive = build_test_zip(&[("payload.txt", b"hello-world", false)]);
    archive[14..18].copy_from_slice(&0u32.to_le_bytes());
    Mock::given(path("/forged.zip"))
        .respond_with(ZipRangeResponder {
            archive: archive.clone(),
            bytes_served: Arc::new(AtomicUsize::new(0)),
        })
        .mount(&server)
        .await;

    let forged_stream = ResolvedStream {
        url: format!("{}/forged.zip", server.uri()),
        headers: vec![],
        content_length: Some(i64::try_from(archive.len()).unwrap()),
        accept_ranges: true,
        expires_at: None,
    };
    let mut entries = peek_zip_entries(&client, &forged_stream).await.unwrap();
    entries[0].crc32 = 0;
    let crc_err = extract_zip_entry(&client, &forged_stream, &entries[0])
        .await
        .expect_err("non-empty entry with forged crc32 == 0 must fail verification");
    assert!(
        crc_err.to_string().contains("CRC-32"),
        "expected CRC-32 mismatch, got: {crc_err}"
    );
}
