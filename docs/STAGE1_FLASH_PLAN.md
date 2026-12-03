# Orbis — Stage 1 实施计划书（面向 DeepSeek-V4.1-Flash / 无头 Ubuntu 24.04）

> **用途说明**：本文档是一份**可直接交付给 `deepseek-v4.1-flash` 独立执行**的工程实施手册。执行环境为**无头 Ubuntu 24.04 LTS**（无显示器 / 无 GUI）。Stage 1 完成后，仓库将按第 9 节方式精简打包，移交至 Stage 2 高级架构师接手实现高复杂度并发护城河模块。

---

## 0. 直接复制给 DeepSeek-V4.1-Flash 的启动提示词

```text
请完整阅读当前目录下的 STAGE1_FLASH_PLAN.md，并作为 Stage 1 执行工程师在当前无头 Ubuntu 24.04 环境中严格按文档实施项目 Orbis 的骨架搭建。

核心铁律（必须 100% 遵守）：
1. 严格按 Step 0 -> Step 1 -> Step 2 -> Step 3 -> Step 4 -> Step 5 -> Step 6 -> Step 7 顺序执行；当前步骤所有门禁命令（Gate Commands）全部返回退出码 0 之前，严禁进入下一步。
2. 严禁运行任何 GUI 命令（严禁 flutter run、严禁启动桌面窗口）。
3. 严禁修改锁定版本号，严禁引入未列出的依赖或代码生成器（严禁 build_runner / riverpod_generator / freezed / rclone / reqwest 0.13）。
4. 严禁用删除测试、跳过断言、#[allow(warnings)] 或 // ignore_for_file 绕过编译与测试报错。
5. 凡标注 TODO(STAGE2-ARCHITECT) 的位置，只实现文档要求的基线版本并原样保留注释锚点，绝不要自行编写复杂多线程分片并发或 RingBuffer 缓存。
6. 每通过一个 Step 的全部门禁，立即执行一次干净的 git commit。
7. 全部完成后生成 HANDOFF_REPORT.md，并给出不含构建缓存的打包指令。

现在开始执行 Step 0。
```

---

## 1. 项目身份与职责防火墙

### 1.1 项目基础标识（全仓库严格统一）

| 属性 | 固定值 |
| :--- | :--- |
| **应用显示名** | `Orbis`（副标题：`High-Performance OpenList & WebDAV Client`） |
| **Dart / Flutter 项目名** | `orbis` |
| **Organization / Bundle ID** | `com.orbis`（即 `com.orbis.orbis`） |
| **FRB 自动生成 Rust Crate 名** | `rust_lib_orbis`（**切勿手工改名**，保持与 `rust_builder` 一致） |
| **开源协议** | `GPL-3.0`（与 OpenList 生态及 `libmpv` 完全兼容） |
| **目标架构** | Flutter（统一设计系统 + Desktop / Mobile / Android TV 三端分壳）+ Rust Core（`flutter_rust_bridge` v2.13.0） |

### 1.2 Stage 1 vs Stage 2 职责边界（严禁越界）

| 模块 | Stage 1（你现在负责） | Stage 2（高级架构师接手负责） |
| :--- | :--- | :--- |
| **环境与脚手架** | Ubuntu 24.04 依赖、`flutter create` + `flutter_rust_bridge_codegen integrate`、精准锁定依赖 | 生产级打包脚本（InnoSetup / AppImage `linuxdeploy`） |
| **数据模型与 SQLite** | 全 `i64` FRB 友好模型、WAL 模式 SQLite 建表（6 张表）与完整同步 CRUD + 单测 | 大目录 Stale-While-Revalidate 虚拟视口索引与按前缀加密目录密码匹配 |
| **存储协议驱动** | `StorageProvider` Trait、OpenList 原生 API 驱动、WebDAV 流式 `quick-xml` 驱动 + `wiremock` 集成测试 | JWT Singleflight 并发刷新锁、429 AIMD 退避、二期 SMB/SFTP/S3 扩展 |
| **传输引擎** | 确定性纯函数分片规划器 `plan_chunks` + 可靠的单流下载（`.part` + 原子重命名 + 取消）+ 进度广播 | 多线程 Range 分片并发引擎、`ETag`/Size 断点校验续传、限速、流式大文件上传 |
| **本地流媒体代理** | 最小安全 `axum 0.8` 透传代理（`127.0.0.1:0` + 随机 Token + `Range` 透传 + 自定义 Header） | 滑动窗口多块 RingBuffer 预读缓存 + `403/410` 302 直链无感续期 + Seek 取消优化 |
| **Flutter UI & 预览** | 统一 Theme、Riverpod 3.x 状态层、`CoreRepository` 解耦接口、Desktop / Mobile / TV 三壳骨架、`PlayerBackend` + `media_kit` 封装 + 无头 Widget 测试 | 桌面快捷键/框选/拖拽上传/托盘、Android 前台服务与 16KB 页对齐、TV 扫码配网与焦点记忆栈、`pdfrx` 按需 Range 阅读、ZIP/CBZ 在线窥探 |

### 1.3 六条绝对红线（违反即回退重做）

1. **严禁跳步**：Step $N$ 的门禁命令有任一非 `0` 退出码，必须先修到全 `0` 才能进入 Step $N+1$。
2. **严禁 GUI 操作**：禁止执行 `flutter run` 或打开任何图形界面。
3. **严禁作弊过检**：禁止注释/删除失败测试、禁止 `#[allow(warnings)]`、禁止 `// ignore_for_file:`、禁止用 `.unwrap()` 处理网络/IO/数据库结果。
4. **严禁破坏 FFI 命名与类型约定**：
   - 保持 `rust/Cargo.toml` 中 `name = "rust_lib_orbis"` 与 `rust/src/lib.rs` 中 `mod frb_generated;` 原封不动；
   - 所有暴露给 FRB 的数值长度/时间戳一律使用 **`i64`**（禁止使用 `u64`，避免 Dart 侧被迫生成 `BigInt` 导致类型灾难）。
5. **严禁在 `async fn` 中跨 `.await` 持有 `std::sync::MutexGuard`**：所有 `Database` 方法必须是普通同步 `fn`，在方法内部短锁完成 SQLite 操作后立即释放锁。
6. **严禁在 `TODO(STAGE2-ARCHITECT)` 区域自由发挥**：严格按要求写好基线实现并原样保留注释标记。

---

## 2. Step 0：无头 Ubuntu 24.04 幂等环境准备

本步骤适用于**任意一台全新或已部分配置的无头 Ubuntu 24.04 LTS** 机器。所有命令均具备幂等性。

### 执行步骤

1. 在你选定的空工作目录（例如 `mkdir -p ~/orbis && cd ~/orbis`）内开始作业，把本计划书放在项目目录之外或之后归档至 `docs/STAGE1_FLASH_PLAN.md`（注意：`flutter create .` 允许空目录或仅含 `docs/` 的目录）。
2. 执行以下环境检测与安装脚本：

