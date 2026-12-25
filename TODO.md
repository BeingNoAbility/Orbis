# Orbis TODO & Roadmap

本文档用于追踪 Orbis 的核心迭代交付、后续可选演进项、长期维护观察清单以及明确不纳入的范围红线。

---

## `v3.1.0` — 桌面效率跃升与跨端高频痛点闭环

### 架构减法（按需收敛，零漂移）

- [x] **桌面双栏架构统一**：保持 `browserProvider` / `activeServerIdProvider` 向后兼容，抽取共享 `DirectoryPaneController` + `DesktopFileViewport`，消除主副栏平行演化漂移。
- [x] **冲突编排瘦身**：收敛 `promptUpload` 与批量传输中的重复冲突循环（必要时仅泛化 `probe_transfer_conflicts` 单一接口）。

### 文件管理器主业

- [x] **桌面端应用内原生拖拽交互**：纯 Flutter 支持列表项拖进子目录、面包屑与双栏分屏间拖拽传输。
- [x] **可配置「默认下载目录」（桌面 + 手机）**：支持「每次询问」与「一键保存至默认目录」切换，减少桌面批量/单文件下载弹窗与解除移动端硬编码下载目录限制。
- [x] **桌面端 PDF 初始缩放比例优化**：宽屏桌面打开 PDF 时按文档纵横比采用更舒适的整页/适中阅读倍率，并补齐 macOS `Cmd` 快捷键与 `PageUp`/`PageDown` 翻页。

### 多端体验与外部联动

- [x] **Android 记住默认外部播放器**：补齐 `AndroidManifest.xml` `<queries>`，支持按音视频类型记住常用外部播放器（含 VLC `VideoPlayerActivity` / MX Player / mpvKt / Nova 显式适配），包卸载时自动回退系统 Chooser 并清空失效配置，同步接入手机与 TV 设置页。
- [x] **移动端海报网格单点更多入口（`⋮`）**：在手机海报网格卡片提供显式「更多（`⋮`）」操作按钮（多选态自动隐藏），降低长按发现门槛。

### 桌面键盘流与无障碍（WCAG 2.1 AA 聚焦落地）

- [x] **`OrbisFrostedMenu` 完整键盘支持**：补齐 `FocusScope` 初始聚焦、上下方向键遍历、`Esc` 关闭以及 `checked` / `selected` 读屏语义。
- [x] **桌面键盘导航与剩余细节对比度**：为桌面文件列表补充 `↑/↓`、`Shift+↑/↓`、`Enter`、`Shift+F10` 上下文菜单与侧边栏站点键盘菜单入口；校准 `ThemeData.focusColor`、EPUB Sepia 主题与 `PlayerTopChip(accent: true)` 对比度。
- [x] **移动端次级触控热区 ≥ 48×48dp**：提升移动端与触控平板的次级操作区（紧凑播放胶囊、面包屑芯片）至 48dp 标准（**仅限移动端/触控端，不强加于桌面紧凑控件**）。
- [x] **真实组件级无障碍回归测试（`1.5×` 字体缩放 + 移动端 48dp）**：将 `test/accessibility_wcag_test.dart` 中的假 `TransfersPanel` 容器替换为真实组件挂载，覆盖核心页面在 `1.5×` 字体缩放与移动端触控热区下的防回归校验。

---

## `v3.2.0` — 零豁免严格度重构、系统深度集成与客厅视觉升级

### 架构与工程严格度（一次性零豁免闭环）

- [x] **全仓零豁免质量护栏与统一 CI/Release 门禁**：落地 26 条 Dart/Kotlin 架构与安全护栏（`OG-01..OG-18`、`OG-K1..K6`，零 allowlist / 零 `// ignore:`）、Rust `unsafe_code = "deny"` / `cargo deny` / `cargo machete` / `gitleaks`、6 任务统一阻塞 CI + Release 校验流、Android 16 KB ELF 页对齐与 `play`/`github` 签名密钥隔离，以及 **45/45** 精选 Rust + Dart 沙箱变异测试门禁。

### 桌面端与本地优先体验

- [x] **桌面端 2D 网格方向键导航**：抽取 `DesktopViewportNav` 纯函数步进模型，补齐网格视图 `←/→/↑/↓`、`Home`/`End`、`Shift+方向键` 区间多选及末行不规则列边界收敛。
- [x] **桌面端本地存储 OS 回收站 / 废纸篓保护**：拒绝已停止维护的第三方 Rust crate，采用零依赖三端原生实现（Windows `IFileOperation` + `FOFX_RECYCLEONDELETE`、macOS `FileManager.trashItem`、Linux GIO `g_file_trash`）；不支持回收站的卷严格失败关闭并弹出显式确认（绝不静默永久删除），保留 `Shift+Delete` 永久删除路径并正确失效撤销栈。
- [x] **桌面端 OS 外部文件/文件夹拖入**：接入 Windows `OleInitialize` + COM `IDropTarget`、macOS `NSDraggingDestination` 与 Linux GTK3 `text/uri-list`（X11/Wayland），支持双栏分屏实时悬停目标高亮、严格仅接受 `file://` 本地 URI、同时支持远端流式上传与本地存储复制/移动并复用 `BatchConflictResolver`。
- [x] **桌面端本地优先快捷入口**：在桌面引导页增加「直接使用本地文件」一键入口，零服务器配置即可直达本地磁盘。

