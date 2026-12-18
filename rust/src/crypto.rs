//! Lightweight zero-dependency cryptographic helpers (FIPS 180-4 SHA-256,
//! RFC 2104 HMAC-SHA256, and Encrypt-then-MAC authenticated secret sealing)
//! used for sidecar integrity checks and at-rest encryption of `folder_passwords`.

use std::fmt::Write as _;

/// Streaming FIPS 180-4 SHA-256 hasher.
#[derive(Clone)]
pub struct Sha256 {
    state: [u32; 8],
    buf: [u8; 64],
    buf_len: usize,
    total_bits: u64,
}

impl Default for Sha256 {
    fn default() -> Self {
        Self::new()
    }
}

impl Sha256 {
    const K: [u32; 64] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4,
        0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe,
        0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f,
        0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
        0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc,
        0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
        0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116,
        0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7,
        0xc67178f2,
    ];

    pub fn new() -> Self {
        Self {
            state: [
                0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab,
                0x5be0cd19,
            ],
            buf: [0u8; 64],
            buf_len: 0,
            total_bits: 0,
        }
    }

    fn compress(state: &mut [u32; 8], block: &[u8; 64]) {
        let mut w = [0u32; 64];
        for i in 0..16 {
            w[i] = u32::from_be_bytes([
                block[i * 4],
                block[i * 4 + 1],
                block[i * 4 + 2],
                block[i * 4 + 3],
            ]);
        }
        for i in 16..64 {
            let s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3);
            let s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16]
                .wrapping_add(s0)
                .wrapping_add(w[i - 7])
                .wrapping_add(s1);
        }
        let [mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut h] = *state;
        for (&k, &wi) in Self::K.iter().zip(w.iter()) {
            let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
            let ch = (e & f) ^ ((!e) & g);
            let t1 = h
                .wrapping_add(s1)
                .wrapping_add(ch)
                .wrapping_add(k)
                .wrapping_add(wi);
            let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
            let maj = (a & b) ^ (a & c) ^ (b & c);
            let t2 = s0.wrapping_add(maj);
            h = g;
            g = f;
            f = e;
            e = d.wrapping_add(t1);
            d = c;
            c = b;
            b = a;
            a = t1.wrapping_add(t2);
        }
        state[0] = state[0].wrapping_add(a);
        state[1] = state[1].wrapping_add(b);
        state[2] = state[2].wrapping_add(c);
        state[3] = state[3].wrapping_add(d);
        state[4] = state[4].wrapping_add(e);
        state[5] = state[5].wrapping_add(f);
        state[6] = state[6].wrapping_add(g);
        state[7] = state[7].wrapping_add(h);
    }

    pub fn update(&mut self, mut data: &[u8]) {
        self.total_bits = self.total_bits.wrapping_add((data.len() as u64) * 8);
        if self.buf_len > 0 {
            let need = 64 - self.buf_len;
            if data.len() < need {
                self.buf[self.buf_len..self.buf_len + data.len()].copy_from_slice(data);
                self.buf_len += data.len();
                return;
            }
            self.buf[self.buf_len..64].copy_from_slice(&data[..need]);
            let block = self.buf;
            Self::compress(&mut self.state, &block);
            self.buf_len = 0;
            data = &data[need..];
        }
        while data.len() >= 64 {
            let mut block = [0u8; 64];
            block.copy_from_slice(&data[..64]);
            Self::compress(&mut self.state, &block);
            data = &data[64..];
        }
        if !data.is_empty() {
            self.buf[..data.len()].copy_from_slice(data);
            self.buf_len = data.len();
        }
    }

    pub fn finalize_bytes(mut self) -> [u8; 32] {
        self.buf[self.buf_len] = 0x80;
        self.buf_len += 1;
        if self.buf_len > 56 {
            for b in &mut self.buf[self.buf_len..64] {
                *b = 0;
            }
            let block = self.buf;
            Self::compress(&mut self.state, &block);
            self.buf_len = 0;
        }
        for b in &mut self.buf[self.buf_len..56] {
            *b = 0;
        }
        self.buf[56..64].copy_from_slice(&self.total_bits.to_be_bytes());
        let block = self.buf;
        Self::compress(&mut self.state, &block);
        let mut out = [0u8; 32];
        for (i, word) in self.state.iter().enumerate() {
            out[i * 4..i * 4 + 4].copy_from_slice(&word.to_be_bytes());
        }
        out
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
    let mut k_block = [0u8; 64];
    if key.len() > 64 {
        let hashed = sha256(key);
        k_block[..32].copy_from_slice(&hashed);
    } else {
        k_block[..key.len()].copy_from_slice(key);
    }
    let mut ipad = [0x36u8; 64];
    let mut opad = [0x5cu8; 64];
    for i in 0..64 {
        ipad[i] ^= k_block[i];
        opad[i] ^= k_block[i];
    }
    let mut inner = Sha256::new();
    inner.update(&ipad);
    inner.update(data);
    let inner_digest = inner.finalize_bytes();

    let mut outer = Sha256::new();
    outer.update(&opad);
    outer.update(&inner_digest);
    outer.finalize_bytes()
}

