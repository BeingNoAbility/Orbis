# OpenList + WebDAV 跨平台高速客户端：首席架构师评估与技术蓝图

> [!NOTE]
> 本文档基于前置 7 轮架构对齐（Design Tree 决策收敛）整理而成，目标是给出一份**零妥协、防烂尾、可直接在 GitHub Actions 落地**的独立开发者工程蓝图。

---

## 0. 已锁定架构决策总览（Consensus）

| 决策维度 | 最终锁定方案 | 排雷结论 |
| :--- | :--- | :--- |
| **核心产品定位** | **OpenList 原生 API 一等公民的高速文件管理器 + 轻量无缝媒体预览**（WebDAV 仅作兼容降级层） | 不卷重度影视刮削墙，不做纯 WebDAV 壳 |
| **UI 与形态策略** | **统一自定义设计系统（Design System）+ 三端交互分壳**（桌面 Explorer / 手机触控 / TV 只读媒体焦点视图） | 拒绝一套界面生搬硬套到遥控器 TV 端 |
| **平台交付分级** | **Tier-1**：Windows / Android / Android TV；**Tier-2 (CI 实验版)**：Linux AppImage / macOS 未签名 DMG；**Tier-3**：iOS 保持可编译或未签名 IPA | 绝不为无实体机的 iOS 反向绑架主力端技术栈 |
| **协议边界与核心** | 垂直聚焦 **OpenList API + WebDAV**，**弃用 `rclone`**，自研轻量高吞吐分片与预读引擎；抽象 `StorageProvider` 预留二期扩展 SMB/SFTP/S3 | **永不内置主流网盘直连**（避免重建 OpenList） |
| **多媒体外包路线** | 全端首选 **`libmpv`（`media_kit`）** 统一覆盖；抽象播放器接口预留 TV 切 **AndroidX Media3**；全端支持经**本地高速代理**一键唤起外部播放器 | 解决全格式解码同时保留 TV 硬解逃生舱 |
| **前后端技术栈** | **Flutter (UI 三壳) + Rust Core (`flutter_rust_bridge` v2)** | 排雷 Tauri v2（移动端 WebView 播放与 TV 焦点灾难） |
| **开源与合规策略** | **开源免费（GPL-3.0 / AGPL-3.0）**，与 OpenList 生态对齐 | 消除 `libmpv`/FFmpeg GPL 法律风险，借社区补足 Apple/Linux 真机测试 |

---

## 1. 市场与立项评估：是不是伪需求？护城河在哪里？

### 1.1 竞品全景与“红海避让”

客观地说，如果你只做一个“通用 WebDAV 客户端”，市场早已被切分殆尽：

| 终端 | 现有头部方案 | 用户的真实痛点（你的切入缝隙） |
| :--- | :--- | :--- |
| **Windows 桌面** | `OpenList-Desktop` + `Rclone` / `RaiDrive` / `CloudDrive2` 挂载进资源管理器 | WebDAV 挂载在 Windows Explorer 下常因**大目录单次 `PROPFIND` 卡死、资源管理器缩略图疯狂拉流导致网盘风控封禁、无可视化断点续传队列**而崩溃 |
| **Android 手机** | `MiXplorer` / `Solid Explorer` / `MT 管理器` / `CX` | 普遍只认通用 WebDAV（吃不到 OpenList 分页、缩略图、服务端搜索和离线下载）；内置播放弱，频繁跳外部播放器极其割裂 |
| **Android TV** | `VidHub` / `AfuseKt` / `Kodi` / `Nova` | 偏重度影视库刮削与订阅付费；许多用户只想要一个**极速、免费、不折腾刮削、扫码即连、点目录直接 4K 秒播**的干净 OpenList 入口 |
| **官方客户端现状** | `OpenList-Desktop` / `OpenList-Mobile` | 官方应用定位是**本地运行与管理 OpenList 服务端 + 挂载服务**，并非高性能远程浏览、并发传输与流媒体消费客户端 |

### 1.2 结论：非伪需求，但只有吃透“三个差异化引擎”才能破局

只要守住以下三个竞品普遍做不好（或不愿做）的硬核差异化，你的项目就有极强的社区传播力：

