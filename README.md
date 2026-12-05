<p align="center">
  <img src="assets/branding/orbis_logo.svg" width="128" height="128" alt="Orbis Logo" />
</p>

<h1 align="center">Orbis</h1>

<p align="center">
  <strong>轻量、高性能、全平台现代磨砂风 OpenList / WebDAV / SMB 客户端</strong><br />
  Flutter + Rust（<code>flutter_rust_bridge</code>） · 支持 Windows / Linux / macOS / Android / Android TV · GPL-3.0
</p>

---

## 核心亮点

- **Rust 底层引擎，直击网盘与局域网痛点**：原生支持 **OpenList**（单飞 JWT 自动续期）、**WebDAV** 与纯 Rust **SMB 3.1.1（实验性）**；内置本地回环滑窗预读代理（桌面 32 MiB / TV 16 MiB 内存封顶、保留 302 鉴权头、403 自动刷新直链），4K 原盘拖进度秒开不卡顿。
- **并发分片传输引擎**：多连接 HTTP Range 并发下载，支持 AIMD 429 智能退避、ETag 断点续传、全局限速与零拷贝流式上传。
- **真·资源管理器自然拼音排序**：内置工业级 `ICU4X` 排序引擎，中文自动按拼音/笔画 + 自然数字排序（`第2集 < 第10集`），告别乱序目录。
- **2B 现代磨砂桌面/移动端 + 独立 60fps 影院 TV 端**：
  - 桌面端支持多标签页（`Ctrl+T` / `Ctrl+W`）、鼠标侧键前进后退、缩略图网格实时图片预览（带开关与 LRU 缓存）、目录/站点/空白处右键菜单、关闭到任务栏托盘、自定义快捷键与 DPI 字体缩放。
  - 移动端采用 4 栏精装磨砂布局（文件 / 收藏与历史 / 传输 / 设置），支持双列封面网格、长按多选与离线/本地收藏。
  - Android TV 端保持独立零模糊暗夜影院海报墙与焦点记忆，支持局域网扫码配对站点。
- **轻量本地目录封面（零刮削）**：自动识别目录下的 `folder.jpg` / `poster.jpg` / `cover.png` 等常见海报图作为封面，低内存限宽解码，不依赖外部刮削源。
- **Orbis 影院播放器与多格式预览**：基于 `libmpv`（TV 端可选 Media3 硬解回退），自动隐藏磨砂控件、双击暂停/播放、全屏切换、**同目录外挂字幕自动挂载 + GB18030/UTF-8 防乱码编码识别 + TV 端自定义 CJK 字体加载**、多音轨/倍速/自动连播；内置同目录滑动图库与免整包下载的 HTTP Range ZIP/CBZ 漫画阅读器。

## 界面预览

| 桌面端（现代磨砂风） | 影院播放器 |
| :---: | :---: |
| ![Desktop](docs/screenshots/01_desktop_browser_light.png) | ![Player](docs/screenshots/09_media_player_page.png) |

| 移动端（4 栏磨砂风） | Android TV（10-Foot 影院海报墙） |
| :---: | :---: |
| ![Mobile](docs/screenshots/04_mobile_browser.png) | ![TV](docs/screenshots/06_tv_shell_grid.png) |

## 本地开发与测试

```bash
# 1. Rust 核心检测与测试
cd rust
cargo fmt --check && cargo clippy --all-targets -- -D warnings && cargo test

# 2. Flutter 前端检测与测试
cd ..
flutter pub get
dart format --output=none --set-exit-if-changed lib test
flutter analyze && flutter test

# 3. 运行目标平台
flutter run -d windows   # 或 linux / macos / android
```

## 开源协议

基于 [GNU General Public License v3.0](LICENSE) 开源。