pub fn hex_encode(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        let _ = write!(out, "{b:02x}");
    }
    out
}

pub fn hex_decode(hex: &str) -> Option<Vec<u8>> {
    let bytes = hex.as_bytes();
    if !bytes.len().is_multiple_of(2) {
        return None;
    }
    let mut out = Vec::with_capacity(bytes.len() / 2);
    for pair in bytes.as_chunks::<2>().0 {
        let hi = (pair[0] as char).to_digit(16)?;
        let lo = (pair[1] as char).to_digit(16)?;
        out.push(((hi << 4) | lo) as u8);
    }
    Some(out)
}

const SEAL_PREFIX: &str = "enc:v1:";

fn derive_subkey(master: &[u8; 32], label: &[u8]) -> [u8; 32] {
    hmac_sha256(master, label)
}

fn xor_keystream(enc_key: &[u8; 32], nonce: &[u8; 16], data: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(data.len());
    for (block_idx, chunk) in data.chunks(32).enumerate() {
        let mut ctr_input = [0u8; 24];
        ctr_input[..16].copy_from_slice(nonce);
        ctr_input[16..24].copy_from_slice(&(block_idx as u64).to_be_bytes());
        let mask = hmac_sha256(enc_key, &ctr_input);
        for (b, m) in chunk.iter().zip(mask.iter()) {
            out.push(b ^ m);
        }
    }
    out
}

