//! Audited cryptographic primitives for Orbis:
//! - FIPS 180-4 SHA-256 (`sha2`), RFC 2104 HMAC-SHA256 & HMAC-SHA1 (`hmac` + `sha1`)
//! - Authenticated `ChaCha20-Poly1305` AEAD (`enc:v2:`) with Associated Data binding
//!   `"{server_id}\0{norm_prefix}"` for at-rest sealing of `folder_passwords`, plus
//!   read-only legacy `enc:v1:` and plaintext upgrade compatibility
//! - Constant-time byte comparisons (`subtle::ConstantTimeEq`)
//! - Automatic zeroization of derived key material (`zeroize::Zeroizing`)
//! - OS CSPRNG (`getrandom`) with rejection sampling for passwords & pairing PINs

use std::fmt::Write as _;

use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{ChaCha20Poly1305, Nonce};
use hmac::{Hmac, Mac};
use sha1::Sha1 as RustSha1;
use sha2::{Digest, Sha256 as RustSha256};
use subtle::ConstantTimeEq;
use zeroize::Zeroizing;

use crate::error::{CoreError, CoreResult};

type HmacSha256 = Hmac<RustSha256>;
type HmacSha1 = Hmac<RustSha1>;

const SEAL_V1_PREFIX: &str = "enc:v1:";
const SEAL_V2_PREFIX: &str = "enc:v2:";

/// Streaming SHA-256 hasher backed by audited `sha2::Sha256`.
#[derive(Clone, Default)]
pub struct Sha256 {
    inner: RustSha256,
}

impl std::fmt::Debug for Sha256 {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Sha256").finish_non_exhaustive()
    }
}

impl Sha256 {
    pub fn new() -> Self {
        Self {
            inner: RustSha256::new(),
        }
    }

    pub fn update(&mut self, data: &[u8]) {
        self.inner.update(data);
    }

    pub fn finalize_bytes(self) -> [u8; 32] {
        self.inner.finalize().into()
    }

    pub fn finalize_hex(self) -> String {
        hex_encode(&self.finalize_bytes())
    }
}

pub fn sha256(data: &[u8]) -> [u8; 32] {
    let mut h = Sha256::new();
    h.update(data);
    h.finalize_bytes()
}

pub fn hmac_sha256(key: &[u8], data: &[u8]) -> [u8; 32] {
    let Ok(mut mac) = <HmacSha256 as Mac>::new_from_slice(key) else {
        // HMAC accepts keys of any length; this branch is structurally unreachable.
        return [0u8; 32];
    };
    mac.update(data);
    mac.finalize().into_bytes().into()
}

/// RFC 2104 HMAC-SHA1 (used by RFC 6238 TOTP).
pub fn hmac_sha1(key: &[u8], data: &[u8]) -> [u8; 20] {
    let Ok(mut mac) = <HmacSha1 as Mac>::new_from_slice(key) else {
        return [0u8; 20];
    };
    mac.update(data);
    mac.finalize().into_bytes().into()
}

pub fn hex_encode(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len().saturating_mul(2));
    for b in bytes {
        let _ = write!(out, "{b:02x}");
    }
    out
}

pub fn hex_decode(hex: &str) -> Option<Vec<u8>> {
    let bytes = hex.as_bytes();
    let (chunks, remainder) = bytes.as_chunks::<2>();
    if !remainder.is_empty() {
        return None;
    }
    let mut out = Vec::with_capacity(chunks.len());
    for &[hi_b, lo_b] in chunks {
        let hi = char::from(hi_b).to_digit(16)?;
        let lo = char::from(lo_b).to_digit(16)?;
        let byte = u8::try_from((hi << 4) | lo).ok()?;
        out.push(byte);
    }
    Some(out)
}

/// Constant-time slice equality backed by `subtle::ConstantTimeEq`.
pub(crate) fn ct_eq(a: &[u8], b: &[u8]) -> bool {
    a.ct_eq(b).into()
}