1. **OpenList 原生 API 降维打击通用 WebDAV**：利用 `POST /api/fs/list` 分页拉取、`thumb` 原生缩略图、`/api/fs/search` 服务端瞬时搜索、`/api/fs/get` 直接解析 `raw_url` 与上游鉴权 Header，以及离线下载任务管理——目录加载体感比传统 WebDAV 快一个数量级。
2. **本地 HTTP 流式并发预读代理（杀手级护城河）**：针对夸克/115/阿里/百度等网盘经 OpenList 302 后**单线程限速、防盗链 Header 校验、直链 15~60 分钟过期**三大痛点，在 Rust 核心里内置本地代理：把单线程播放请求转化为**多线程滑动窗口预读**，自动注入 Header、遇到 `403` 无感刷新 302 直链。无论内置播放还是唤起 PotPlayer/MX Player，4K Remux 都能秒开不转圈。
3. **跨端统一传输队列 + 极客级轻量预览**：带 SQLite 持久化断点的并发分片上传/下载队列 + 无需完整下载就能经 HTTP Range 在线窥探 ZIP/CBZ 压缩包与漫画目录。

---

## 2. 总体架构与技术栈选型（Flutter + Rust Core）

### 2.1 分层系统架构图

```mermaid
flowchart TD
    subgraph UI["Flutter Presentation Layer (Unified Design System)"]
        D["Desktop Shell (Win / Linux / macOS): Tree + Columns + ContextMenu + DnD"]
        M["Mobile Shell (Android / iOS): Touch List + BottomSheet + Swipe"]
        T["Android TV Shell: 10-ft Focus Grid + QR Pairing + Media Only"]
    end

    subgraph Media["Preview & Playback Outsourcing Layer"]
        P["PlayerFacade Interface"]
        MPV["media_kit (libmpv Primary)"]
        M3["AndroidX Media3 (TV Fallback Hook)"]
        EXT["External Player Launcher (PotPlayer / MPV / MX)"]
        DOC["pdfrx (PDFium) / Image / Text-Code / CBZ"]
    end

    subgraph Bridge["FFI Boundary"]
        FRB["flutter_rust_bridge v2 (Async + Stream Sink + Zero-Copy Bytes)"]
    end

    subgraph Core["Rust High-Throughput Core (Tokio Runtime)"]
        ST["StorageProvider Trait"]
        OL["OpenList Native API Driver"]
        WD["WebDAV Driver (PROPFIND Streaming XML)"]
        FUT["Future Drivers (SMB / SFTP / S3)"]
        XFER["Chunked Transfer Engine (Multi-Range + Retry + Speed Limit)"]
        PROXY["Local HTTP Streaming Proxy (127.0.0.1:ephemeral)"]
        CACHE["SQLite WAL (Dir Cache + Transfer Checkpoints + Playback Pos)"]
    end

    D --> P
    M --> P
    T --> P
    D --> DOC
    M --> DOC

    P --> MPV
    P --> M3
    P --> EXT

    MPV -->|"HTTP Range Stream"| PROXY
    M3 -->|"HTTP Range Stream"| PROXY
    EXT -->|"HTTP Range Stream"| PROXY

    UI --> FRB
    DOC --> FRB
    FRB --> ST
    FRB --> XFER
    FRB --> CACHE

    ST --> OL
    ST --> WD
    ST -.-> FUT

    PROXY --> ST
    XFER --> ST
    XFER --> CACHE
```

### 2.2 技术栈细粒度选型清单