```bash
set -euo pipefail

# 1. 系统编译与 Linux 无头链接依赖（含 GTK3 与 libmpv）
sudo apt-get update
sudo apt-get install -y \
  build-essential curl git unzip xz-utils \
  clang cmake ninja-build pkg-config \
  libgtk-3-dev liblzma-dev libstdc++-12-dev \
  libmpv-dev mpv libsqlite3-dev python3-yaml

# 2. 检测并安装 Rust stable 工具链（含 rustfmt / clippy）
if ! command -v cargo >/dev/null 2>&1; then
  if [ -f "$HOME/.cargo/env" ]; then
    # shellcheck disable=SC1091
    source "$HOME/.cargo/env"
  else
    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --default-toolchain stable
    # shellcheck disable=SC1091
    source "$HOME/.cargo/env"
  fi
fi
export PATH="$HOME/.cargo/bin:$PATH"
rustup component add rustfmt clippy

# 3. 检测并安装 Flutter stable（若未安装则克隆到 ~/develop/flutter）
if ! command -v flutter >/dev/null 2>&1; then
  if [ -x "$HOME/develop/flutter/bin/flutter" ]; then
    export PATH="$HOME/develop/flutter/bin:$PATH"
  else
    mkdir -p "$HOME/develop"
    git clone https://github.com/flutter/flutter.git -b stable --depth 1 "$HOME/develop/flutter"
    export PATH="$HOME/develop/flutter/bin:$PATH"
  fi
fi
flutter config --enable-linux-desktop --no-analytics
flutter precache --linux

# 4. 精确安装 flutter_rust_bridge_codegen = 2.13.0（必须与 Cargo.toml / pubspec.yaml 完全同版本！）
if ! command -v flutter_rust_bridge_codegen >/dev/null 2>&1 || \
   ! flutter_rust_bridge_codegen --version | grep -q "2.13.0"; then
  cargo install flutter_rust_bridge_codegen --version "=2.13.0" --locked
fi
```

> **提示**：建议将 `export PATH="$HOME/.cargo/bin:$HOME/develop/flutter/bin:$PATH"` 写入 `~/.bashrc` 或在后续每次命令前显式导出，避免子 Shell 找不到 `cargo`/`flutter`。

### Step 0 门禁命令（必须全部返回退出码 `0`）

```bash
export PATH="$HOME/.cargo/bin:$HOME/develop/flutter/bin:$PATH"
rustc --version
cargo --version
flutter --version
flutter_rust_bridge_codegen --version | grep "2.13.0"
pkg-config --cflags --libs mpv gtk+-3.0
```

---

## 3. Step 1：仓库初始化、FRB v2 脚手架与依赖锁定

### 3.1 执行官方脚手架初始化（严禁手写 Cargokit 胶水）

```bash
export PATH="$HOME/.cargo/bin:$HOME/develop/flutter/bin:$PATH"

git init -b main

# 若本计划书已放在当前目录，请先移入 docs/
mkdir -p docs
[ -f STAGE1_FLASH_PLAN.md ] && mv STAGE1_FLASH_PLAN.md docs/STAGE1_FLASH_PLAN.md

# 初始化跨平台 Flutter 工程
flutter create \
  --org com.orbis \
  --project-name orbis \
  --platforms android,ios,linux,macos,windows \
  .

# 用 FRB v2.13.0 官方工具注入 rust/ 与 rust_builder/（默认 cargokit 后端）
flutter_rust_bridge_codegen integrate \
  --integration-backend cargokit \
  --platforms android,ios,linux,macos,windows
```

### 3.2 新增与修改基础配置文件

#### `[NEW] LICENSE`
写入标准 **GNU General Public License v3.0 (GPL-3.0)** 全文。

#### `[NEW] rust/rustfmt.toml`
```toml
edition = "2021"
max_width = 100
use_small_heuristics = "Default"
```

#### `[MODIFY] .gitignore`
确保包含以下条目，防止巨型编译产物被误提交：
```gitignore
/rust/target/
/build/
/.dart_tool/
*.part
```

#### `[MODIFY] rust/Cargo.toml`
**务必保留 `name = "rust_lib_orbis"` 与 `crate-type = ["cdylib", "staticlib"]`**，将依赖替换为以下精确版本（**特别注意：`reqwest` 锁定 `0.12` + `rustls-tls`，禁止升级 `0.13`**）：

```toml
[package]
name = "rust_lib_orbis"
version = "0.1.0"
edition = "2021"

[lib]
crate-type = ["cdylib", "staticlib"]

[dependencies]
flutter_rust_bridge = "=2.13.0"
tokio = { version = "1", features = ["rt-multi-thread", "macros", "sync", "time", "fs", "io-util", "net"] }
reqwest = { version = "0.12", default-features = false, features = ["rustls-tls", "json", "stream", "gzip"] }
axum = { version = "0.8", default-features = false, features = ["http1", "tokio"] }
http = "1"
bytes = "1"
futures-util = "0.3"
serde = { version = "1", features = ["derive"] }
serde_json = "1"
quick-xml = "0.38"
rusqlite = { version = "0.32", features = ["bundled"] }
thiserror = "2"
async-trait = "0.1"
url = "2"
percent-encoding = "2"
uuid = { version = "1", features = ["v4"] }
chrono = { version = "0.4", features = ["serde"] }
tracing = "0.1"
base64 = "0.22"

[dev-dependencies]
wiremock = "0.6"
tempfile = "3"
```

#### `[MODIFY] pubspec.yaml`
将 `dependencies` 与 `dev_dependencies` 精确配置如下（**禁止添加 `build_runner`、`riverpod_generator`、`freezed`**）：

```yaml
dependencies:
  flutter:
    sdk: flutter
  flutter_rust_bridge: 2.13.0
  rust_lib_orbis:
    path: rust_builder
  flutter_riverpod: ^3.5.0
  go_router: ^18.1.5
  media_kit: ^1.2.6
  media_kit_video: ^2.0.0
  media_kit_libs_video: ^1.0.5
  path_provider: ^2.1.5
  path: ^1.9.1
  url_launcher: ^6.3.1
  intl: ^0.20.2

dev_dependencies:
  flutter_test:
    sdk: flutter
  flutter_lints: ^6.0.0
```

> 若 `flutter pub get` 报某包与当前宿主机 Flutter 次版本约束冲突（例如 `flutter_lints` 或 `media_kit_libs_video`），仅允许微调该包的次版本/补丁号使其解算通过，并在最终 `HANDOFF_REPORT.md` 如实记录；**严禁改动 `flutter_rust_bridge: 2.13.0` 与 `flutter_riverpod: ^3.5.0`**。

#### `[MODIFY] android/app/src/main/AndroidManifest.xml`
补齐以下声明（使单 APK 原生兼容手机与 Android TV，且允许局域网 HTTP OpenList 服务）：
1. 在 `<manifest>` 内添加：
   ```xml
   <uses-permission android:name="android.permission.INTERNET" />
   <uses-feature android:name="android.software.leanback" android:required="false" />
   <uses-feature android:name="android.hardware.touchscreen" android:required="false" />
   ```
2. 在 `<application>` 标签上添加 `android:label="Orbis"` 与 `android:usesCleartextTraffic="true"`。
3. 在主 `<activity>` 的 `<intent-filter>` 中追加：
   ```xml
   <category android:name="android.intent.category.LEANBACK_LAUNCHER" />
   ```

### Step 1 门禁命令

