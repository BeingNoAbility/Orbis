# Orbis Architecture & Developer Guide

本文档说明 Orbis 的现行技术架构、核心模块边界以及本地开发与测试流程。

---

## 1. 总体架构

Orbis 采用 **Flutter（UI 与平台交互层）+ Rust（核心协议、并发传输与本地流媒体代理层）** 的分层架构，通过 `flutter_rust_bridge` 进行类型安全的异步通信。

```mermaid
flowchart TB
    subgraph UI["Flutter 表现层（三端独立交互壳）"]
        D["DesktopShell\n桌面多标签 · 双栏分屏 · 快捷键"]
        M["MobileShell\n手机单手导航 · 批量管理 · 平板自适应"]
        T["TvShell\n10-foot 客厅海报墙 · D-pad 焦点体系"]
        P["Preview & Player\n图片 · PDF · 代码 · ZIP/CBZ · 统一播放页"]
    end

    subgraph Playback["平台原生播放内核（已封板边界）"]
        A["Android: Media3 + NextLib\n硬解 4K HDR · TrueHD/DTS · libass · MKV zlib · .sup 流式"]
        K["Desktop / iOS: libmpv (media_kit)\n全格式解码 · 画质缩放 · HDR 映射 · 源码直通"]
        E["External Player Handoff\n异常检测引导 · 伴随字幕直传 · 可选进度回传"]
    end

    subgraph Core["Rust 核心层 (rust/src/)"]
        S["Storage Providers\nOpenList API · WebDAV · Local FS"]
        X["Transfer Manager\n多线程分片 · 断点续传 · 递归传输 · 限速"]
        R["Local Loopback Proxy\n鉴权透传 · HTTP Range · 字幕编码转码"]
        DB["SQLite Persistence\n目录缓存 · 播放进度 · 归档索引 · 传输队列"]
    end

    UI --> Playback
    UI --> Core
    Playback --> R
    S --> DB
    X --> DB
```

---

## 2. 目录结构

| 路径 | 职责 |
| :--- | :--- |
| `lib/core/` | 主题与设计系统（`theme/`）、本地化封装（`l10n/`）、平台能力门控与原生桥接（`platform/`）、Riverpod 状态层（`providers/`）、凭据钥匙串（`security/`）、TV 焦点套件（`tv/`） |
| `lib/features/browser/` | 桌面（`shells/desktop/`）、手机（`shells/mobile/`）、电视（`shells/tv/`）三端独立浏览器壳与公共组件（`widgets/`） |
| `lib/features/preview/` | 媒体播放器后端抽象（`PlayerBackend` / `Media3Backend` / `MediaKitBackend`）、播放器界面（`player/`）及图片/PDF/文本/压缩包/EPUB 预览器 |
| `lib/features/settings/` | 桌面/平板、手机、TV 三端设置视图与共享设置组件（`settings_shared.dart`） |
| `lib/features/servers/` | 站点管理表单、本机 OpenList 聚合服务托管弹窗、TV 扫码配对与配置同步 |
| `lib/features/transfers/` | 本地传输队列与 OpenList 云端离线下载面板 |
| `lib/l10n/` | ARB 双语资源文件（`app_zh.arb` / `app_en.arb`）及生成的本地化代码 |
| `android/app/src/main/kotlin/com/orbis/orbis/` | Android 原生桥接：`MainActivity`（SAF/分享/外部播放器结果回传）、`Media3PlayerController`、`OrbisMatroskaExtractorsFactory`（MKV zlib 字幕）、`OrbisSupSubtitleSourceFactory`（外挂蓝光 `.sup` 流式 PGS）、`TransferForegroundService` |
| `rust/src/` | Rust 业务核心：`storage/`（OpenList / WebDAV / Local）、`transfer/`（并发队列）、`proxy/`（本地回环流代理与字幕转码）、`db/`（SQLite）、`api/`（FRB 暴露接口） |

---

## 3. 平台能力与播放引擎边界

1. **平台能力门控（`PlatformCapabilities`）**：按运行平台与窗口尺寸自动决定 UI 形态与可见设置项，确保界面上每一个开关均真实生效。
2. **Android 统一 Media3 + NextLib**：Android 安装包仅内置 Media3 与 NextLib（不打包 `libmpv.so`），覆盖现代主流封装（MP4 / MKV / WebM / HLS）、4K HDR10 硬解、高规格音轨（TrueHD / DTS / EAC3 / AC3 / FLAC）、`libass` 特效字幕、MKV zlib 内封字幕与外挂 `.sup` 蓝光图形字幕。
3. **内置播放边界与外部播放器兜底**：内置播放引擎聚焦主流现代格式并保持封板稳定；当检测到不受支持的容器（如 `.rmvb` / `.wmv`）、静默音视频解码失败或首帧渲染卡死时，通过非阻塞异常提示条或分级错误页一键移交设备外部播放器，并在 Android 端支持通过 `startActivityForResult` 双向同步播放进度。

---

## 4. 本地开发与验证命令

### 环境要求
- Flutter（Stable）
- Rust Toolchain（`stable` + `rustfmt` + `clippy`；交叉编译 Android 需安装 `aarch64-linux-android`、`armv7-linux-androideabi` 与 `cargo-ndk`）
- Linux 桌面构建依赖：`clang cmake ninja-build pkg-config g++ libgtk-3-dev liblzma-dev libmpv-dev mpv libsqlite3-dev libsecret-1-dev`
- Android 构建依赖：JDK 17、Android SDK & NDK

### 常用检查与测试命令

```bash
# 重新生成多语言文件
flutter gen-l10n

# Dart 格式、静态分析与单元测试
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test

# Rust 格式、Clippy 与单元测试
(cd rust && cargo fmt --check && cargo clippy --all-targets -- -D warnings && cargo test)
```

### 多平台 Release 构建

```bash
# Linux 桌面版
flutter build linux --release

# Android 手机 / 平板分架构 APK（GitHub 侧载渠道：io.github.beingnoability.orbis.github）
RUSTFLAGS="-C link-arg=-Wl,-z,max-page-size=16384" \
  flutter build apk --release --flavor github --split-per-abi --target-platform android-arm,android-arm64

# Android TV 专用分架构 APK（GitHub 侧载渠道）
RUSTFLAGS="-C link-arg=-Wl,-z,max-page-size=16384" \
  flutter build apk --release --flavor github --split-per-abi --target-platform android-arm,android-arm64 --dart-define=ORBIS_FORCE_TV=true

# Google Play Store AAB（play 渠道：io.github.beingnoability.orbis；需配置 android/play-key.properties 或 PLAY_UPLOAD_KEYSTORE_*）
RUSTFLAGS="-C link-arg=-Wl,-z,max-page-size=16384" \
  flutter build appbundle --release --flavor play --target-platform android-arm,android-arm64

# 校验 64 位原生库 16 KB ELF 页对齐与 AAB 调试符号表
python3 scripts/verify_android_16kb.py build/app/outputs/bundle/playRelease/app-play-release.aab
```

> 本地 Android Debug 联调同样指定渠道（自动叠加 `.debug` 后缀，与正式版天然共存）：`flutter run --flavor github` / `flutter test -d <device> --flavor github`。