fn fill_random(buf: &mut [u8]) -> CoreResult<()> {
    getrandom::getrandom(buf).map_err(|e| CoreError::Io(format!("OS CSPRNG unavailable: {e}")))
}

/// Generates an unbiased alphanumeric secret of `len` characters from OS CSPRNG.
pub fn random_alphanumeric(len: usize) -> CoreResult<String> {
    const ALPHABET: &[u8] = b"ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789";
    let alphabet_len = u8::try_from(ALPHABET.len()).unwrap_or(56);
    // Largest multiple of `alphabet_len` <= 256 to eliminate modulo bias via rejection sampling.
    let limit = 256u16 - (256u16 % u16::from(alphabet_len));
    let mut out = String::with_capacity(len);
    let mut pool = [0u8; 64];
    while out.len() < len {
        fill_random(&mut pool)?;
        for &byte in &pool {
            if u16::from(byte) < limit {
                if let Some(&ch) = ALPHABET.get(usize::from(byte % alphabet_len)) {
                    out.push(char::from(ch));
                    if out.len() == len {
                        break;
                    }
                }
            }
        }
    }
    Ok(out)
}

/// Generates an unbiased 6-digit decimal pairing PIN from OS CSPRNG via rejection sampling.
pub fn random_6digit_pin() -> CoreResult<String> {
    const RANGE: u32 = 1_000_000;
    let limit = u32::MAX - (u32::MAX % RANGE);
    let mut raw = [0u8; 4];
    loop {
        fill_random(&mut raw)?;
        let val = u32::from_le_bytes(raw);
        if val < limit {
            let pin_num = val % RANGE;
            return Ok(format!("{pin_num:06}"));
        }
    }
}

fn derive_subkey(master: &[u8; 32], label: &[u8]) -> Zeroizing<[u8; 32]> {
    Zeroizing::new(hmac_sha256(master, label))
}

fn build_folder_aad(server_id: &str, path_prefix: &str) -> Vec<u8> {
    let norm = crate::models::paths::normalize_virtual_path(path_prefix);
    let mut aad = Vec::with_capacity(server_id.len() + 1 + norm.len());
    aad.extend_from_slice(server_id.as_bytes());
    aad.push(0);
    aad.extend_from_slice(norm.as_bytes());
    aad
}

/// Seals `plaintext` using `ChaCha20-Poly1305` (`enc:v2:<nonce12_hex>:<ct+tag_hex>`)
/// bound via AAD to `(server_id, normalized path_prefix)`.
pub fn seal_secret_v2(
    master_key: &[u8; 32],
    server_id: &str,
    path_prefix: &str,
    plaintext: &str,
) -> CoreResult<String> {
    let aead_key = derive_subkey(master_key, b"orbis-folder-aead-v2");
    let cipher = ChaCha20Poly1305::new(aead_key.as_ref().into());
    let mut nonce_bytes = [0u8; 12];
    fill_random(&mut nonce_bytes)?;
    let nonce = Nonce::from_slice(&nonce_bytes);
    let aad = build_folder_aad(server_id, path_prefix);
    let ct = cipher
        .encrypt(
            nonce,
            Payload {
                msg: plaintext.as_bytes(),
                aad: &aad,
            },
        )
        .map_err(|_| CoreError::Io("failed sealing folder secret".to_string()))?;
    Ok(format!(
        "{SEAL_V2_PREFIX}{}:{}",
        hex_encode(&nonce_bytes),
        hex_encode(&ct)
    ))
}

/// Legacy v1 keystream helper retained strictly for read-only decryption of pre-v3.2.0 rows.
fn legacy_v1_xor_keystream(enc_key: &[u8; 32], nonce: &[u8; 16], data: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(data.len());
    for (block_idx, chunk) in data.chunks(32).enumerate() {
        let Ok(idx_u64) = u64::try_from(block_idx) else {
            break;
        };
        let mut ctr_input = [0u8; 24];
        ctr_input[..16].copy_from_slice(nonce);
        ctr_input[16..24].copy_from_slice(&idx_u64.to_be_bytes());
        let mask = hmac_sha256(enc_key, &ctr_input);
        for (&b, &m) in chunk.iter().zip(mask.iter()) {
            out.push(b ^ m);
        }
    }
    out
}