```bash
export PATH="$HOME/.cargo/bin:$HOME/develop/flutter/bin:$PATH"
flutter pub get
(cd rust && cargo check)
flutter analyze
git add -A && git commit -m "chore: step-1 initialize orbis flutter + frb v2.13 + rust scaffold"
```

---

## 4. Step 2：Rust 核心错误、全 `i64` 模型与 SQLite 持久化层

### 4.1 最终 Rust 模块布局（单 Crate 清晰分层）

```text
rust/src/
├── lib.rs                 # 导出所有模块 + 保留 mod frb_generated;
├── error.rs               # Step 2 [NEW]
├── models/
│   └── mod.rs             # Step 2 [NEW]
├── db/
│   ├── mod.rs             # Step 2 [NEW] SQLite 初始化 + WAL + DDL 迁移
│   └── repository.rs      # Step 2 [NEW] 同步 CRUD（严禁跨 await 持锁）
├── storage/               # Step 3 [NEW]
│   ├── mod.rs
│   ├── provider.rs
│   ├── openlist.rs
│   └── webdav.rs
├── transfer/              # Step 4 [NEW]
│   ├── mod.rs
│   ├── planner.rs
│   └── manager.rs
├── proxy/                 # Step 4 [NEW]
│   └── mod.rs
├── state.rs               # Step 5 [NEW]
└── api/                   # Step 5 [NEW] FRB 唯一暴露入口
    ├── mod.rs
    └── core_api.rs
```

### 4.2 `[NEW] rust/src/error.rs`

```rust
use thiserror::Error;

#[derive(Debug, Error)]
pub enum CoreError {
    #[error("network error: {0}")]
    Network(String),
    #[error("authentication failed: {0}")]
    Auth(String),
    #[error("password required for path: {0}")]
    PasswordRequired(String),
    #[error("not found: {0}")]
    NotFound(String),
    #[error("rate limited (HTTP 429): retry after {retry_after_secs:?}s")]
    RateLimited { retry_after_secs: Option<i64> },
    #[error("upstream server error ({status}): {message}")]
    Upstream { status: u16, message: String },
    #[error("unsupported capability: {0}")]
    Unsupported(String),
    #[error("database error: {0}")]
    Database(String),
    #[error("io error: {0}")]
    Io(String),
    #[error("invalid argument: {0}")]
    InvalidArgument(String),
    #[error("cancelled")]
    Cancelled,
}

impl CoreError {
    /// 供 FFI 边界输出结构化错误前缀，便于 Flutter 精准识别错误类型
    pub fn to_ffi_string(&self) -> String {
        match self {
            CoreError::Auth(m) => format!("[AUTH] {m}"),
            CoreError::PasswordRequired(p) => format!("[PASSWORD_REQUIRED] {p}"),
            CoreError::NotFound(p) => format!("[NOT_FOUND] {p}"),
            CoreError::RateLimited { retry_after_secs } => {
                format!("[RATE_LIMITED] retry_after={retry_after_secs:?}")
            }
            CoreError::Unsupported(m) => format!("[UNSUPPORTED] {m}"),
            CoreError::Cancelled => "[CANCELLED] operation cancelled".to_string(),
            other => format!("[ERROR] {other}"),
        }
    }
}

pub type CoreResult<T> = Result<T, CoreError>;
```

### 4.3 `[NEW] rust/src/models/mod.rs`

严格使用 **`i64` / `i32` / `bool` / `String` / `Vec` / `Option`**（**禁止在模型中使用 `u64` 或生命周期**，保证 FRB 生成干净的 Dart `int` 而不是 `BigInt`）：

```rust
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum ServerType {
    OpenList,
    WebDav,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ServerConfig {
    pub id: String,
    pub name: String,
    pub server_type: ServerType,
    pub base_url: String,         // 规范化后去除尾斜杠，如 "http://192.168.1.10:5244"
    pub username: String,
    pub password: String,         // TODO(STAGE2-ARCHITECT): Migrate secret to OS keychain
    pub root_path: String,        // 默认 "/"
    pub allow_insecure_tls: bool, // 兼容自签名 HTTPS
    pub max_concurrency: i32,     // 默认 4
    pub created_at: i64,          // Unix 毫秒
    pub updated_at: i64,          // Unix 毫秒
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum FileType {
    Directory,
    Video,
    Audio,
    Image,
    Pdf,
    Epub,
    Archive,
    Text,
    Other,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct FileEntry {
    pub name: String,
    pub path: String,             // 规范化绝对虚拟路径，如 "/Movies/demo.mkv"
    pub is_dir: bool,
    pub size: i64,
    pub modified_at: i64,         // Unix 秒，解析失败为 0
    pub file_type: FileType,
    pub thumb_url: Option<String>,
    pub etag: Option<String>,
    pub sign: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct Capabilities {
    pub supports_pagination: bool,
    pub supports_server_search: bool,
    pub supports_thumbnails: bool,
    pub supports_direct_link: bool,
    pub supports_offline_dl: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct DirPage {
    pub path: String,
    pub entries: Vec<FileEntry>,
    pub total: i64,
    pub page: i32,
    pub per_page: i32,
    pub has_more: bool,
    pub from_cache: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct HeaderPair {
    pub name: String,
    pub value: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ResolvedStream {
    pub url: String,
    pub headers: Vec<HeaderPair>,
    pub content_length: Option<i64>,
    pub accept_ranges: bool,
    pub expires_at: Option<i64>,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum TransferDirection {
    Download,
    Upload,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum TransferStatus {
    Pending,
    Running,
    Paused,
    Completed,
    Failed,
    Cancelled,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct TransferTask {
    pub id: String,
    pub server_id: String,
    pub direction: TransferDirection,
    pub remote_path: String,
    pub local_path: String,
    pub file_name: String,
    pub total_bytes: i64,
    pub transferred_bytes: i64,
    pub status: TransferStatus,
    pub error_message: Option<String>,
    pub etag: Option<String>,
    pub created_at: i64,
    pub updated_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct TransferProgressEvent {
    pub task_id: String,
    pub transferred_bytes: i64,
    pub total_bytes: i64,
    pub speed_bytes_per_sec: i64,
    pub status: TransferStatus,
    pub error_message: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct PlaybackProgress {
    pub server_id: String,
    pub remote_path: String,
    pub position_ms: i64,
    pub duration_ms: i64,
    pub updated_at: i64,
}

pub fn normalize_virtual_path(raw: &str) -> String {
    let trimmed = raw.trim().replace('\\', "/");
    let parts: Vec<&str> = trimmed.split('/').filter(|s| !s.is_empty()).collect();
    if parts.is_empty() {
        "/".to_string()
    } else {
        format!("/{}", parts.join("/"))
    }
}

pub fn join_virtual_path(parent: &str, child: &str) -> String {
    let p = normalize_virtual_path(parent);
    let c = child.trim().trim_matches('/');
    if c.is_empty() {
        p
    } else if p == "/" {
        format!("/{c}")
    } else {
        format!("{p}/{c}")
    }
}

pub fn infer_file_type(name: &str, is_dir: bool) -> FileType {
    if is_dir {
        return FileType::Directory;
    }
    let ext = match name.rsplit_once('.') {
        Some((_, e)) => e.to_ascii_lowercase(),
        None => return FileType::Other,
    };
    match ext.as_str() {
        "mp4" | "mkv" | "webm" | "avi" | "mov" | "flv" | "ts" | "m2ts" | "wmv" | "m4v" => FileType::Video,
        "mp3" | "flac" | "wav" | "aac" | "ogg" | "opus" | "m4a" | "ape" | "alac" => FileType::Audio,
        "jpg" | "jpeg" | "png" | "webp" | "gif" | "avif" | "bmp" | "svg" | "heic" => FileType::Image,
        "pdf" => FileType::Pdf,
        "epub" => FileType::Epub,
        "zip" | "cbz" | "rar" | "cbr" | "7z" | "tar" | "gz" => FileType::Archive,
        "txt" | "md" | "json" | "yaml" | "yml" | "xml" | "log" | "nfo" | "srt" | "ass" | "vtt" | "lrc" | "toml" | "ini" | "rs" | "dart" => FileType::Text,
        _ => FileType::Other,
    }
}
```