| 层级 | 推荐选型 | 选型理由与关键工程细节 |
| :--- | :--- | :--- |
| **UI 与状态管理** | **Flutter + Riverpod (或 Bloc) + GoRouter** | 统一视觉 Token（基于自定义 ThemeExtension，而非生硬套用 Material/Fluent），严格按 `DeviceFormFactor` 路由到 Desktop / Mobile / TV 三套交互壳。大目录必须用 `SliverList.builder` / `super_sliver_list` 虚拟化渲染 |
| **FFI 桥接** | **`flutter_rust_bridge` v2 (`v2.13+`)** | 支持原生 `async fn`、Rust 到 Dart 的有序 `StreamSink`（用于实时推送传输进度/目录增量）、以及 Flutter Native Assets 集成 |
| **Rust 异步与网络** | **`tokio` + `reqwest` (rustls) / `hyper` v1** | **强制使用 `rustls` 而非 OpenSSL**：彻底消除交叉编译 Android/Windows/macOS/Linux 时的 `libssl` 地狱！启用 HTTP/2 连接池与可配置 TLS（兼容自签名内网证书） |
| **本地流媒体代理** | **`hyper` / `axum` 轻量内嵌服务** | 监听 `127.0.0.1:<随机空闲端口>` + 每次启动随机生成一次性 Token 路径（防本机其他进程盗链），实现多线程 RingBuffer 滑动窗口预读 |
| **本地持久化** | **`rusqlite` (bundled SQLite + WAL 模式)** | 一库多用：目录元数据 LRU 缓存（二次打开瞬间渲染）、分片传输断点状态机、播放进度、账号配置（密码/Token 存系统安全存储 `flutter_secure_storage`） |
| **WebDAV 解析** | **`quick-xml`（流式解析）** | **绝不用 DOM 树一次吃进内存！** 万级文件 `PROPFIND` XML 用流式事件边解析边落盘/推流给 UI，防止 TV 盒子 OOM |
| **桌面原生增强** | `window_manager` + `desktop_drop` + `tray_manager` + `contextmenu` | 补齐 Flutter 桌面端“像原生资源管理器”的最后 20% 质感（窗口记忆、拖入上传、托盘后台保活、鼠标右键菜单、全局快捷键） |

### 2.3 GitHub Actions 全平台自动构建矩阵（零 Apple 实体机方案）

> [!IMPORTANT]
> 遵循“分级交付”原则：Tier-1 流水线失败阻断发版；Tier-2/Tier-3 设为 `continue-on-error: true` 或独立 Workflow，避免 Xcode/Ubuntu 环境突发升级卡死主力端发布。

| 平台 | Runner | 推荐产物 | 关键注意事项 |
| :--- | :--- | :--- | :--- |
| **Windows (Tier-1)** | `windows-latest` | 便携 `.zip` + InnoSetup `.exe` 安装包 | 捆绑 Rust `.dll`、`mpv-2.dll`、`pdfium.dll`；使用 `cargo-ndk` 无需额外工具链，MSVC 直接编 |
| **Android 手机 & TV (Tier-1)** | `ubuntu-latest` | **分 ABI APK**（`arm64-v8a`、`armeabi-v7a`） | **极度重要**：老旧电视盒子大量仍是 32 位 `armeabi-v7a`！同时在 AndroidManifest 声明 `android.software.leanback` (`required="false"`) 与 `LEANBACK_LAUNCHER`，**单包双形态自动识别手机/TV** |
| **Linux (Tier-2)** | `ubuntu-latest` (建议旧版 LTS 如 22.04 降 glibc 门槛) | **AppImage**（社区可额外贡献 Flatpak Manifest） | 用 `linuxdeploy` 将 `libmpv` 与核心动态库打入 AppImage 内部，避免不同发行版 `libmpv.so.1` vs `.2` 冲突 |
| **macOS (Tier-2)** | `macos-latest` | Universal / `arm64` 未签名 `.dmg` | Release Notes 明确标注未公证及 `xattr -cr` 解除隔离命令；后续有赞助再接入 `\$99/年` 公证 |
| **iOS (Tier-3)** | `macos-latest` | 未签名 `.ipa`（`--no-codesign`） | 仅验证代码编译不炸，明确标注“供自签/TrollStore/自行 Xcode 编译”，不承诺真机体验 |

---

## 3. 多媒体与文档预览“零维护外包”矩阵

### 3.1 核心预览内核选型

