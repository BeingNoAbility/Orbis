<div align="center">

<img src="assets/branding/orbis_logo.svg" alt="Orbis Logo" width="116" height="116" />

# Orbis

**A fast, polished, cross-platform OpenList & WebDAV file manager and media client**

Available for **Windows · macOS · Linux · Android Phone / Tablet · iOS · Android TV**

[简体中文](README.md) | **English**

[![GitHub Releases](https://img.shields.io/github/v/release/BeingNoAbility/Orbis?style=flat-square&color=137CF5&label=Download)](https://github.com/BeingNoAbility/Orbis/releases)
[![License: GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-0EA5E9?style=flat-square)](LICENSE)
[![Sponsor on Ko-fi](https://img.shields.io/badge/Sponsor-Ko--fi-FF5E5B?style=flat-square&logo=ko-fi&logoColor=white)](https://ko-fi.com/beingnoability)
[![Sponsor on Afdian](https://img.shields.io/badge/Sponsor-Afdian-946CE6?style=flat-square)](https://afdian.com/a/BeingNoAbility)

</div>

---

## Why Orbis?

Orbis unifies **OpenList**, **WebDAV**, and **local storage** into a fast, cohesive file and media hub. Rather than squeezing a single desktop layout onto every screen, Orbis ships dedicated UI shells tailored to each device form factor:

- **Desktop**: A native explorer workflow with multi-tab browsing, side-by-side Split View, instant filtering & server-wide search, context menus, customizable keyboard shortcuts, and system-tray support.
- **Mobile & Tablet**: Comfortable one-handed navigation with quick site switching, edge-swipe back navigation, batch actions, recursive folder downloads, and automatic wide-screen adaptation on tablets.
- **Android TV**: A 10-foot dark-cinema experience with a 6-column poster wall, live Continue Watching sync, LAN QR pairing from your phone, and deterministic D-pad navigation.

---

## Screenshots

### Desktop (Windows / macOS / Linux)

Follows system light/dark appearance with multi-tab browsing, Split View, list/grid layouts, local storage management, an optional managed Local OpenList Aggregation Service, and collapsible settings.

| Light Mode | Dark Mode |
| :---: | :---: |
| <img src="docs/screenshots/desktop_browser_light.png" alt="Desktop Light Mode" width="100%" /> | <img src="docs/screenshots/desktop_browser_dark.png" alt="Desktop Dark Mode" width="100%" /> |

<p align="center">
  <img src="docs/screenshots/desktop_settings.png" alt="Desktop Collapsible Settings" width="88%" />
</p>

### Mobile (Android / iOS)

Quick top site selector, edge-swipe up one folder level, clean four-tab navigation, and uncluttered native settings.

| File Browser & Transfers | Native Settings |
| :---: | :---: |
| <img src="docs/screenshots/mobile_browser.png" alt="Mobile File Browser" width="320" /> | <img src="docs/screenshots/mobile_settings.png" alt="Mobile Settings" width="320" /> |

### Living Room (Android TV)

Built from the ground up for TV remotes: cinema hero focus banner, natural sorting with A–Z index, phone QR site pairing, and a high-contrast two-pane settings screen.

| TV Cinema Browser | Two-Pane TV Settings |
| :---: | :---: |
| <img src="docs/screenshots/tv_cinema.png" alt="Android TV Cinema" width="100%" /> | <img src="docs/screenshots/tv_settings.png" alt="Android TV Settings" width="100%" /> |

---

## Key Features

### Unified File Management & High-Throughput Rust Core
- **Multi-Source Storage**: Native **OpenList** and **WebDAV** clients alongside local filesystem browsing. Desktop builds can also launch and manage a **Local OpenList Aggregation Service** (sidecar) with optional LAN sharing for phones and TVs.
- **Desktop Productivity**: Multi-tab browsing (root tabs show site names), side-by-side Split View (with pagination, sorting, and one-click cross-pane copy/move), direct file and folder upload, 4-way clipboard copy/cut/paste (`Ctrl+C / X / V`), persisted sort preferences, and customizable shortcuts.
- **Resilient Background Transfers**: Rust-powered multi-threaded downloads, uploads, cross-site relays, resumable transfers, recursive folder downloads, pause/resume, global bandwidth limits, and OpenList cloud offline downloads. Android runs an active foreground transfer service so background transfers stay alive when the screen locks.
- **Smart Sorting & Secure Credentials**: Natural numeric and locale-aware sorting, encrypted folder password memory, optional self-signed HTTPS support for home NAS setups, and OS Keychain credential storage.

### Instant Online Previews & Built-In Media Playback
- **Zero-Wait Document & Archive Previews**:
  - **Images**: Smooth gallery viewer with pinch-to-zoom and directory swiping;
  - **PDF**: Built-in reader with paging and zoom;
  - **Text & Code**: Fast viewer with binary detection to prevent garbled output;
  - **ZIP / CBZ Archives**: Online HTTP Range directory inspection, selective extraction, and comic reading without full downloads.
- **Native Media Engines**:
  - **Android (Phone / Tablet / TV)**: Unified **AndroidX Media3 + NextLib** engine delivering hardware 4K HDR10 playback, native TrueHD / DTS / EAC3 audio decoding, `libass` styled `.ass` subtitle rendering with live offset delay, Matroska zlib-compressed subtitle support, and streaming seekable external Blu-ray `.sup` (HDMV PGS) subtitles.
  - **Windows / macOS / Linux / iOS**: **`libmpv` (`media_kit`)** engine with hardware decode controls, scaling/debanding profiles, HDR tone mapping, audio passthrough/night mode, and custom mpv options.
- **Graceful Anomaly Detection & External Player Handoff**:
  - Detects unsupported containers, silent unsupported video/audio codecs, and first-frame decode stalls, offering a one-click handoff to installed external players (Kodi, Nova, MX Player, mpv, VLC, IINA, PotPlayer, etc.) with matched sidecar subtitles and current resume timestamp;
  - **Optional External Progress Sync (Android)**: Automatically captures and saves playback progress returned by compatible external players (MX Player, Nova, mpvKt, VLC, JustPlayer) to keep Continue Watching in sync.

### Accessibility & Native Typography
- Uses crisp OS native system fonts with text scaling support and tuned high-contrast palettes;
- Supports desktop keyboard workflows, deterministic Android TV D-pad focus management, screen-reader semantics, and live-region status announcements (see [TODO.md](TODO.md) for ongoing polish items).

---

## Download & Installation

Download prebuilt packages from [GitHub Releases](https://github.com/BeingNoAbility/Orbis/releases):

| Platform | Recommended Package | Notes |
| :--- | :--- | :--- |
| **Windows** | `orbis-windows-x64.zip` | Extract and run `orbis.exe` |
| **macOS** | `orbis-macos-unsigned.zip` | Unsigned community build; if Gatekeeper blocks launch, run `xattr -cr /Applications/orbis.app` |
| **Linux** | `orbis-linux-x64.tar.gz` / `.AppImage` | Built on Ubuntu 22.04; extract and run `orbis`, or make the AppImage executable |
| **Android Phone / Tablet** | `orbis-android-arm64.apk` / `armv7.apk` | Adaptive touch build (`arm64` for modern devices, `armv7` for 32-bit hardware) |
| **Android TV / TV Box** | `orbis-android-tv-arm64.apk` / `armv7.apk` | Dedicated TV build launching straight into the 10-foot interface (`armv7` for 32-bit TVs/boxes) |

---

## FAQ

- **How do I add a site on first launch?**
  - **Desktop**: Click **+ Add Site** in the bottom-left sidebar, pick OpenList or WebDAV, and enter your server details (or launch the built-in Local OpenList Aggregation Service).
  - **Mobile**: Tap **+ Add Site** on the home screen, or tap the top-left site selector pill anytime.
  - **Android TV**: Select **Scan to Pair** in the top-right bar, scan the QR code from a phone on the same Wi-Fi network, and enter the 6-digit code to push your site config directly to the TV.
- **How do I connect to a home NAS using a self-signed HTTPS certificate?**
  - Enable **Allow self-signed HTTPS certificates** in the site configuration form.
- **What happens with legacy or niche video formats (such as `.rmvb` or `.wmv`)?**
  - Orbis detects unsupported formats or decode anomalies and offers a one-click handoff to your preferred external player with companion subtitles and resume timestamp. On Android, external progress return sync can be toggled in **Settings → Playback**.
- **Where can I read the architecture guide or roadmap?**
  - See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the current technical architecture and build instructions, and [TODO.md](TODO.md) for planned improvements.

---

## Support & Sponsorship

If Orbis helps with your daily file management or home cinema workflow, consider starring the repository or sponsoring ongoing development on [Ko-fi](https://ko-fi.com/beingnoability) or [Afdian](https://afdian.com/a/BeingNoAbility).

## Privacy & License

Orbis collects zero telemetry or analytics, keeping all server credentials encrypted locally on your device. See our [Privacy Policy (PRIVACY.md)](PRIVACY.md) for details.

Licensed under the [GNU General Public License v3.0 (GPL-3.0)](LICENSE). Bug reports and feature suggestions are welcome via [Issues](https://github.com/BeingNoAbility/Orbis/issues).