### 4.4 `[NEW] rust/src/db/mod.rs` 与 `rust/src/db/repository.rs`

实现 `Database { conn: std::sync::Mutex<rusqlite::Connection> }`：
1. 初始化连接时强制执行：
   ```sql
   PRAGMA journal_mode = WAL;
   PRAGMA synchronous = NORMAL;
   PRAGMA foreign_keys = ON;
   ```
2. 执行完整 6 张表 DDL（`CREATE TABLE IF NOT EXISTS`）：
   - `servers` (`id TEXT PRIMARY KEY`, `name`, `server_type`, `base_url`, `username`, `password`, `root_path`, `allow_insecure_tls`, `max_concurrency`, `created_at`, `updated_at`)
   - `dir_cache` (`server_id`, `dir_path`, `entries_json`, `total`, `fetched_at`, 复合主键 + `ON DELETE CASCADE`)
   - `folder_passwords` (`server_id`, `path_prefix`, `password`, `updated_at`, 复合主键 + `ON DELETE CASCADE`)
   - `transfer_tasks` (`id TEXT PRIMARY KEY`, `server_id`, `direction`, `remote_path`, `local_path`, `file_name`, `total_bytes`, `transferred_bytes`, `status`, `error_message`, `etag`, `created_at`, `updated_at`, 外键 `ON DELETE CASCADE`)
   - `transfer_chunks` (`task_id`, `chunk_index`, `start_byte`, `end_byte`, `downloaded_bytes`, `completed`, 复合主键 + 外键 `ON DELETE CASCADE`)
   - `playback_progress` (`server_id`, `remote_path`, `position_ms`, `duration_ms`, `updated_at`, 复合主键 + 外键 `ON DELETE CASCADE`)
3. 全部数据库操作为**同步 `fn`**，提供：
   - `open(path: &Path) -> CoreResult<Self>`、`open_in_memory() -> CoreResult<Self>`
   - `upsert_server`, `list_servers`, `get_server`, `delete_server`
   - `put_dir_cache`, `get_dir_cache`, `invalidate_dir_cache`
   - `save_folder_password`, `get_folder_password`
   - `upsert_transfer_task`, `get_transfer_task`, `list_transfer_tasks`, `update_transfer_progress`, `update_transfer_status`
   - `save_playback_progress`, `get_playback_progress`
4. 编写完整单元测试（至少覆盖：路径规范化、文件类型推断、Server 增删改查、删除 Server 级联清理 `dir_cache`/`transfer_tasks`、目录缓存读写失效、传输状态更新、播放进度读写）。

### Step 2 门禁命令

```bash
export PATH="$HOME/.cargo/bin:$HOME/develop/flutter/bin:$PATH"
(cd rust && cargo fmt --check && cargo clippy --all-targets -- -D warnings && cargo test)
git add -A && git commit -m "feat(rust): step-2 add core error types, i64 models, and sqlite wal repository"
```

---

## 5. Step 3：OpenList 原生驱动 + WebDAV 流式驱动（全量 `wiremock` 测试）

### 5.1 `[NEW] rust/src/storage/provider.rs`

```rust
use async_trait::async_trait;
use crate::error::{CoreError, CoreResult};
use crate::models::{Capabilities, DirPage, FileEntry, ResolvedStream};

#[async_trait]
pub trait StorageProvider: Send + Sync {
    fn capabilities(&self) -> Capabilities;

    async fn test_connection(&self) -> CoreResult<()>;

    async fn list_dir(
        &self,
        path: &str,
        page: i32,
        per_page: i32,
        refresh: bool,
        password: Option<&str>,
    ) -> CoreResult<DirPage>;

    async fn stat(&self, path: &str, password: Option<&str>) -> CoreResult<FileEntry>;

    async fn resolve_stream(
        &self,
        path: &str,
        password: Option<&str>,
    ) -> CoreResult<ResolvedStream>;

    async fn mkdir(&self, path: &str) -> CoreResult<()>;

    async fn rename(&self, path: &str, new_name: &str) -> CoreResult<()>;

    async fn delete(&self, dir_path: &str, names: &[String]) -> CoreResult<()>;

    async fn search(
        &self,
        _parent: &str,
        _keyword: &str,
        _page: i32,
        _per_page: i32,
    ) -> CoreResult<DirPage> {
        Err(CoreError::Unsupported("server-side search not supported".into()))
    }
}
```

### 5.2 `[NEW] rust/src/storage/openlist.rs`

#### OpenList REST API 精确契约（严禁猜字段！）

1. **通用外层包装**：
   ```rust
   #[derive(Debug, Deserialize)]
   struct ApiResp<T> {
       code: i32,
       #[serde(default)]
       message: String,
       data: Option<T>,
   }
   ```
2. **`POST {base_url}/api/auth/login`**：
   - Request：`{"username": "...", "password": "..."}`
   - Response `data`：`{ "token": "..." }`
   - 规则：若 `ServerConfig.username.is_empty()`，允许匿名访问（不调用 login，请求不带 `Authorization`）。
   - Token 存在 `tokio::sync::RwLock<Option<String>>`；收到 `code == 401` 时清空缓存并单次重新登录后重试（保留注释：`// TODO(STAGE2-ARCHITECT): Replace simple retry with Singleflight auth refresh lock`）。
3. **`POST {base_url}/api/fs/list`**：
   - Request：`{"path": "/...", "password": "", "page": 1, "per_page": 100, "refresh": false}`
   - Response `data`：
     ```rust
     #[derive(Debug, Deserialize)]
     struct FsListData {
         // 关键防坑：OpenList 空目录返回 JSON null 而非 []，必须用 Option<Vec<...>>！
         #[serde(default)]
         content: Option<Vec<OpenListItem>>,
         #[serde(default)]
         total: i64,
     }

     #[derive(Debug, Deserialize)]
     struct OpenListItem {
         name: String,
         #[serde(default)]
         size: i64,
         #[serde(default)]
         is_dir: bool,
         #[serde(default)]
         modified: String,
         #[serde(default)]
         sign: Option<String>,
         #[serde(default)]
         thumb: Option<String>,
     }
     ```
   - `has_more` 计算：`per_page > 0 && ((page as i64) * (per_page as i64)) < total`。
   - `thumb_url`：当 `thumb` 为 `Some(s)` 且 `!s.is_empty()` 时返回 `Some(s)`，否则 `None`。