| 媒体类型 | 推荐外包内核 / 方案 | 跨端覆盖与维护成本评估 | 架构师避坑提示 |
| :--- | :--- | :--- | :--- |
| **视频 / 音频** | **`media_kit` (`libmpv`)** + 抽象 `PlayerBackend` 接口 | **全端通吃**，一次集成覆盖 MKV / MP4 / TS / HEVC / AV1 / FLAC / APE / ASS 特效字幕 / 内封外挂多音轨 | 1. 音频播放直接复用 `media_kit` 音频模式 + `audio_service`（锁屏/通知栏/后台切歌），**不要单独引入第二套音频引擎**；<br>2. 务必检查 `media_kit` 社区维护的 **Android 15/16 的 16KB 页对齐** `.so` 包；<br>3. 预留 `Media3` 适配层应对低配 TV 盒子特殊硬解 bug |
| **图片 / 动图** | Flutter 原生引擎 + `extended_image`（手势缩放/大图分块） + Rust 侧 `image` crate（缩略图/HEIF 兜底） | **零额外重型依赖**，覆盖 JPG / PNG / WebP / GIF / AVIF / BMP | OpenList 优先直接拉取服务端 `thumb` 字段做网格预览；点开原图时走本地缓存，严禁直接把 30MB 原图塞进网格列表！ |
| **PDF 文档** | **`pdfrx` (`v3.x`, 底层 PDFium)** | **极度成熟、零维护**，Windows / Android / Linux / macOS / iOS 全平台硬件加速渲染 + 文本搜索选择 | 配合 Rust 侧**按需 Range 字节加载回调**（`PdfDocument.openCustom`），打开 500MB 的扫描版 PDF 也能秒开第 1 页而无需整本下载！ |
| **EPUB 电子书** | **避坑警告：不要用冷门纯 Dart EPUB 插件！** 推荐两选一：<br>A. **轻量章节滚动模式**：Rust 解压提取 XHTML 章节 + `flutter_widget_from_html` 渲染（全端零 WebView 依赖，维护成本极低）；<br>B. **完整仿真翻页**：内置 `foliate-js` 跑在平台 WebView 内 | 方案 A 覆盖 80% 轻量阅读需求且 0 打包麻烦；方案 B 排版最好但 Windows 需 WebView2、Linux 需 WebKitGTK | **强烈建议一期采用方案 A（纯原生章节滚动 + 字号/护眼/深色/进度记忆），或者桌面端直接支持“临时下载并调用系统阅读器”**，绝不要陷入自研电子书排版引擎的泥潭 |

### 3.2 高频、轻量、极高用户好评的“加分格式”清单

以下格式在 OpenList / NAS 玩家中极高频，且借助 **Rust 底层 + HTTP Range** 几乎零维护成本就能做出“降维打击”的体验：

1. **漫画与图包（`CBZ` / `CBR` / `ZIP` / `7z` 在线直看）**：通过 HTTP Range 只拉取 ZIP 尾部的 Central Directory 索引（几 KB 流量），用户点开几百 MB 的压缩包能直接当文件夹逛，甚至直接左右滑动看漫画、单独解压其中某 1 个文件——**极其惊艳且完全不依赖重型第三方 SDK**。
2. **纯文本 / 代码 / 配置 / 日志（`TXT` / `MD` / `JSON` / `YAML` / `XML` / `NFO` / `SRT` / `ASS` / `LRC`）**：用 `flutter_markdown_plus` + 轻量代码高亮；关键细节是**流式分页/头部截断加载**（比如 2GB 的 `.log` 文件只用 Range 读前 256KB，绝不整文件拉爆内存）。
3. **矢量图与字幕联动（`SVG` + 同名外挂字幕自动发现）**：播放视频时，自动检索同目录及 OpenList `related` 字段里的 `.ass` / `.srt` / `.vtt` 字幕与 `.lrc` 歌词并自动挂载进 `libmpv`。
4. **外部播放器“白嫖加速”通道**：无论 Windows（PotPlayer / MPV / VLC / IINA）还是 Android（MX Player / mpv-android / Nova），点击“外部打开”时传入的是你的 **`http://127.0.0.1:<port>/stream/<token>/<id>`** 本地代理地址，而非原始直链——外部软件瞬间免费获得你的多线程预读与防盗链续期能力。

---

## 4. 协议边界与底层核心设计

### 4.1 协议抽象边界（`StorageProvider` Trait）

在 Rust 核心层只定义一套干净的异步能力接口，严守**“标准协议可插拔、网盘直连零容忍”**红线：

