<p align="center">
  <img src="assets/branding/orbis_logo.png" width="128" height="128" alt="Orbis Logo" />
</p>

<h1 align="center">Orbis</h1>

<p align="center">
  <strong>High-Performance Cross-Platform OpenList, WebDAV &amp; SMB 3.1.1 Client</strong><br />
  Flutter + Rust (<code>flutter_rust_bridge</code>) · Desktop, Mobile &amp; Android TV · GPL-3.0
</p>

---

## Highlights

- **Rust Core Engine (`rust_lib_orbis`)**
  - **Multi-Protocol Storage**: Native **OpenList** API (singleflight JWT refresh), **WebDAV**, and experimental pure-Rust **SMB 3.1.1** (`smb-rs` with encryption, signing, multi-credit reads, zero C dependencies).
  - **Local Loopback Streaming Proxy**: Sliding-window RingBuffer read-ahead (`BlockCache`, 32 MiB Desktop / 16 MiB TV cap), manual 302 header-preserving redirects, transparent `401/403/410` link refresh, and direct SMB byte-range streaming over HTTP `206 Partial Content`.
  - **Concurrent Range Transfer Engine**: Multi-chunk downloads with AIMD 429 backoff, ETag resume, pause/resume, global speed cap, and zero-copy streaming uploads.
  - **Windows Explorer Natural + Pinyin Sorting**: Powered by `icu_collator` (ICU4X) for natural numeric ordering (`2 < 10`) and native locale collation (Chinese Pinyin/Stroke, Japanese, Korean, English, German).
- **Adaptive Multi-Platform UI**
  - **Desktop & Mobile (2B Modern Frosted / Fluent Mica)**: Static ambient Mica backdrop with single-pass frosted glass outer panels (zero blur inside scrolling lists), Desktop multi-tabs (`Ctrl+T` / `Ctrl+W`), Inspector pane, Grid/List toggle, right-click context menu (Copy Stream Link / Open External / Pin to Quick Access), and 4-tab frosted Mobile shell (`Files / Library / Transfers / Settings`).
  - **Android TV (10-Foot Dark Cinema)**: Independent zero-blur 60fps poster wall, D-pad focus stack memory, Hero Banner, and live LAN QR Pairing (`PairingServer`).
  - **Lightweight Local Folder Covers**: Automatically displays `folder.jpg` / `poster.jpg` / `cover.png` / `backdrop.jpg` / `fanart.jpg` with memory-capped (`cacheWidth: 360`) decoding — zero external scraping.
  - **Orbis Cinema Player & Previews**: Real `libmpv` (`media_kit`) + AndroidX Media3 TV fallback, embedded & same-directory auto-matched external subtitles with ±0.5s sync, **CJK anti-garble encoding (`uchardet` / GB18030 / Big5) & custom TV `fonts/` loader**, audio track switcher, speed & long-press `2.0x`, sibling episode auto-next, swipeable image gallery, HTTP Range ZIP/CBZ Comic Mode, and binary-safe file info cards.
  - **Persisted Favorites & Privacy-Respecting History**: One-tap Favorites across Desktop & Mobile, plus recent history that can be disabled or wiped anytime in Settings.

## Quick Start (Local Development)

```bash
# 1. Verify Rust core
cd rust
cargo fmt --check
cargo clippy --all-targets -- -D warnings
cargo test

# 2. Verify Flutter frontend
cd ..
flutter pub get
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test

# 3. Run on your target platform
flutter run -d linux   # or windows / macos / android
```

## Pushing & Automated Multi-Platform Releases

This repository is pre-initialized with a clean `main` branch and GitHub Actions workflows (`.github/workflows/ci.yml` and `.github/workflows/release.yml`):

```bash
git remote add origin https://github.com/<your-username>/<your-repo>.git
git push -u origin main

# Trigger full multi-platform release (Windows x64, Android arm64/armv7 APK, Linux AppImage/tar.gz, macOS)
git tag v1.0.0
git push origin v1.0.0
```

## License

Licensed under the [GNU General Public License v3.0](LICENSE).