4. **`POST {base_url}/api/fs/get`**：
   - Request：`{"path": "/...", "password": ""}`
   - Response `data`：包含 `name`, `size`, `is_dir`, `modified`, `raw_url: Option<String>`, `sign: Option<String>`, `thumb: Option<String>`, `header: Option<std::collections::HashMap<String, String>>`（部分版本可能为 JSON 字符串或对象，优先按 `Option<serde_json::Value>` 安全解析 Object 里的 string 键值对）。
   - `resolve_stream` 逻辑：取 `raw_url`（若以 `/` 开头则前置拼接 `base_url`）；将解析出的 `header` 转成 `Vec<HeaderPair>`；设置 `accept_ranges: true`。
5. **`POST {base_url}/api/fs/search`**：
   - Request：`{"parent": "/...", "keywords": "...", "scope": 0, "page": 1, "per_page": 50, "password": ""}`
   - Response `data`：`content: Option<Vec<SearchItem>>`（含 `parent: String`, `name: String`, `is_dir: bool`, `size: i64`）、`total: i64`。组合路径用 `join_virtual_path(&item.parent, &item.name)`。
6. **`POST /api/fs/mkdir`** (`{"path"}`)、**`POST /api/fs/rename`** (`{"path", "name"}`)、**`POST /api/fs/remove`** (`{"dir", "names"}`)。
7. **错误码映射**：
   - HTTP 状态码 `429` → `CoreError::RateLimited`（解析 `Retry-After` 秒数）；
   - JSON `code == 401` → `CoreError::Auth(message)`；
   - JSON `code == 403` 且 `message.to_ascii_lowercase().contains("password")` → `CoreError::PasswordRequired(path)`；
   - JSON `code == 404` → `CoreError::NotFound(path)`；
   - 其余 `code != 200` → `CoreError::Upstream { status: code as u16, message }`。

### 5.3 `[NEW] rust/src/storage/webdav.rs`

1. 鉴权：当 `!username.is_empty()` 时，每个请求附加 `Authorization: Basic <STANDARD.encode(format!("{username}:{password}"))>`。
2. URL 构造：将 `base_url` 与虚拟路径各段（逐段做 `percent_encoding::utf8_percent_encode(..., NON_ALPHANUMERIC_EXCEPT_SAFE)`，保留 `- _ . ~`）拼接。
3. **`PROPFIND`（`Depth: 1`）**：
   - **必须使用 `quick_xml::Reader::from_str` 流式事件循环**解析 XML，严禁正则或 DOM 树；
   - 定义辅助函数 `local_name(raw: &[u8]) -> String`：剥离 `:` 前缀（如 `D:response` / `d:response` / `lp1:getcontentlength` 全部归一化为小写本地名 `response` / `getcontentlength`）；
   - 状态机追踪当前 `<response>` 的 `href`、`displayname`、`getcontentlength`、`getlastmodified`（用 `chrono::DateTime::parse_from_rfc2822` 解析，失败降级 `0`）、`getetag`、`is_collection`（遇到 `<collection/>` 时置 `true`）；
   - 对 `href` 剥离可能存在的 `http(s)://host` 前缀与 `base_url` 路径前缀，做 `percent_decode_str` 并规范化；
   - **跳过与当前请求目录路径完全一致的自引用条目**（忽略尾斜杠差异）。
4. **`stat`** 使用 `PROPFIND`（`Depth: 0`）或 `HEAD`；**`resolve_stream`** 返回带 `Authorization` Header（如有）的直连 URL；**`mkdir`** 使用 `MKCOL`；**`rename`** 使用 `MOVE`（携带完整目标 URL 的 `Destination` 头 + `Overwrite: F`）；**`delete`** 逐项发 `DELETE`。

### 5.4 `[NEW] rust/tests/storage_tests.rs`（`wiremock` 集成测试，至少 8 个用例）

必须覆盖：
1. OpenList 登录 + `list_dir` 正常返回文件与目录（含 `thumb_url`、类型推断、`has_more`）；
2. OpenList 空目录 `content: null` 不崩溃，返回空 `entries`；
3. OpenList `get` + `resolve_stream` 正确提取 `raw_url` 与自定义 `header`；
4. OpenList `code: 403` + `"password is incorrect"` 映射为 `CoreError::PasswordRequired`；
5. OpenList `search` / `mkdir` / `rename` / `delete` 请求体与响应校验；
6. WebDAV `PROPFIND`（真实混合 `D:`/`d:` 命名空间 + 中文 `%E6%B5%8B%E8%AF%95.mkv` URL 编码 + 过滤自身目录条目）；
7. WebDAV `MKCOL` / `MOVE`（断言 `Destination` 头正确）/ `DELETE`；
8. HTTP `429` + `Retry-After: 5` 正确映射为 `CoreError::RateLimited { retry_after_secs: Some(5) }`。

### Step 3 门禁命令

```bash
export PATH="$HOME/.cargo/bin:$HOME/develop/flutter/bin:$PATH"
(cd rust && cargo fmt --check && cargo clippy --all-targets -- -D warnings && cargo test)
git add -A && git commit -m "feat(rust): step-3 implement openlist native and webdav streaming xml drivers with wiremock tests"
```

---

## 6. Step 4：传输引擎基线 + `axum 0.8` 最小本地流媒体代理

### 6.1 `[NEW] rust/src/transfer/planner.rs`

确定性纯函数分片规划器（100% 单元测试，供 Stage 2 并发引擎直接复用）：

```rust
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChunkPlan {
    pub index: i32,
    pub start: i64,
    pub end: i64, // 闭区间 [start, end]，对应 HTTP Range: bytes=start-end
}

pub fn plan_chunks(total_bytes: i64, min_chunk_size: i64, max_concurrency: i32) -> Vec<ChunkPlan> {
    if total_bytes <= 0 {
        return Vec::new();
    }
    let min_chunk = min_chunk_size.max(1);
    let max_conc = max_concurrency.max(1) as i64;
    let by_size = (total_bytes + min_chunk - 1) / min_chunk;
    let count = by_size.min(max_conc).max(1);
    let chunk_size = (total_bytes + count - 1) / count;

    let mut plans = Vec::with_capacity(count as usize);
    let mut start = 0i64;
    let mut index = 0i32;
    while start < total_bytes {
        let end = (start + chunk_size - 1).min(total_bytes - 1);
        plans.push(ChunkPlan { index, start, end });
        start = end + 1;
        index += 1;
    }
    plans
}
```
编写单元测试：0 字节、1 字节、小于阈值、整除、非整除尾片、`max_concurrency <= 0` 边界。

### 6.2 `[NEW] rust/src/transfer/manager.rs`