```rust
pub struct Capabilities {
    pub supports_pagination: bool,     // OpenList: true | WebDAV: false
    pub supports_server_search: bool,  // OpenList: true | WebDAV: false
    pub supports_thumbnails: bool,     // OpenList: true | WebDAV: false
    pub supports_direct_link: bool,    // OpenList: true | WebDAV: depends
    pub supports_offline_dl: bool,     // OpenList: true | WebDAV: false
}

#[async_trait]
pub trait StorageProvider: Send + Sync {
    fn capabilities(&self) -> Capabilities;
    async fn list_dir(&self, path: &str, page: u32, per_page: u32, refresh: bool) -> Result<Page<FileEntry>>;
    async fn stat(&self, path: &str) -> Result<FileEntry>;
    async fn resolve_stream(&self, path: &str) -> Result<ResolvedSource>; // 返回 URL + 必需 Headers + TTL
    async fn upload_stream(&self, path: &str, reader: BoxedStream, len: u64) -> Result<()>;
    async fn rename(&self, from: &str, to: &str) -> Result<()>;
    async fn delete(&self, paths: &[String]) -> Result<()>;
    // 扩展能力默认返回 Err(Unsupported)，UI 根据 Capabilities 自动显隐入口
    async fn search(&self, parent: &str, keyword: &str, page: u32) -> Result<Page<FileEntry>> { ... }
}
```

- **OpenList 原生驱动（一等公民）**：完整对接 `/api/auth/login`（含 2FA 与 JWT 自动续期）、`/api/fs/list`、`/api/fs/get`、`/api/fs/search`、`/api/fs/put`（流式上传）、`/api/fs/rename`/`move`/`copy`/`remove`/`mkdir`、以及目录密码（`password`）按路径前缀自动缓存记忆。
- **WebDAV 驱动（二等兼容）**：实现 RFC 4918 `PROPFIND`（`Depth: 1` + 流式 XML 解析）、`GET/HEAD`（支持 Range）、`PUT`、`MKCOL`、`MOVE`、`COPY`、`DELETE`，兼容 Basic/Digest 鉴权。
- **二期低成本扩展**：得益于该 Trait，未来若社区呼声高，引入 `SMB` / `SFTP` / `S3`（或局部复用 Apache OpenDAL）只需新增独立 Driver 模块，**UI 层和传输调度层一行代码不用改**。

### 4.2 为什么必须弃用 `rclone`，并把这三个模块做成自研护城河？

| 维度 | 嵌入 `rclone` 方案 | 自研 Rust 核心方案（推荐） |
| :--- | :--- | :--- |
| **OpenList 原生 API 支持** | 无（只支持通用 WebDAV，丢掉全部 OpenList 特性） | 100% 原生一等公民 |
| **Android / TV 包体与内存** | 每 ABI +30~50MB；Go 运行时 GC 在 1~2GB TV 盒子极易 OOM；受 Android W^X 限制 | Rust 静态编译仅约 **4~8MB**；无 GC，空闲常驻内存 `< 15MB` |
| **302 防盗链与直链过期续期** | 难以与播放器 Seek 周期精准协同 | 本地代理拦截 `403`/`410`，毫秒级静默调 `/api/fs/get` 刷新直链并无感重试当前 Chunk |
| **传输调度精细度** | 受限于 RC HTTP API 粗粒度控制 | 原生异步任务状态机：任意暂停/恢复、动态调整并发分片数、全局/单任务限速、应用重启 SQLite 精确续传 |

---

## 5. 首席架构师的 10 个致命工程盲区与防御清单

以下 10 个坑在设计阶段极容易漏掉，任何一个在上线后都会引发灾难级返工：

> [!CAUTION]
> 请将第 1、2、4、6 项纳入 MVP 架构设计评审的强制通过标准，不要留到后期“重构补救”。

1. **OpenList 302 跳转丢失 Header 与直链时效陷阱**
   - **现象**：许多网盘直链（如夸克/115/百度）要求特定 `User-Agent` 或 `Referer`，而标准 HTTP 客户端在遇到跨域名 `302` 重定向时会主动剥离 `Authorization` 头；此外影片暂停 30 分钟后继续播放或拖动进度条，原 `raw_url` 签名已过期报 `403`，播放器直接报错退出。
   - **防御**：所有播放与下载流量一律经由 Rust `ResolvedSource` 解析器统一管理，手动控制重定向（`Policy::none()`）精准投喂上游要求的 Header，并在本地流媒体代理中对 `401/403/410` 实现**单次透明续签重试**。