/// Decrypts an `enc:v2:...`, legacy `enc:v1:...`, or legacy plaintext stored value.
///
/// Returns `Some((plaintext, needs_reseal))` where `needs_reseal` is `true` for
/// legacy `enc:v1:` or plaintext rows that should be transparently upgraded to `enc:v2:`.
pub fn open_secret(
    master_key: Option<&[u8; 32]>,
    server_id: &str,
    path_prefix: &str,
    stored: &str,
) -> Option<(String, bool)> {
    if let Some(rest) = stored.strip_prefix(SEAL_V2_PREFIX) {
        let master_key = master_key?;
        let mut parts = rest.split(':');
        let nonce_bytes = hex_decode(parts.next()?)?;
        let ct = hex_decode(parts.next()?)?;
        if parts.next().is_some() || nonce_bytes.len() != 12 {
            return None;
        }
        let aead_key = derive_subkey(master_key, b"orbis-folder-aead-v2");
        let cipher = ChaCha20Poly1305::new(aead_key.as_ref().into());
        let aad = build_folder_aad(server_id, path_prefix);
        let pt = cipher
            .decrypt(
                Nonce::from_slice(&nonce_bytes),
                Payload {
                    msg: &ct,
                    aad: &aad,
                },
            )
            .ok()?;
        let pt_str = String::from_utf8(pt).ok()?;
        return Some((pt_str, false));
    }

    if let Some(rest) = stored.strip_prefix(SEAL_V1_PREFIX) {
        let master_key = master_key?;
        let mut parts = rest.split(':');
        let nonce_bytes = hex_decode(parts.next()?)?;
        let ct = hex_decode(parts.next()?)?;
        let mac_bytes = hex_decode(parts.next()?)?;
        if parts.next().is_some() || nonce_bytes.len() != 16 || mac_bytes.len() != 32 {
            return None;
        }
        let mut nonce = [0u8; 16];
        nonce.copy_from_slice(&nonce_bytes);
        let enc_key = derive_subkey(master_key, b"orbis-folder-enc-v1");
        let mac_key = derive_subkey(master_key, b"orbis-folder-mac-v1");
        let mut mac_input = Vec::with_capacity(16 + ct.len());
        mac_input.extend_from_slice(&nonce);
        mac_input.extend_from_slice(&ct);
        let expected_mac = hmac_sha256(mac_key.as_ref(), &mac_input);
        if !ct_eq(&mac_bytes, &expected_mac) {
            return None;
        }
        let pt = legacy_v1_xor_keystream(&enc_key, &nonce, &ct);
        let pt_str = String::from_utf8(pt).ok()?;
        return Some((pt_str, true));
    }

    // Legacy plaintext row from pre-vault upgrades; flagged for transparent re-seal.
    Some((stored.to_string(), true))
}

// ------------------------------------------------------------------ RFC 6238 TOTP

/// Decodes RFC 4648 Base32 (case-insensitive, ignoring spaces, hyphens, and `=` padding).
pub fn base32_decode(raw: &str) -> Option<Vec<u8>> {
    let mut buffer: u32 = 0;
    let mut bits_left: u32 = 0;
    let mut out = Vec::new();
    for ch in raw.chars() {
        if ch.is_whitespace() || ch == '-' || ch == '=' {
            continue;
        }
        let val: u32 = match ch.to_ascii_uppercase() {
            upper @ 'A'..='Z' => u32::from(upper) - u32::from('A'),
            digit @ '2'..='7' => u32::from(digit) - u32::from('2') + 26,
            _ => return None,
        };
        buffer = (buffer << 5) | val;
        bits_left += 5;
        if bits_left >= 8 {
            bits_left -= 8;
            let byte = u8::try_from((buffer >> bits_left) & 0xff).ok()?;
            out.push(byte);
        }
    }
    if out.is_empty() {
        None
    } else {
        Some(out)
    }
}