实现单流下载基线 `TransferManager`：
- 字段：`db: Arc<Database>`、`http: reqwest::Client`、`cancel_flags: Arc<std::sync::Mutex<HashMap<String, Arc<AtomicBool>>>>`、`tx: tokio::sync::broadcast::Sender<TransferProgressEvent>`。
- `enqueue_download(runtime: &tokio::runtime::Handle, server: ServerConfig, provider: Arc<dyn StorageProvider>, remote_path: String, local_path: String) -> CoreResult<TransferTask>`：
  1. 构造 `TransferTask`（`Uuid::new_v4().to_string()`、`status: Pending`）并写入 SQLite；
  2. 注册取消标志 `Arc<AtomicBool>`；
  3. 使用 `runtime.spawn(...)` 启动异步下载：
     - 调用 `provider.resolve_stream(&remote_path, None)`；
     - 用 `reqwest` 附加 `ResolvedStream.headers` 发起 `GET`，读取 `Content-Length`；
     - 写入 `<local_path>.part`（确保父目录存在），循环读取字节流，每次检查取消标志，每 250ms 写库并向 `tx` 发送 `TransferProgressEvent`；
     - 全部刷盘（`flush`）后原子 `tokio::fs::rename(&part_path, &local_path)`，状态置 `Completed` 并发送完成事件；
     - 若被取消则删除 `.part` 并置 `Cancelled`；出错置 `Failed` 并记录 `error_message`。
  4. **必须原样保留锚点注释**：
     ```rust
     // TODO(STAGE2-ARCHITECT): Upgrade single-stream download to concurrent Range chunked downloader
     // using plan_chunks(), AIMD 429 backoff, and SQLite transfer_chunks ETag-verified resume.
     ```
- `cancel_task(&self, task_id: &str)`、`list_tasks(&self)`、`subscribe(&self) -> broadcast::Receiver<TransferProgressEvent>`。

### 6.3 `[NEW] rust/src/proxy/mod.rs`（`axum 0.8` 严格语法！）

> **防错警告**：`axum 0.8` 路由参数语法为 **`/stream/{token}/{session_id}`**（花括号！**禁止使用旧版 `:token` 冒号语法，否则运行时直接 panic！**）。

```rust
use std::collections::HashMap;
use std::sync::Arc;
use axum::body::Body;
use axum::extract::{Path, State};
use axum::http::{HeaderMap, HeaderName, HeaderValue, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::Router;
use tokio::net::TcpListener;
use tokio::sync::RwLock;
use uuid::Uuid;
use crate::error::{CoreError, CoreResult};
use crate::models::ResolvedStream;

#[derive(Clone)]
struct ProxyState {
    access_token: String,
    sessions: Arc<RwLock<HashMap<String, ResolvedStream>>>,
    client: reqwest::Client,
}

pub struct LocalProxyServer {
    port: u16,
    access_token: String,
    sessions: Arc<RwLock<HashMap<String, ResolvedStream>>>,
}
```

实现要点：
1. `LocalProxyServer::start(runtime: &tokio::runtime::Handle) -> CoreResult<Self>`：
   - 绑定 `TcpListener::bind("127.0.0.1:0").await` 获取随机空闲端口；
   - 生成随机 `access_token = Uuid::new_v4().simple().to_string()`；
   - 注册路由 `.route("/stream/{token}/{session_id}", get(handle_stream))`；
   - `runtime.spawn(async move { let _ = axum::serve(listener, app).await; });`
2. `register_stream(&self, resolved: ResolvedStream) -> String`：存入 `sessions`，返回 `format!("http://127.0.0.1:{}/stream/{}/{session_id}", self.port, self.access_token)`。
3. `handle_stream`：
   - 校验 `token == state.access_token`，否则返回 `StatusCode::FORBIDDEN`；
   - 查找 `session_id`，不存在返回 `StatusCode::NOT_FOUND`；
   - 构造上游 `GET` 请求，附加 `resolved.headers`，若客户端带了 `Range` 头则原样透传；
   - 将上游状态码及白名单响应头（`content-type`、`content-length`、`content-range`、`accept-ranges`、`etag`）写入返回 `Response`，响应体直接用 **`Body::from_stream(upstream_resp.bytes_stream())`** 零拷贝流式转发！
   - **必须原样保留锚点注释**：
     ```rust
     // TODO(STAGE2-ARCHITECT): Add sliding-window multi-chunk RingBuffer read-ahead cache
     // and transparent 403/410 302 link re-resolution with seek cancellation.
     ```

### 6.4 `[NEW] rust/tests/transfer_and_proxy_tests.rs`

使用 `wiremock` + `tempfile` 至少覆盖 4 个端到端测试：
1. `plan_chunks` 边界单测全绿；
2. `TransferManager` 单流下载完整校验文件字节 + `.part` 临时文件已消失 + SQLite 状态为 `Completed`；
3. `LocalProxyServer` 携带正确 `token` + `Range: bytes=0-9` 返回 `206`、正确透传上游自定义 `X-Custom-Auth` 头且返回准确 10 字节；
4. `LocalProxyServer` 携带错误 `token` 返回 `403 Forbidden`。

### Step 4 门禁命令

```bash
export PATH="$HOME/.cargo/bin:$HOME/develop/flutter/bin:$PATH"
(cd rust && cargo fmt --check && cargo clippy --all-targets -- -D warnings && cargo test)
git add -A && git commit -m "feat(rust): step-4 add chunk planner, baseline transfer manager, and axum 0.8 local proxy"
```

---

## 7. Step 5：`AppCore` 状态容器、FRB v2 API 门面与代码生成

### 7.1 `[NEW] rust/src/state.rs`

```rust
use std::path::Path;
use std::sync::{Arc, OnceLock};
use crate::db::Database;
use crate::error::{CoreError, CoreResult};
use crate::models::{ServerConfig, ServerType};
use crate::proxy::LocalProxyServer;
use crate::storage::openlist::OpenListProvider;
use crate::storage::provider::StorageProvider;
use crate::storage::webdav::WebDavProvider;
use crate::transfer::manager::TransferManager;

static APP_CORE: OnceLock<Arc<AppCore>> = OnceLock::new();

pub struct AppCore {
    pub runtime: tokio::runtime::Handle,
    pub db: Arc<Database>,
    pub transfers: Arc<TransferManager>,
    pub proxy: Arc<LocalProxyServer>,
}
```

关键防错点：
- `AppCore::init(data_dir: &str)` **必须为 `async fn`**，内部通过 `tokio::runtime::Handle::current()` 捕获 FRB 的 Tokio 运行时句柄！这样即使同步 FFI 函数 `subscribe_transfer_progress` 需要 `spawn` 转发任务，也直接调用 `core.runtime.spawn(...)`，**彻底杜绝 `"no reactor running"` 运行时 Panic**！
- 若 `APP_CORE.get().is_some()` 直接幂等返回 `Ok(())`。

### 7.2 `[NEW] rust/src/api/core_api.rs`（并更新 `rust/src/api/mod.rs` 删除 `simple.rs`）

导出以下精确扁平 API（所有错误通过 `.map_err(|e| e.to_ffi_string())` 转 `Result<T, String>`）：