2. **多线程分片对“不支持 Range / 限并发风控”网盘的反杀**
   - **现象**：盲目对所有文件开 16 线程下载，遇到不支持 `Accept-Ranges: bytes` 的源站会重复下载整个文件；遇到严控并发的网盘（如某些免费盘）直接触发 `429 Too Many Requests` 甚至封号。
   - **防御**：首包必须探测 `Accept-Ranges` 与 `Content-Range`；支持**按站点/路径前缀配置并发策略**（默认保守 4~6 线程），遇到 `429` 触发自适应退避降级（AIMD 算法，先减半并发再逐步探测恢复）。

3. **万级超大目录的渲染卡顿与 WebDAV 内存爆炸**
   - **现象**：动漫/摄影图库单个文件夹常有 5,000~50,000 个文件；WebDAV 一次 `PROPFIND` 返回数十 MB XML，Dart 侧 JSON 反序列化 + 排序直接主线程掉帧卡死 5 秒。
   - **防御**：**排序、过滤、分页切片全部下沉到 Rust + SQLite 索引执行**；Flutter UI 仅向 Rust 查询当前视口需要的轻量化窗口数据（例如每次拉取 200 条），配合“先展示本地缓存旧列表 + 后台静默 Diff 刷新（Stale-While-Revalidate）”策略实现真正秒开。

4. **Android TV 遥控器三大真实地狱（焦点丢失 / 输入密码 / 低内存 OOM）**
   - **现象**：TV 用户拿着只有上下左右 OK 返回键的遥控器，根本不可能输入 `https://nas.example.com:5244` 和复杂密码；Flutter 动态列表局部刷新时焦点极易跳飞到顶部；1GB 内存电视盒子同时开 UI + Rust 预读缓存 + `libmpv` 解码直接闪退。
   - **防御**：
     - **零打字扫码配网**：TV 端开机启动局域网临时配对服务并展示二维码，手机客户端（或浏览器）扫码一键把加密后的 OpenList 配置推送到电视；
     - **焦点记忆栈**：每个目录层级记录上次聚焦项索引，按返回键精准恢复焦点；
     - **TV 内存预算硬上限**：识别 TV 模式后，Rust 本地代理滑动窗口缓存强制封顶（如 `16~32MB`），图片解码严格按显示尺寸 `cacheWidth` 降采样。

5. **Android 10+ 后台传输杀进程 & Android 15/16 的 16KB 内存页对齐**
   - **现象**：手机锁屏下载大文件 1 分钟后网络断开、Rust 线程被系统冻结；部分预编译旧版原生 `.so`（含 `libmpv`/Rust）在 2025~2026 新机（16KB page size 设备）上直接启动崩溃或无法上架。
   - **防御**：下载/上传任务运行期间必须拉起 Android **Foreground Service**（带实时进度通知栏 + `dataSync` 服务类型）；CI 中统一验证所有 `.so`（Rust 侧配置 `-C link-arg=-Wl,-z,max-page-size=16384`，`media_kit` 选用支持 16KB 对齐的构建）。

6. **网络切换（Wi-Fi ↔ 5G）与断点续传的数据完整性**
   - **现象**：切网瞬间大量 TCP 半开连接僵死 60 秒无报错；断点续传期间远端文件被修改过，拼接出损坏文件。
   - **防御**：每个 HTTP Chunk 强制设置精细的 **Read Stall Timeout**（如 15 秒无字节流动即主动重置连接，而非依赖超长总超时）；SQLite 断点记录必须同时校验远端 **`ETag` / `Last-Modified` / `Size`**，若远端文件已变更则自动废弃旧分片重下；未完成文件一律写入 `.part` 临时后缀，全部校验落盘后再原子 `rename`。