/// Supported RFC 6238 TOTP HMAC hash algorithms.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TotpAlgorithm {
    Sha1,
    Sha256,
}

/// Parsed RFC 6238 TOTP parameters (from raw Base32 secret or `otpauth://totp/...` URI).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TotpConfig {
    pub secret_bytes: Zeroizing<Vec<u8>>,
    pub digits: u32,
    pub period_secs: u64,
    pub algorithm: TotpAlgorithm,
}

/// Parses either a raw Base32 TOTP secret or an `otpauth://totp/...` URI.
pub fn parse_totp_secret(raw: &str) -> Option<TotpConfig> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    let mut digits = 6u32;
    let mut period_secs = 30u64;
    let mut algorithm = TotpAlgorithm::Sha1;
    let secret_str = if trimmed.to_ascii_lowercase().starts_with("otpauth://") {
        let parsed = url::Url::parse(trimmed).ok()?;
        let mut found_secret: Option<String> = None;
        for (k, v) in parsed.query_pairs() {
            if k.eq_ignore_ascii_case("secret") {
                found_secret = Some(v.into_owned());
            } else if k.eq_ignore_ascii_case("digits") {
                if let Ok(d) = v.parse::<u32>() {
                    if (6..=8).contains(&d) {
                        digits = d;
                    }
                }
            } else if k.eq_ignore_ascii_case("period") {
                if let Ok(p) = v.parse::<u64>() {
                    if p > 0 {
                        period_secs = p;
                    }
                }
            } else if k.eq_ignore_ascii_case("algorithm") {
                let norm_alg = v.trim().to_ascii_uppercase();
                algorithm = match norm_alg.as_str() {
                    "SHA1" | "SHA-1" => TotpAlgorithm::Sha1,
                    "SHA256" | "SHA-256" => TotpAlgorithm::Sha256,
                    _ => return None,
                };
            }
        }
        found_secret?
    } else {
        trimmed.to_string()
    };
    let secret_bytes = Zeroizing::new(base32_decode(&secret_str)?);
    Some(TotpConfig {
        secret_bytes,
        digits,
        period_secs,
        algorithm,
    })
}

/// Generates an RFC 6238 TOTP code for `unix_secs` using the configured HMAC algorithm.
pub fn generate_totp_code(raw_secret: &str, unix_secs: u64) -> Option<String> {
    let cfg = parse_totp_secret(raw_secret)?;
    let counter = unix_secs / cfg.period_secs.max(1);
    let counter_bytes = counter.to_be_bytes();
    let mac_vec: Vec<u8> = match cfg.algorithm {
        TotpAlgorithm::Sha1 => hmac_sha1(&cfg.secret_bytes, &counter_bytes).to_vec(),
        TotpAlgorithm::Sha256 => hmac_sha256(&cfg.secret_bytes, &counter_bytes).to_vec(),
    };
    let offset = usize::from(*mac_vec.last()? & 0x0f);
    let b0 = *mac_vec.get(offset)?;
    let b1 = *mac_vec.get(offset + 1)?;
    let b2 = *mac_vec.get(offset + 2)?;
    let b3 = *mac_vec.get(offset + 3)?;
    let binary =
        (u32::from(b0 & 0x7f) << 24) | (u32::from(b1) << 16) | (u32::from(b2) << 8) | u32::from(b3);
    let modulo = 10u32.pow(cfg.digits);
    let code = binary % modulo;
    let width = usize::try_from(cfg.digits).ok()?;
    Some(format!("{code:0width$}"))
}

