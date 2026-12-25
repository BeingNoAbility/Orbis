<div align="center">

<img src="assets/branding/orbis_logo.svg" alt="Orbis Logo" width="116" height="116" />

# Orbis

**现代、高速、三端原生手感的 OpenList / WebDAV 跨平台文件与影音客户端**

支持 **Windows · macOS · Linux · Android 手机 / 平板 · iOS · Android TV**

**简体中文** | [English](README_EN.md)

[![GitHub Releases](https://img.shields.io/github/v/release/BeingNoAbility/Orbis?style=flat-square&color=137CF5&label=下载最新版)](https://github.com/BeingNoAbility/Orbis/releases)
[![License: GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-0EA5E9?style=flat-square)](LICENSE)
[![爱发电赞助](https://img.shields.io/badge/赞助支持-爱发电-946CE6?style=flat-square)](https://afdian.com/a/BeingNoAbility)
[![Ko-fi 赞助](https://img.shields.io/badge/赞助支持-Ko--fi-FF5E5B?style=flat-square&logo=ko-fi&logoColor=white)](https://ko-fi.com/beingnoability)

</div>

---

## 为什么选择 Orbis？

Orbis 将 **OpenList**、**WebDAV** 与 **本机存储** 整合为统一的高性能文件与影音中心。与把桌面界面硬塞进小屏或电视的做法不同，Orbis 为桌面端、移动端与客厅大屏分别设计了独立的交互骨架：

- **电脑上**：原生资源管理器体验——多标签页、双栏分屏、快捷筛选与全局搜索、右键菜单、快捷键自定义与系统托盘常驻。
- **手机与平板上**：单手顺手、排版舒展——顶部站点胶囊秒切、边缘滑动逐级返回、批量管理与文件夹递归下载，大屏平板自动展开宽屏布局。
- **客厅电视上**：10-foot 遥控器大屏影院——6 列海报墙、继续观看实时续播、手机局域网扫码一键推送站点配置，拿起遥控器两步即看。

---

## 界面预览

### 桌面端（Windows / macOS / Linux）

支持浅色 / 深色模式跟随系统、多标签页与双栏分屏、列表/网格切换、本机存储直连、本机网盘聚合服务以及清爽折叠的分组设置页。

| 浅色模式 | 深色模式 |
| :---: | :---: |
| <img src="docs/screenshots/desktop_browser_light.png" alt="桌面端浅色模式" width="100%" /> | <img src="docs/screenshots/desktop_browser_dark.png" alt="桌面端深色模式" width="100%" /> |

<p align="center">
  <img src="docs/screenshots/desktop_settings.png" alt="桌面端折叠设置页" width="88%" />
</p>

### 移动端（Android / iOS）

顶部站点胶囊一键切换、边缘滑动返回上级、底部四栏直达文件/传输/收藏与设置、支持批量操作与单行清晰的原生设置体验。

| 文件浏览与悬浮传输 | 原生分组设置页 |
| :---: | :---: |
| <img src="docs/screenshots/mobile_browser.png" alt="移动端文件浏览" width="320" /> | <img src="docs/screenshots/mobile_settings.png" alt="移动端设置页" width="320" /> |

### 客厅大屏端（Android TV）

专为电视遥控器打造的暗影院界面：焦点海报横幅、自然排序与字母索引、局域网扫码配对、以及高对比度双栏遥控器设置页。

| 客厅影院大屏浏览 | 双栏遥控器设置页 |
| :---: | :---: |
| <img src="docs/screenshots/tv_cinema.png" alt="Android TV 客厅影院" width="100%" /> | <img src="docs/screenshots/tv_settings.png" alt="Android TV 双栏设置" width="100%" /> |

---

## 核心特性

### 统一文件管理与 Rust 高速内核
- **多源存储聚合**：原生支持 **OpenList** 与 **WebDAV**，同时内置本机存储浏览；桌面端支持一键部署与托管 **本机网盘聚合服务（Local OpenList Sidecar）**，并可开放局域网供手机与电视直接连接。
- **桌面生产力工具**：多标签页（根目录自动标注站点名）、双栏分屏（支持分页加载、排序与跨站/本地↔云端一键复制移动）、直接上传文件或整个文件夹、四向剪贴板（`Ctrl+C / X / V`）、排序偏好持久化与自定义全局快捷键。
- **可靠的后台传输引擎**：由 Rust 驱动多线程下载/上传/跨站中继、断点续传、文件夹递归下载、暂停恢复、全局限速与 OpenList 云端离线下载任务管理；Android 端配备前台服务保障锁屏不断流。
- **自然排序与安全托管**：支持数字自然排序与中文拼音排序；支持加密文件夹密码记忆与自签名 HTTPS 证书（家用 NAS / 内网反代直连）；所有站点凭据由系统钥匙串安全托管。

### 全格式在线预览与影院级内置播放
- **常见文件免下载直看**：
  - **图片**：高清画廊连看，双指缩放与同目录滑动切换；
  - **PDF**：内置直接翻页阅读与缩放；
  - **文本与代码**：即时渲染并自动识别二进制文件避免乱码；
  - **ZIP / CBZ 压缩包**：基于 HTTP Range 免完整下载在线浏览目录、按需解压或漫画模式阅读。
- **原生高性能视频播放**：
  - **Android 手机 / 平板 / TV**：采用 **AndroidX Media3 + NextLib** 统一原生引擎，硬件直出 4K HDR10、原生解码 TrueHD / DTS / EAC3 等高规格音轨、内置 `libass` 渲染内封/外挂 `.ass` 特效字幕与实时时间偏移、原生支持 Matroska zlib 压缩字幕及外挂蓝光 `.sup`（HDMV PGS）流式按需加载与秒级跳转。
  - **Windows / macOS / Linux / iOS**：采用 **`libmpv`（`media_kit`）** 内核，支持硬解策略、画质缩放与去色带、HDR 色调映射、音频直通/夜间模式与自定义 mpv 参数。
- **优雅异常检测与外部播放器联动**：
  - 自动检测不支持的封装或静默音视频编码异常，一键引导交由设备外部播放器（Kodi / Nova / MX Player / mpv / VLC / IINA / PotPlayer 等）播放，并自动附带同目录伴随字幕与当前起播进度；
  - Android 端支持**可选外部播放器进度回传**（兼容 MX / Nova / mpvKt / VLC / JustPlayer），退出外部播放器后自动同步续播进度与「继续观看」。

### 无障碍与多端体验细节
- 全端使用系统原生字体渲染，支持字体缩放与浅/深色高对比度调校；
- 支持桌面端键盘快捷操作、Android TV 确定性遥控器焦点管理、读屏语义标签与实时状态播报（更多无障碍与功能演进见 [TODO.md](TODO.md)）。

---

## 下载与安装

前往 [GitHub Releases](https://github.com/BeingNoAbility/Orbis/releases) 下载对应平台的安装包：

| 平台 | 推荐安装包 | 说明 |
| :--- | :--- | :--- |
| **Windows** | `orbis-windows-x64.zip` | 解压后运行 `orbis.exe` 即可使用 |
| **macOS** | `orbis-macos-unsigned.zip` | 未签名社区构建，拖入「应用程序」后如遇系统拦截请执行 `xattr -cr /Applications/orbis.app` |
| **Linux** | `orbis-linux-x64.tar.gz` / `.AppImage` | 基于 Ubuntu 22.04 构建，解压运行 `orbis` 或赋予 AppImage 可执行权限 |
| **Android 手机 / 平板** | `orbis-android-arm64.apk` / `armv7.apk` | 触控自适应版本（主流设备选 `arm64`，32 位旧设备选 `armv7`） |
| **Android TV / 电视盒子** | `orbis-android-tv-arm64.apk` / `armv7.apk` | 电视专用版本，启动直入遥控器大屏界面（32 位老电视/电视盒请选 `armv7`） |

---

## 常见问题

- **首次使用如何添加站点？**
  - **桌面端**：点击左下角「+ 添加站点」，选择 OpenList 或 WebDAV 并填入地址与账号密码，或直接一键启动「本机网盘聚合服务」。
  - **移动端**：首页引导页点击「+ 添加站点」，之后可随时点击左上角站点胶囊切换或新增。
  - **电视端**：使用遥控器选择右上角「扫码配对」，手机连同一局域网扫码输入 6 位配对码即可把站点一键推送到电视。
- **家用 NAS 使用自签名 HTTPS 证书连不上？**
  - 在站点表单中开启「允许自签名 HTTPS 证书」即可正常连接。
- **遇到冷门古董格式（如 `.rmvb` / `.wmv`）或想用外部播放器观看？**
  - 内置播放器遇到不受支持的格式或编码异常时会自动提示一键跳转外部播放器；也可随时点击右上角外部打开按钮，自动传递直链、外挂字幕与当前进度。Android 端可在「设置 → 播放」中自由开关「外部播放器进度回传」。
- **如何了解技术架构或参与贡献？**
  - 请参阅现行架构与开发指南 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) 与后续规划清单 [TODO.md](TODO.md)。

---

## 支持与赞助

如果 Orbis 对你的日常文件管理或影音体验有帮助，欢迎点亮一个 Star，或在 [爱发电 (Afdian)](https://afdian.com/a/BeingNoAbility) / [Ko-fi](https://ko-fi.com/beingnoability) 赞助支持项目的持续维护与多端打磨。

## 隐私与开源协议

Orbis 零遥测、零广告追踪，所有站点凭据均加密保存在设备本地；详情请阅读 [隐私政策 (PRIVACY.md)](PRIVACY.md)。

本项目基于 [GNU General Public License v3.0 (GPL-3.0)](LICENSE) 开源。欢迎通过 [Issues](https://github.com/BeingNoAbility/Orbis/issues) 提交使用反馈与建议。
