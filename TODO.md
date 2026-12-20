# Orbis TODO & Roadmap

本文档用于追踪 Orbis 在 `v3.0.4` 稳固基线之后计划推进的迭代项与明确不纳入的范围红线。

---

## `v3.1.0` — 桌面效率跃升与跨端高频痛点闭环

### 架构减法（按需收敛，零漂移）

- [x] **桌面双栏架构统一**：保持 `browserProvider` / `activeServerIdProvider` 向后兼容，抽取共享 `DirectoryPaneController` + `DesktopFileViewport`，消除主副栏平行演化漂移。
- [x] **冲突编排瘦身**：收敛 `promptUpload` 与批量传输中的重复冲突循环（必要时仅泛化 `probe_transfer_conflicts` 单一接口）。

### 文件管理器主业

- [x] **桌面端应用内原生拖拽交互**：纯 Flutter 支持列表项拖进子目录、面包屑与双栏分屏间拖拽传输（OS 外部拖入排入 `v3.2.0`）。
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

## `v3.2.0` — 系统深度集成与客厅视觉升级

- [ ] **桌面端 OS 外部文件/文件夹拖入上传**：引入系统拖入能力并专项实测 Windows UIPI、Linux Wayland / AppImage 与 macOS 行为。
- [ ] **Android 系统分享直传（`ACTION_SEND` / `ACTION_SEND_MULTIPLE`）与移动端文件夹上传**：支持从其他 App 直接分享文件上传至 Orbis，并补齐移动端递归文件夹上传。
- [ ] **Android TV「继续观看」卡片视觉升级**：在播放进度落库时记录 `cover_path` / `thumb_url`（避免冷启动目录探测风暴），补齐海报缩略图与右侧渐隐遮罩。
- [ ] **零遥测手动「检查更新」（GitHub Releases）与桌面 2D 网格方向键导航**：为侧载手机、TV 与桌面用户提供手动版本检测闭环，并补齐网格视图键盘方向导航。
- [ ] **桌面端跟进上游新版 `libmpv`（零维护成本升级）**：暂不自编译或 Fork `media_kit`，持续关注上游 `media_kit` / `media_kit_libs_*` 发版（如 Windows 迁至原生共享 D3D11 纹理 + mpv 0.42 的 PR #1481，以及 macOS `libmpv-darwin-build` 升级），待上游正式发布后通过依赖升级直接同步；同步择机将 Linux Release 构建机从 `ubuntu-22.04`（`libmpv.so.1` / mpv 0.34.1）升至 `ubuntu-24.04`（`libmpv.so.2` / mpv 0.37+）。

---

## 明确不纳入（克制红线）

- **不做 RAR / CBR 在线预览与远程 Solid 7z 流式解压**：避免引入 C/NDK 跨端打包体积负担，且固实压缩违背 Orbis「HTTP Range 零下载随机直读」架构（容易导致列出目录却被迫整包下载的负体验）。
- **不做手机横屏 `NavigationRail` 切换**：手机横屏核心场景为全屏播放（无底栏），主壳横屏浏览频率极低且会大幅增加多页联动复杂度。
- **不对桌面鼠标场景强行套用 48×48dp 触控热区或全局 `2.0×` 极端缩放**：保持桌面文件管理器信息密度；`2.0×` 弹性高度仅在重构对应组件时按需以 `minHeight` 渐进改善，不单立防御布局专项。
