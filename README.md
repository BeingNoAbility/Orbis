<div align="center">

<img src="assets/branding/orbis_logo.svg" alt="Orbis Logo" width="116" height="116" />

# Orbis

**一款颜值在线、开箱即用、播放顺滑的 OpenList / WebDAV 跨平台客户端**

支持 **Windows · macOS · Linux · Android 手机 · iOS · Android TV**

[![GitHub Releases](https://img.shields.io/github/v/release/BeingNoAbility/Orbis?style=flat-square&color=137CF5&label=下载最新版)](https://github.com/BeingNoAbility/Orbis/releases)
[![License: GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-0EA5E9?style=flat-square)](LICENSE)

</div>

---

## 为什么做 Orbis？

市面上很多网盘或 WebDAV 客户端要么界面简陋、要么把电脑界面硬塞进手机和电视里，看个 4K 视频动不动卡顿、字幕乱码，或者点开个 PDF 还要先完整下载。

**Orbis** 的目标很简单：把你的 **OpenList** 和 **WebDAV** 网盘变成一个真正好用的跨平台影音与文件中心——**电脑上像原生资源管理器，手机上顺手不拥挤，电视上拿起遥控器两步就能看片。**

---

## 界面预览

### 桌面端（Windows / macOS / Linux）

支持浅色 / 深色模式自动跟随系统、多标签页浏览、海报网格与详情栏、右键快捷菜单、全局快捷键自定义，以及清爽折叠的分组设置页。

| 浅色模式 | 深色模式 |
| :---: | :---: |
| <img src="docs/screenshots/desktop_browser_light.png" alt="桌面端浅色模式" width="100%" /> | <img src="docs/screenshots/desktop_browser_dark.png" alt="桌面端深色模式" width="100%" /> |

<p align="center">
  <img src="docs/screenshots/desktop_settings.png" alt="桌面端折叠设置页" width="88%" />
</p>

### 移动端（Android / iOS）

专门为单手触控重新设计：顶部站点胶囊一键切换、边缘滑动逐级返回上级目录、底部四栏清晰明了、单行无折行的原生设置体验。

| 文件浏览与悬浮传输 | 单行原生设置页 |
| :---: | :---: |
| <img src="docs/screenshots/mobile_browser.png" alt="移动端文件浏览" width="320" /> | <img src="docs/screenshots/mobile_settings.png" alt="移动端设置页" width="320" /> |

### 客厅大屏端（Android TV）

独立优化的 10-foot 客厅观影界面：顶部焦点影院横幅、遥控器方向键流畅操控、手机局域网扫码一键添加站点，以及大字号双栏遥控器设置页。

| 客厅影院大屏浏览 | 双栏遥控器设置页 |
| :---: | :---: |
| <img src="docs/screenshots/tv_cinema.png" alt="Android TV 客厅影院" width="100%" /> | <img src="docs/screenshots/tv_settings.png" alt="Android TV 双栏设置" width="100%" /> |

---

## 核心功能亮点

- **直连 OpenList 与 WebDAV**：支持多站点管理、加密文件夹密码记忆、自签名 HTTPS 证书（家用 NAS / 内网反代直接连），账号密码安全保存在系统钥匙串中，启动自动回到上次使用的站点。
- **内置流畅播放器**：
  - 支持直接串流播放网盘里的 4K / HDR / 高码率影片，拖动进度条响应迅速；
  - 自动匹配同目录下的外挂字幕（SRT / ASS 等），内置中文编码自动识别与防乱码兜底字体；
  - 遇到设备不支持的杜比 TrueHD 音轨时自动切换备用音轨，不再直接报错中断；
  - Android 手机与电视支持按需切换硬解内核，兼顾画质与兼容性。
- **常见文件点开即看**：
  - **图片**：高清画廊连看，支持双指缩放与同目录滑动切换；
  - **PDF**：应用内直接翻页阅读与缩放，不用再跳转第三方软件；
  - **文本与代码**：直接查看，自动识别二进制文件避免满屏乱码；
  - **ZIP / CBZ 压缩包**：不用完整下载就能在线浏览目录、按需解压或漫画模式翻页阅读。
- **三端独立设计，各自顺手**：
  - 桌面端保留多标签页、右键菜单、快捷键、窗口最小化到托盘；
  - 手机端隐藏桌面专属选项，支持长按多选批量下载/删除、边缘滑动返回上一级目录；
  - 电视端专心看片，支持手机扫码推送站点配置，告别遥控器输入长网址。
- **稳定的后台传输**：支持多线程下载、断点续传、暂停/继续与全局限速，按文件名自然数字与中文拼音自动排序。

---

## 下载与安装

前往 [GitHub Releases](https://github.com/BeingNoAbility/Orbis/releases) 下载对应设备的安装包：

| 平台 | 推荐安装包 | 说明 |
| :--- | :--- | :--- |
| **Windows** | `orbis-windows-x64.zip` | 解压后双击 `orbis.exe` 即可运行 |
| **macOS** | `orbis-macos-unsigned.zip` | 社区构建未签名版，解压拖入「应用程序」后如遇系统拦截请执行 `xattr -cr /Applications/orbis.app` |
| **Linux** | `orbis-linux-x64.tar.gz` / `.AppImage` | 基于 Ubuntu 22.04 构建，解压运行 `orbis` 或直接赋予 AppImage 可执行权限 |
| **Android 手机 / 平板** | `orbis-android-arm64.apk` / `armv7.apk` | 手机与平板专用触控版本（主流设备选 `arm64`） |
| **Android TV / 电视盒子** | `orbis-android-tv-arm64.apk` / `armv7.apk` | 电视专用安装包，启动直接进入遥控器大屏模式（32 位老电视/雷鸟 MTK 等请选 `armv7`） |

---

## 常见问题

- **第一次打开怎么添加站点？**
  - **电脑端**：点击左下角「+ 添加站点」，选择 OpenList 或 WebDAV，填入地址和账号密码即可。
  - **手机端**：首次打开首页会直接显示引导卡片，点击「+ 添加第一个站点」，之后也可随时点左上角站点胶囊切换或新增。
  - **电视端**：用遥控器点右上角「扫码配对」，手机连同一 Wi-Fi 扫码输入屏幕上的一次性 6 位配对码即可把站点一键发给电视。
- **连接家里 NAS 的自签名 HTTPS 提示证书错误？**
  - 在添加或编辑站点时，打开「允许自签名 HTTPS 证书」开关即可正常浏览与播放。
- **中文外挂字幕出现乱码怎么办？**
  - Orbis 默认已开启 `UTF-8 / GBK / Big5` 自动识别与中文字体兜底；如遇特殊字幕，可在「设置 → 字幕」里切换编码或字体。

---

## 开源协议

本项目基于 [GNU General Public License v3.0 (GPL-3.0)](LICENSE) 开源。欢迎在 [Issues](https://github.com/BeingNoAbility/Orbis/issues) 反馈实机体验问题与改进建议。