7. **大文件上传的 OpenList 代理瓶颈与超时**
   - **现象**：下载可以走 302 直连，但 OpenList 上传（`PUT /api/fs/put`）通常需要**先流经 OpenList 服务端中转**，部分反向代理（如 Nginx 默认 `client_max_body_size` / `proxy_read_timeout`）或 Cloudflare（100MB 单请求上限）会直接切断大文件上传。
   - **防御**：客户端上传必须使用**纯流式请求体（Zero-Copy File Stream，严禁把文件读入内存）**，明确上报服务端返回的状态码并给出可读排错提示（如识别 Cloudflare 413/524 或 Nginx 超时），并在设置中暴露“表单直传 vs 流式 `PUT`”选项。

8. **Flutter 桌面端（Windows）“不像资源管理器”的细节死穴**
   - **现象**：很多 Flutter 桌面软件感觉“像手机 App 放大版”，用户用 3 分钟就卸载。
   - **防御**：Windows 壳必须补齐 6 个肌肉记忆细节：① 框选多选 + `Ctrl` / `Shift` 连续多选；② 快捷键（`Ctrl+A/C/X/V`、`F2` 重命名、`Del` 删除、`F5` 刷新、`Backspace` 返回上级、`Space` 快速预览）；③ 鼠标侧键前进/后退；④ 文件夹右键上下文菜单；⑤ 系统资源管理器文件直接拖入窗口触发上传；⑥ 地址栏点击可切换成文本路径直接粘贴跳转。

9. **目录加密（Folder Password）、多账号隔离与令牌过期雪崩**
   - **现象**：OpenList 允许给子目录单独设密码；JWT 过期时如果一个页面并发发出 20 个缩略图/列表请求，会同时触发 20 次重复登录甚至被后端限流。
   - **防御**：在 Rust 认证层实现 **Singleflight（并发合并）刷新锁**——同一时刻最多只有 1 个协程执行重新登录，其余 19 个挂起等待新 Token 后自动重放；子目录密码按 `(server_id, path_prefix)` 加密持久化，匹配最长前缀自动填入。

10. **Linux 桌面碎片化引发的音频/硬件解码黑屏**
    - **现象**：Wayland / X11 + NVIDIA 闭源驱动 / Intel VAAPI / AMD 组合下，`libmpv` 默认硬解参数极易黑屏有声或绿屏。
    - **防御**：播放器设置页必须内置**软解 / 自动硬解（`hwdec=auto-safe`）一键切换开关**，且在首次硬解初始化失败时自动回退软解并记录诊断日志，方便社区用户提 Issue 时一键导出日志。

---

## 6. 防烂尾分阶段落地路线图

独立开发跨平台项目最怕“大而全同时开工，半年连主流程都没跑通”。建议严格按三阶段切刀：

| 阶段 | 核心交付目标（Definition of Done） | 严禁提前塞入的范围 |
| :--- | :--- | :--- |
| **Phase 1：骨架与高吞吐 MVP（4~6 周）** | 1. Rust Core：OpenList API 驱动 + WebDAV 基础读 + SQLite 目录缓存 + 多线程分片下载（带断点续传）+ 本地流媒体预读代理；<br>2. Flutter 桌面（Windows）+ 手机（Android）两壳跑通目录浏览、图片预览、`media_kit` 视频/音频播放与外部播放器唤起；<br>3. 跑通 GitHub Actions 自动产出 Windows + Android 包 | 暂不做 Android TV 壳、暂不做 EPUB、暂不做压缩包窥探、暂不做 SMB/S3 |
| **Phase 2：TV 壳与桌面手感精修（3~5 周）** | 1. 上线 **Android TV 精简媒体壳**（遥控器焦点栈 + 手机扫码配网 + 内存封顶）；<br>2. 桌面端补齐快捷键、框选、拖拽上传、系统托盘与传输管理抽屉；<br>3. 补齐 `pdfrx`（按需 Range 读 PDF）、文本/代码预览、外挂字幕自动挂载；<br>4. 开放 Linux AppImage & macOS 未签名 DMG 实验 CI | 暂不引入复杂刮削海报墙 |
| **Phase 3：极客护城河与生态扩展（持续迭代）** | 1. HTTP Range 在线窥探 ZIP/CBZ 压缩包与漫画阅读；<br>2. 轻量 EPUB 章节阅读；<br>3. Android TV `Media3` 可选播放后端；<br>4. 按社区反馈决定是否基于 `StorageProvider` 扩展 SMB/SFTP/S3 | 坚守红线：永不内置网盘直连 |