pub(crate) fn ct_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (&x, &y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

/// Encrypts `plaintext` with Encrypt-then-MAC (`enc:v1:<nonce>:<ct>:<mac>`).
pub fn seal_secret(master_key: &[u8; 32], plaintext: &str) -> String {
    let enc_key = derive_subkey(master_key, b"orbis-folder-enc-v1");
    let mac_key = derive_subkey(master_key, b"orbis-folder-mac-v1");
    let nonce = *uuid::Uuid::new_v4().as_bytes();
    let ct = xor_keystream(&enc_key, &nonce, plaintext.as_bytes());
    let mut mac_input = Vec::with_capacity(16 + ct.len());
    mac_input.extend_from_slice(&nonce);
    mac_input.extend_from_slice(&ct);
    let mac = hmac_sha256(&mac_key, &mac_input);
    format!(
        "{SEAL_PREFIX}{}:{}:{}",
        hex_encode(&nonce),
        hex_encode(&ct),
        hex_encode(&mac)
    )
}

/// Decrypts an `enc:v1:...` sealed value. Non-prefixed legacy plaintext rows are
/// returned as-is for seamless upgrade compatibility.
pub fn open_secret(master_key: Option<&[u8; 32]>, stored: &str) -> Option<String> {
    let Some(rest) = stored.strip_prefix(SEAL_PREFIX) else {
        return Some(stored.to_string());
    };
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
    let expected_mac = hmac_sha256(&mac_key, &mac_input);
    if !ct_eq(&mac_bytes, &expected_mac) {
        return None;
    }
    let pt = xor_keystream(&enc_key, &nonce, &ct);
    String::from_utf8(pt).ok()
}

// ------------------------------------------------------------------ RFC 6238 TOTP

/// Streaming FIPS 180-4 SHA-1 hasher (used exclusively for RFC 6238 TOTP HMAC-SHA1).
#[derive(Clone)]
struct Sha1 {
    state: [u32; 5],
    buf: [u8; 64],
    buf_len: usize,
    total_bits: u64,
}

impl Sha1 {
    fn new() -> Self {
        Self {
            state: [0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0],
            buf: [0u8; 64],
            buf_len: 0,
            total_bits: 0,
        }
    }

    fn compress(state: &mut [u32; 5], block: &[u8; 64]) {
        let mut w = [0u32; 80];
        for i in 0..16 {
            w[i] = u32::from_be_bytes([
                block[i * 4],
                block[i * 4 + 1],
                block[i * 4 + 2],
                block[i * 4 + 3],
            ]);
        }
        for i in 16..80 {
            w[i] = (w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]).rotate_left(1);
        }
        let [mut a, mut b, mut c, mut d, mut e] = *state;
        for (i, &wi) in w.iter().enumerate() {
            let (f, k) = match i {
                0..=19 => ((b & c) | ((!b) & d), 0x5a827999u32),
                20..=39 => (b ^ c ^ d, 0x6ed9eba1u32),
                40..=59 => ((b & c) | (b & d) | (c & d), 0x8f1bbcdcu32),
                _ => (b ^ c ^ d, 0xca62c1d6u32),
            };
            let temp = a
                .rotate_left(5)
                .wrapping_add(f)
                .wrapping_add(e)
                .wrapping_add(k)
                .wrapping_add(wi);
            e = d;
            d = c;
            c = b.rotate_left(30);
            b = a;
            a = temp;
        }
        state[0] = state[0].wrapping_add(a);
        state[1] = state[1].wrapping_add(b);
        state[2] = state[2].wrapping_add(c);
        state[3] = state[3].wrapping_add(d);
        state[4] = state[4].wrapping_add(e);
    }

    fn update(&mut self, mut data: &[u8]) {
        self.total_bits = self.total_bits.wrapping_add((data.len() as u64) * 8);
        if self.buf_len > 0 {
            let need = 64 - self.buf_len;
            if data.len() < need {
                self.buf[self.buf_len..self.buf_len + data.len()].copy_from_slice(data);
                self.buf_len += data.len();
                return;
            }
            self.buf[self.buf_len..64].copy_from_slice(&data[..need]);
            let block = self.buf;
            Self::compress(&mut self.state, &block);
            self.buf_len = 0;
            data = &data[need..];
        }
        while data.len() >= 64 {
            let mut block = [0u8; 64];
            block.copy_from_slice(&data[..64]);
            Self::compress(&mut self.state, &block);
            data = &data[64..];
        }
        if !data.is_empty() {
            self.buf[..data.len()].copy_from_slice(data);
            self.buf_len = data.len();
        }
    }

    fn finalize_bytes(mut self) -> [u8; 20] {
        self.buf[self.buf_len] = 0x80;
        self.buf_len += 1;
        if self.buf_len > 56 {
            for b in &mut self.buf[self.buf_len..64] {
                *b = 0;
            }
            let block = self.buf;
            Self::compress(&mut self.state, &block);
            self.buf_len = 0;
        }
        for b in &mut self.buf[self.buf_len..56] {
            *b = 0;
        }
        self.buf[56..64].copy_from_slice(&self.total_bits.to_be_bytes());
        let block = self.buf;
        Self::compress(&mut self.state, &block);
        let mut out = [0u8; 20];
        for (i, word) in self.state.iter().enumerate() {
            out[i * 4..i * 4 + 4].copy_from_slice(&word.to_be_bytes());
        }
        out
    }
}

fn sha1(data: &[u8]) -> [u8; 20] {
    let mut h = Sha1::new();
    h.update(data);
    h.finalize_bytes()
}