```rust
use crate::frb_generated::StreamSink;
use crate::models::*;

pub async fn init_core(data_dir: String) -> Result<(), String>
pub async fn list_servers() -> Result<Vec<ServerConfig>, String>
pub async fn upsert_server(config: ServerConfig) -> Result<ServerConfig, String>
pub async fn delete_server(server_id: String) -> Result<(), String>
pub async fn test_server_connection(config: ServerConfig) -> Result<Capabilities, String>

pub async fn list_directory(
    server_id: String,
    path: String,
    page: i32,
    per_page: i32,
    refresh: bool,
    password: Option<String>,
) -> Result<DirPage, String>

pub async fn search_files(
    server_id: String,
    parent: String,
    keyword: String,
    page: i32,
    per_page: i32,
) -> Result<DirPage, String>

pub async fn create_folder(server_id: String, path: String) -> Result<(), String>
pub async fn rename_item(server_id: String, path: String, new_name: String) -> Result<(), String>
pub async fn delete_items(
    server_id: String,
    dir_path: String,
    names: Vec<String>,
) -> Result<(), String>

pub async fn resolve_playback_url(
    server_id: String,
    path: String,
    password: Option<String>,
) -> Result<String, String>

pub async fn enqueue_download(
    server_id: String,
    remote_path: String,
    local_path: String,
) -> Result<TransferTask, String>

pub async fn list_transfers() -> Result<Vec<TransferTask>, String>
pub async fn cancel_transfer(task_id: String) -> Result<(), String>

/// 同步签名 + 使用 core.runtime.spawn 将 broadcast 进度推给 Dart StreamSink
pub fn subscribe_transfer_progress(sink: StreamSink<TransferProgressEvent>) -> Result<(), String>

pub async fn save_playback_progress(progress: PlaybackProgress) -> Result<(), String>
pub async fn get_playback_progress(
    server_id: String,
    remote_path: String,
) -> Result<Option<PlaybackProgress>, String>
```

> `list_directory` 行为约定：当 `!refresh && page == 1` 时，若 `db.get_dir_cache` 命中（例如 60 秒内）直接返回缓存（`from_cache: true`）；否则调 `provider.list_dir`，成功后在 `page == 1` 时回写缓存（保留注释 `// TODO(STAGE2-ARCHITECT): Implement Stale-While-Revalidate background diff refresh`）。

### Step 5 门禁命令

```bash
export PATH="$HOME/.cargo/bin:$HOME/develop/flutter/bin:$PATH"
flutter_rust_bridge_codegen generate
(cd rust && cargo fmt --check && cargo clippy --all-targets -- -D warnings && cargo test)
flutter analyze
git add -A && git commit -m "feat(ffi): step-5 wire AppCore and generate flutter_rust_bridge v2 bindings"
```

---

## 8. Step 6：Flutter 统一设计系统、Riverpod 3 状态层、三端分壳与播放器抽象

### 8.1 强制编码约定（严防 Riverpod 3 与测试坑！）

1. **直接复用 FRB 生成的 Dart 模型**：所有 UI 和 Repository 直接 `import 'package:orbis/src/rust/models.dart';`，**不要手写重复的 Dart Model 类**。
2. **Riverpod 3.x 强制语法**：
   - 严禁使用 `StateProvider`、`StateNotifier`、`StateNotifierProvider`、`ProviderRef<T>`；
   - 一律使用 `Provider`、`Notifier` / `NotifierProvider`、`AsyncNotifier` / `AsyncNotifierProvider`；
   - 所有 `async` 方法在 `await` 后写 `state` 前必须检查 `if (!ref.mounted) return;`；
   - 更新集合状态一律返回新实例（`state = [...state, item]`）。
3. **无头测试解耦**：UI 层绝不直接 import `rust/api/core_api.dart` 或直接实例化 `media_kit.Player()`，必须通过 `coreRepositoryProvider` 与 `playerBackendFactoryProvider` 注入，从而在 `flutter test` 中完全无头可测。

### 8.2 文件清单与职责

| 文件路径 | 核心职责 |
| :--- | :--- |
| `lib/main.dart` | `WidgetsFlutterBinding.ensureInitialized()` → `MediaKit.ensureInitialized()` → `await RustLib.init()` → 获取 `getApplicationSupportDirectory()` 调 `initCore(dataDir: ...)` → `runApp(const ProviderScope(child: OrbisApp()))` |
| `lib/app.dart` | `ConsumerWidget`，挂载 `MaterialApp.router`、深浅色 `AppTheme` 与 `appRouterProvider` |
| `lib/core/theme/app_theme.dart` | 统一自定义 Design System（清爽蓝灰现代文件管理器配色、紧凑桌面间距与清晰焦点边框样式） |
| `lib/core/platform/form_factor.dart` | `enum AppFormFactor { desktop, mobile, tv }` + 纯函数 `resolveFormFactor({required double width, required bool isTv, required TargetPlatform platform})`（`isTv == true` → `tv`；Windows/Linux/macOS 或 `width >= 900` → `desktop`；否则 `mobile`） |
| `lib/core/bridge/core_repository.dart` | 抽象接口 `CoreRepository`，方法签名与 `core_api.dart` 一一对应 |
| `lib/core/bridge/rust_core_repository.dart` | `CoreRepository` 真实实现，委托给 `lib/src/rust/api/core_api.dart` |
| `lib/core/providers/core_providers.dart` | `coreRepositoryProvider`、`formFactorOverrideProvider`（默认 `null`，测试与调试可强切三端壳）、`playerBackendFactoryProvider` |
| `lib/core/providers/server_provider.dart` | `ServerListNotifier`（Riverpod 3 `AsyncNotifier`）与 `ActiveServerIdNotifier`（`Notifier<String?>`） |
| `lib/core/providers/browser_provider.dart` | `BrowserState`（当前路径、文件列表、排序字段/升降序、是否加载中、错误信息、是否搜索态）+ `BrowserNotifier`（进入目录、返回上级、刷新、搜索、新建文件夹、重命名、删除、提交目录密码） |
| `lib/core/providers/transfer_provider.dart` | `TransferListNotifier`（拉取队列、入队下载、取消任务、监听进度流实时合并更新） |
| `lib/core/router/app_router.dart` | 手写 `GoRouter`：`/`（`AdaptiveBrowserPage`）、`/transfers`、`/preview/media`、`/preview/image`、`/preview/text`、`/settings` |
| `lib/features/servers/server_form_dialog.dart` | 新增/编辑 OpenList / WebDAV 站点弹窗（支持 URL、类型切换、用户名密码、自签名 TLS 开关、“测试连接”按钮） |
| `lib/features/browser/widgets/breadcrumb_bar.dart` | 可点击跳级的路径面包屑条 |
| `lib/features/browser/widgets/file_list_tile.dart` | 统一图标（按 `FileType` 区分）、人类可读文件大小、修改时间与快捷菜单 |
| `lib/features/browser/widgets/folder_password_dialog.dart` | 遇到 `[PASSWORD_REQUIRED]` 错误时弹出的目录密码输入框 |
| `lib/features/browser/shells/desktop_shell.dart` | **桌面壳**：左侧固定站点侧栏（+ 添加站点按钮）+ 顶部工具栏（返回/面包屑/搜索框/刷新/新建目录/切换传输抽屉）+ 表格表头排序（名称/大小/修改时间）+ 虚拟化 `ListView.builder` + 右侧可折叠传输面板（保留 `// TODO(STAGE2-ARCHITECT): Add box selection, Ctrl/Shift multi-select, keyboard shortcuts, context menu, and OS drag-and-drop upload.`） |
| `lib/features/browser/shells/mobile_shell.dart` | **手机壳**：底部 `NavigationBar`（文件 / 传输 / 设置）+ 顶部站点切换与搜索 + 触控列表 + `showModalBottomSheet` 单项操作（预览/下载/重命名/删除） |
| `lib/features/browser/shells/tv_shell.dart` | **Android TV 壳**：只读 10 英尺大卡片 `GridView.builder` + `Focus` 焦点高亮缩放边框 + 顶部“手机扫码配网（Stage 2）”占位提示（保留 `// TODO(STAGE2-ARCHITECT): Implement LAN QR pairing server and D-pad focus memory stack.`） |
| `lib/features/browser/adaptive_browser_page.dart` | 根据 `resolveFormFactor` 分发到 `DesktopShell` / `MobileShell` / `TvShell`，并处理点击文件按 `FileType` 跳转对应预览页 |
| `lib/features/transfers/transfers_panel.dart` | 传输任务队列列表（文件名、状态徽标、线性进度条、速率、取消按钮） |
| `lib/features/preview/player_backend.dart` | 抽象 `PlayerBackend` 接口（`open`, `play`, `pause`, `seek`, `setHardwareDecode`, `dispose`, 状态流；保留 `// TODO(STAGE2-ARCHITECT): Add AndroidX Media3 implementation for Android TV hardware decode fallback.`） |
| `lib/features/preview/media_kit_backend.dart` | 基于 `media_kit` (`libmpv`) 的 `PlayerBackend` 实现，提供 `VideoController` 供播放页渲染 |
| `lib/features/preview/media_player_page.dart` | 接收 `serverId` + `remotePath` → 调用 `resolvePlaybackUrl` 获取 `127.0.0.1` 代理地址 → 用 `PlayerBackend` 播放 + 基础播放/暂停/进度条 + “外部播放器打开”按钮（调用 `url_launcher` 打开代理 URL） |
| `lib/features/preview/image_preview_page.dart` | 经本地代理 URL + `InteractiveViewer` 实现缩放预览 |
| `lib/features/preview/text_preview_page.dart` | 经本地代理 URL 读取头部轻量文本内容展示（限制最大读取 256KB 防大日志 OOM） |

