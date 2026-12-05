<p align="center">
  <img src="assets/branding/orbis_logo.svg" width="128" height="128" alt="Orbis Logo" />
</p>

<h1 align="center">Orbis</h1>

<p align="center">
  <strong>把你的网盘、NAS 和局域网电脑共享，变成随手可用的全平台影音文件库</strong>
</p>

<p align="center">
  <a href="https://github.com/BeingNoAbility/Orbis/releases"><img src="https://img.shields.io/github/v/release/BeingNoAbility/Orbis?style=flat-square&color=335CFF&label=%E6%9C%80%E6%96%B0%E7%89%88%E6%9C%AC" alt="Release" /></a>
  <img src="https://img.shields.io/badge/License-GPL--3.0-14B8A6?style=flat-square" alt="GPL-3.0" />
  <img src="https://img.shields.io/badge/%E6%94%AF%E6%8C%81%E5%B9%B3%E5%8F%B0-Windows%20%7C%20macOS%20%7C%20Linux%20%7C%20Android%20%7C%20TV-4F7DF3?style=flat-square" alt="Platforms" />
</p>

---

**Orbis** 是一款免费开源、无广告的跨平台网盘与私有云客户端。无论你的电影、照片、文档存在 **OpenList / AList**、**WebDAV** 还是家里的 **Windows / NAS 局域网共享（SMB）**，用这一个软件就能在电脑、手机和电视上流畅浏览、在线看片和高速下载。

### 为什么好用？

- **即点即播，不卡顿不折腾**
  - 内置高性能影院播放器，拖动进度条秒响应；自动记住看到哪里、自动连播下一集；
  - 自动挂载同目录下的中文字幕，自带中文防乱码识别，再也不用手动调编码；
  - 遇到设备不支持的音轨（如部分 4K 片源的 TrueHD）会自动切换兼容音轨继续播放，不黑屏不中断；
  - 也支持一键交给 PotPlayer、Infuse、MX Player 等你习惯的外部播放器打开。
- **不光能看片，常用文件直接预览**
  - **图片**：网格模式直接看缩略图（弱网可一键关闭省流量），点开支持左右切图与无级缩放；
  - **PDF 文档**：内置流畅阅读器，直接翻页缩放；
  - **压缩包 & 漫画**：支持 `ZIP` / `CBZ` / `TAR` / `TAR.GZ`，不用把整个大压缩包下完就能看目录、提单文件，图包支持漫画阅读模式；
  - **文本与代码**：直接打开阅读，自动防乱码。
- **电脑、手机、电视，三端各自独立设计**
  - **电脑端**：多标签页、路径栏一键跳转、右键快捷菜单、鼠标侧键前进后退、自定义快捷键、关闭窗口可收进托盘后台继续下载，Windows 标题栏自动融入深浅主题色；
  - **手机端**：单手顺手布局，边缘滑动返回逐级退回目录不误退，底部直观四栏导航与清晰设置项；
  - **电视端**：大屏海报墙、遥控器方向键流畅操控、支持手机扫码快速配置站点。
- **隐私与安全**
  - 纯本地运行，不收集任何数据；密码存入系统原生安全钥匙串；支持关闭或一键清空浏览与播放历史。

---

### 界面预览

<table>
  <tr>
    <td width="50%">
      <img src="docs/screenshots/01_desktop_browser_light.png" alt="桌面端主界面" />
      <p align="center"><sub>桌面端 · 多标签文件浏览与极简磨砂界面</sub></p>
    </td>
    <td width="50%">
      <img src="docs/screenshots/09_media_player_page.png" alt="影院播放器" />
      <p align="center"><sub>内置影院播放器 · 自动隐藏控件 / 字幕 / 音轨 / 选集 / 全屏</sub></p>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <img src="docs/screenshots/04_mobile_browser.png" alt="移动端主界面" />
      <p align="center"><sub>手机端 · 顶部站点胶囊 / 单手顺手布局 / 迷你传输条</sub></p>
    </td>
    <td width="50%">
      <img src="docs/screenshots/06_tv_shell_grid.png" alt="电视端海报墙" />
      <p align="center"><sub>Android TV · 客厅大屏海报墙与遥控器焦点导航</sub></p>
    </td>
  </tr>
</table>

---

### 下载与安装

前往 [**Releases 页面**](https://github.com/BeingNoAbility/Orbis/releases) 按设备选择对应安装包即可：

| 设备 | 推荐安装包 |
| :--- | :--- |
| **Windows 10 / 11（64 位）** | `orbis-windows-x64.zip`（解压即用） |
| **Android 手机 / 平板** | `orbis-android-arm64.apk`（主流新机）或 `orbis-android-universal.apk`（通用版） |
| **Android TV / 电视盒子 / 投影仪** | `orbis-android-tv-arm64.apk`（直入客厅大屏模式） |
| **macOS** | `orbis-macos-universal.zip` |
| **Linux（x64）** | `orbis-linux-x64.AppImage` 或 `orbis-linux-x64.tar.gz` |

---

### 开源协议与开发

Orbis 基于 **GPL-3.0** 协议开源，欢迎提交 Issue 与 Pull Request。

```bash
# 本地开发构建（需安装 Flutter 与 Rust）
flutter pub get
flutter test
cd rust && cargo test
```