/// Generates the current system-clock RFC 6238 TOTP code.
pub fn generate_current_totp_code(raw_secret: &str) -> Option<String> {
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .ok()?
        .as_secs();
    generate_totp_code(raw_secret, now)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn legacy_seal_v1_for_test(master_key: &[u8; 32], plaintext: &str) -> String {
        let enc_key = derive_subkey(master_key, b"orbis-folder-enc-v1");
        let mac_key = derive_subkey(master_key, b"orbis-folder-mac-v1");
        let nonce = [0x24u8; 16];
        let ct = legacy_v1_xor_keystream(&enc_key, &nonce, plaintext.as_bytes());
        let mut mac_input = Vec::with_capacity(16 + ct.len());
        mac_input.extend_from_slice(&nonce);
        mac_input.extend_from_slice(&ct);
        let mac = hmac_sha256(mac_key.as_ref(), &mac_input);
        format!(
            "{SEAL_V1_PREFIX}{}:{}:{}",
            hex_encode(&nonce),
            hex_encode(&ct),
            hex_encode(&mac)
        )
    }

    #[test]
    fn sha256_matches_nist_vector() {
        assert_eq!(
            hex_encode(&sha256(b"abc")),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }

    #[test]
    fn seal_v2_round_trip_aad_binding_and_tamper_detection() {
        let key = [0x42u8; 32];
        let sealed = seal_secret_v2(&key, "srv-1", "/Private", "folder-secret-密码!").unwrap();
        assert!(sealed.starts_with(SEAL_V2_PREFIX));
        assert!(!sealed.contains("folder-secret"));
        assert_eq!(
            open_secret(Some(&key), "srv-1", "/Private", &sealed),
            Some(("folder-secret-密码!".to_string(), false))
        );
        // Row-swap across different server_id or path_prefix must fail AAD authentication.
        assert!(open_secret(Some(&key), "srv-2", "/Private", &sealed).is_none());
        assert!(open_secret(Some(&key), "srv-1", "/Other", &sealed).is_none());
        // Wrong key or tampered ciphertext fails authentication cleanly.
        assert!(open_secret(Some(&[0x11u8; 32]), "srv-1", "/Private", &sealed).is_none());
        let tampered = format!("{sealed}00");
        assert!(open_secret(Some(&key), "srv-1", "/Private", &tampered).is_none());
    }

    #[test]
    fn open_secret_reads_legacy_v1_and_plaintext_with_reseal_flag() {
        let key = [0x42u8; 32];
        let v1 = legacy_seal_v1_for_test(&key, "legacy-v1-secret");
        assert_eq!(
            open_secret(Some(&key), "srv-1", "/Secret", &v1),
            Some(("legacy-v1-secret".to_string(), true))
        );
        assert!(open_secret(Some(&[0x99u8; 32]), "srv-1", "/Secret", &v1).is_none());
        assert_eq!(
            open_secret(Some(&key), "srv-1", "/Secret", "legacy-plain"),
            Some(("legacy-plain".to_string(), true))
        );
    }

    #[test]
    fn totp_matches_rfc_6238_sha1_vectors_and_otpauth_uri() {
        const RFC_KEY_B32: &str = "GEZD GNBV GY3T QOJQ GEZD GNBV GY3T QOJQ";
        assert_eq!(
            generate_totp_code(RFC_KEY_B32, 59).as_deref(),
            Some("287082")
        );
        assert_eq!(
            generate_totp_code(RFC_KEY_B32, 1_111_111_109).as_deref(),
            Some("081804")
        );
        assert_eq!(
            generate_totp_code(RFC_KEY_B32, 1_234_567_890).as_deref(),
            Some("005924")
        );
        let uri = "otpauth://totp/OpenList:admin?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=OpenList&digits=8&period=30";
        assert_eq!(generate_totp_code(uri, 59).as_deref(), Some("94287082"));
        assert!(parse_totp_secret("not-valid-***").is_none());
    }

    #[test]
    fn random_generators_produce_valid_unbiased_outputs() {
        let pwd = random_alphanumeric(20).unwrap();
        assert_eq!(pwd.len(), 20);
        assert!(pwd.chars().all(|c| c.is_ascii_alphanumeric()));
        let pin = random_6digit_pin().unwrap();
        assert_eq!(pin.len(), 6);
        assert!(pin.chars().all(|c| c.is_ascii_digit()));
        assert!(ct_eq(b"abcdef", b"abcdef"));
        assert!(!ct_eq(b"abcdef", b"abcdeg"));
        assert!(!ct_eq(b"abc", b"abcd"));
    }
}