### 8.3 必写无头测试（`test/`）

- `[NEW] test/fakes/fake_core_repository.dart`：纯内存实现 `CoreRepository`（预置 1 个 OpenList 站点与多类型测试文件，零原生 `.so` 依赖）。
- `[NEW] test/form_factor_test.dart`：验证 desktop / mobile / tv 判定逻辑。
- `[NEW] test/browser_provider_test.dart`：用 `ProviderContainer` + `FakeCoreRepository` 测试加载目录、进子目录、返回上级、排序、搜索与错误捕获。
- `[NEW] test/adaptive_shells_widget_test.dart`：
  - 视口 `1280x800` 验证 `DesktopShell` 渲染站点侧栏、面包屑、文件项与传输抽屉切换；
  - 视口 `390x844` 验证 `MobileShell` 渲染底部 `NavigationBar` 与列表；
  - `formFactorOverrideProvider` 设为 `AppFormFactor.tv` 验证 `TvShell` 渲染 TV 网格与扫码配网占位提示。
- `[NEW] test/transfers_panel_widget_test.dart`：验证传输任务进度渲染与点击取消触发回调。

### Step 6 门禁命令（含无头 Linux 全链路真实编译！）

```bash
export PATH="$HOME/.cargo/bin:$HOME/develop/flutter/bin:$PATH"
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test
# 终极无头端到端编译验证：校验 CMake + Cargokit + Rust .so + media_kit + GTK3 链接
flutter build linux --debug
git add -A && git commit -m "feat(flutter): step-6 implement design system, riverpod 3 state, 3 adaptive shells, and player abstraction"
```

---

## 9. Step 7：GitHub Actions CI/CD、交接报告与精简回传打包

### 9.1 `[NEW] .github/workflows/ci.yml`
- 触发：`push` / `pull_request`（`main` 分支）
- `rust-core` Job（`ubuntu-latest`）：`cargo fmt --check`、`cargo clippy --all-targets -- -D warnings`、`cargo test`
- `flutter-linux` Job（`ubuntu-latest`）：安装 `libmpv-dev libgtk-3-dev clang cmake ninja-build pkg-config` + Rust + Flutter → `flutter pub get` → `dart format --output=none --set-exit-if-changed lib test` → `flutter analyze` → `flutter test` → `flutter build linux --debug`

### 9.2 `[NEW] .github/workflows/release.yml`
- 触发：Git Tag `v*`
- **Tier-1（阻断发布）**：
  - `build-windows` (`windows-latest`)：`flutter build windows --release` → 打包 `orbis-windows-x64.zip`
  - `build-android` (`ubuntu-latest`，含 Java 17 + Android SDK/NDK + `cargo-ndk`)：`flutter build apk --release --split-per-abi`（同时保留 `arm64-v8a` 与 `armeabi-v7a`）
- **Tier-2（`continue-on-error: true`，社区实验版）**：
  - `build-linux` (`ubuntu-22.04`)：`flutter build linux --release` → 打包 `orbis-linux-x64.tar.gz`（保留 `# TODO(STAGE2-ARCHITECT): Package AppImage with linuxdeploy`）
  - `build-macos` (`macos-latest`)：`flutter build macos --release` → 打包未签名 `orbis-macos-unsigned.zip`
- **Tier-3（`continue-on-error: true`，仅验编译）**：
  - `build-ios-unsigned` (`macos-latest`)：`flutter build ios --release --no-codesign`

### 9.3 `[NEW] HANDOFF_REPORT.md`（必须由 Flash 真实填报）

必须在仓库根目录生成 `HANDOFF_REPORT.md`，包含以下 4 个章节：
1. **Commit 与门禁验收表**：贴出 `git log --oneline` 以及最终一次全量重跑 `cargo test`、`flutter analyze`、`flutter test`、`flutter build linux --debug` 的真实结果摘要；
2. **完整受控文件清单**：贴出 `git ls-files`；
3. **Stage 2 锚点清单**：贴出 `grep -rn "TODO(STAGE2-ARCHITECT)" rust/ lib/ .github/` 的原样输出；
4. **偏差与风险说明**：如实记录任何依赖版本微调、环境警告或未决事项（严禁隐瞒）。

### Step 7 门禁命令

```bash
export PATH="$HOME/.cargo/bin:$HOME/develop/flutter/bin:$PATH"
python3 -c "import yaml, glob; [yaml.safe_load(open(f)) for f in glob.glob('.github/workflows/*.yml')]; print('YAML OK')"
grep -rn "TODO(STAGE2-ARCHITECT)" rust/ lib/ .github/
(cd rust && cargo fmt --check && cargo clippy --all-targets -- -D warnings && cargo test)
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test
git add -A && git commit -m "ci: step-7 add github actions workflows and stage-1 handoff report"
```

### 9.4 跨机精简搬运指令（给用户搬回 Stage 2 宿主机用）

> **切勿直接拷贝整个目录！** `rust/target/` 与 `build/` 体积高达 3~5 GB。请用以下任一方式只打包干净源码与完整 Git 历史（约 1~3 MB）：

```bash
# 方式 A（推荐）：导出单文件 Git Bundle（保留完整提交记录且零构建垃圾）
git bundle create ../orbis-stage1.bundle --all
# 在目标机器恢复：
# git clone orbis-stage1.bundle /home/agent/openlist-webdav-client

# 方式 B：用 git archive 打包纯净源码压缩包
git archive --format=tar.gz -o ../orbis-stage1-src.tar.gz HEAD
```