/// RFC 2104 HMAC-SHA1 (used by RFC 6238 TOTP).
pub fn hmac_sha1(key: &[u8], data: &[u8]) -> [u8; 20] {
    let mut k_block = [0u8; 64];
    if key.len() > 64 {
        let hashed = sha1(key);
        k_block[..20].copy_from_slice(&hashed);
    } else {
        k_block[..key.len()].copy_from_slice(key);
    }
    let mut ipad = [0x36u8; 64];
    let mut opad = [0x5cu8; 64];
    for i in 0..64 {
        ipad[i] ^= k_block[i];
        opad[i] ^= k_block[i];
    }
    let mut inner = Sha1::new();
    inner.update(&ipad);
    inner.update(data);
    let inner_digest = inner.finalize_bytes();

    let mut outer = Sha1::new();
    outer.update(&opad);
    outer.update(&inner_digest);
    outer.finalize_bytes()
}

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
            'A'..='Z' => (ch.to_ascii_uppercase() as u32) - ('A' as u32),
            '2'..='7' => (ch as u32) - ('2' as u32) + 26,
            _ => return None,
        };
        buffer = (buffer << 5) | val;
        bits_left += 5;
        if bits_left >= 8 {
            bits_left -= 8;
            out.push(((buffer >> bits_left) & 0xff) as u8);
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
    pub secret_bytes: Vec<u8>,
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
    let secret_bytes = base32_decode(&secret_str)?;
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
    let offset = (*mac_vec.last()? & 0x0f) as usize;
    let binary = (((mac_vec[offset] & 0x7f) as u32) << 24)
        | ((mac_vec[offset + 1] as u32) << 16)
        | ((mac_vec[offset + 2] as u32) << 8)
        | (mac_vec[offset + 3] as u32);
    let modulo = 10u32.pow(cfg.digits);
    let code = binary % modulo;
    Some(format!("{code:0width$}", width = cfg.digits as usize))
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

    #[test]
    fn sha256_matches_nist_vector() {
        assert_eq!(
            hex_encode(&sha256(b"abc")),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }

    #[test]
    fn seal_and_open_round_trip_and_tamper_detection() {
        let key = [0x42u8; 32];
        let sealed = seal_secret(&key, "folder-secret-密码!");
        assert!(sealed.starts_with(SEAL_PREFIX));
        assert!(!sealed.contains("folder-secret"));
        assert_eq!(
            open_secret(Some(&key), &sealed).as_deref(),
            Some("folder-secret-密码!")
        );
        // Wrong key or tampered ciphertext fails authentication cleanly.
        assert!(open_secret(Some(&[0x11u8; 32]), &sealed).is_none());
        let tampered = format!("{sealed}00");
        assert!(open_secret(Some(&key), &tampered).is_none());
        // Legacy plaintext rows remain readable.
        assert_eq!(
            open_secret(Some(&key), "legacy-plain").as_deref(),
            Some("legacy-plain")
        );
    }

    #[test]
    fn totp_matches_rfc_6238_sha1_vectors_and_otpauth_uri() {
        // RFC 6238 Appendix B ASCII test key "12345678901234567890" -> Base32:
        // "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
        const RFC_KEY_B32: &str = "GEZD GNBV GY3T QOJQ GEZD GNBV GY3T QOJQ";
        // T=59s -> 8-digit 94287082 -> 6-digit 287082
        assert_eq!(
            generate_totp_code(RFC_KEY_B32, 59).as_deref(),
            Some("287082")
        );
        // T=1111111109s -> 8-digit 07081804 -> 6-digit 081804
        assert_eq!(
            generate_totp_code(RFC_KEY_B32, 1_111_111_109).as_deref(),
            Some("081804")
        );
        // T=1234567890s -> 8-digit 89005924 -> 6-digit 005924
        assert_eq!(
            generate_totp_code(RFC_KEY_B32, 1_234_567_890).as_deref(),
            Some("005924")
        );
        // otpauth:// URI with custom digits=8
        let uri = "otpauth://totp/OpenList:admin?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=OpenList&digits=8&period=30";
        assert_eq!(generate_totp_code(uri, 59).as_deref(), Some("94287082"));
        assert!(parse_totp_secret("not-valid-***").is_none());
    }
}