### 移动端与客厅 TV 体验

- [x] **Android 系统分享直传（`ACTION_SEND` / `ACTION_SEND_MULTIPLE`）**：独立 `InboundShareBridge.kt` 支持冷启动（等待 Keystore/站点恢复后消费）与热启动 `onNewIntent` 队列、Android TV 自动跳过、`SafUploadStager` 防应用私有目录/`FileProvider` 自窃取校验，并在取消或完成后可靠清理暂存文件。
- [x] **Android TV「继续观看」海报封面与渐隐升级**：SQLite `v5 -> v6` 为 `playback_progress` / `local_playback_progress` 增加持久化 `cover_path`（含目录重命名/移动子树同步与严禁落库短期签名 `thumb_url`/代理地址），配合 `<= 20 MiB` 端侧 LRU 海报缓存与 `TvPalette` 右侧渐隐遮罩。
- [x] **分发渠道双门禁手动「检查更新」（GitHub Releases）**：为桌面端与 Android `github` 侧载渠道提供零遥测手动版本检测并外跳官方 Release 页（绝不内嵌下载/安装 APK）；`play` 渠道通过 `BuildConfig.ALLOW_MANUAL_UPDATE_CHECK = false` 与 `--dart-define=ORBIS_FLAVOR=play` 双门禁彻底裁剪并由静态契约测试锁定。

---

## `v3.3.0+` — 可选演进项（Tier-2 Backlog，按需排期）

- [ ] **移动端 SAF 递归文件夹上传**：从 `ACTION_SEND` 独立拆分，为手机端补齐 `ACTION_OPEN_DOCUMENT_TREE` 递归目录选择与流式上传。
- [ ] **桌面端本地目录实时文件监听**：评估接入 `notify` 轻量监听本地目录变更，减少手动刷新。
- [ ] **桌面端声明式自定义外部操作**：支持用户以声明式配置绑定自定义外部打开/脚本命令（保持零动态插件运行时边界）。
- [ ] **桌面端本地文件拖出、OS 文件剪贴板与本地 ZIP 打包**：仅面向本地存储路径按需补齐系统级文件交互便利性。
- [ ] **存储后端编译期静态 Trait 卫生**：保持 `StorageProvider` 清晰静态边界，仅在出现高置信刚需且跨端维护成本可控时再评估编译期 SMB/SFTP 扩展。

---

## 长期维护观察清单（Maintenance Watchlist）

- **上游 `media_kit` / `libmpv` 零 Fork 跟进**：不自编译或维护 Fork，待上游 `media_kit` / `media_kit_libs_*` 正式发布 Windows D3D11 共享纹理 + mpv 0.42 及 macOS 新版 `libmpv` 后直接通过依赖升级同步。
- **Linux Release 维持 `ubuntu-22.04`（`glibc 2.35` 兼容底线）**：暂不贸然升至 `ubuntu-24.04`，持续保留构建产物 GLIBC 符号版本检查护栏，确保 AppImage / tar.gz 兼容主流 LTS 桌面发行版。
- **Google Play 渠道 `MANAGE_EXTERNAL_STORAGE` 政策审计**：持续跟踪 Play Console 对全盘文件访问权限的审核口径与声明边界，确保 `play` 渠道合规可控。

---

## 明确不纳入（克制红线）

- **不做 RAR / CBR 在线预览与远程 Solid 7z 流式解压**：避免引入 C/NDK 跨端打包体积负担，且固实压缩违背 Orbis「HTTP Range 零下载随机直读」架构（容易导致列出目录却被迫整包下载的负体验）。
- **不做手机横屏 `NavigationRail` 切换**：手机横屏核心场景为全屏播放（无底栏），主壳横屏浏览频率极低且会大幅增加多页联动复杂度。
- **不对桌面鼠标场景强行套用 48×48dp 触控热区或全局 `2.0×` 极端缩放**：保持桌面文件管理器信息密度；`2.0×` 弹性高度仅在重构对应组件时按需以 `minHeight` 渐进改善，不单立防御布局专项。
- **不做第三方动态运行时插件平台/SDK，也不追逐 FUSE / WinFsp 虚拟盘挂载与系统 Shell 扩展对等**：坚持轻量模块化单体与跨端零维护债架构，拒绝为极低频扩展引入安全沙箱、ABI 漂移及各 OS 内核/外壳层长期运维泥潭。
