# Orbis Privacy Policy / 隐私政策

**Last Updated / 最后更新日期**: 2026-12-25

---

## 中文（简体）

Orbis 是一款开源、本地优先（local-first）的跨平台 OpenList / WebDAV 与本机文件管理及影音客户端。我们尊重并保护你的隐私。

### 1. 我们不收集任何个人数据
- Orbis **不包含**任何第三方统计 SDK、广告 SDK、崩溃遥测上报或用户行为追踪服务。
- 开发者**不会**收集、存储、出售或向任何第三方共享你的个人信息、文件列表、媒体内容或服务器凭据。

### 2. 数据仅保留在你的设备本地
- 你添加的 OpenList / WebDAV 站点配置、目录浏览缓存、收藏夹、播放进度与本地设置仅保存在你自己的设备上。
- 站点密码、令牌与两步验证密钥均通过操作系统安全存储机制加密保存（Android 使用 Android Keystore，桌面端使用系统钥匙串 / Secret Service）。
- 你可以在应用「设置」中随时清除历史记录、缩略图/媒体缓存，或在「站点管理」中删除任意站点配置；卸载应用将移除所有应用私有数据。

### 3. 网络通信
- Orbis 仅在你主动操作时，直接连接你自行配置的 OpenList 服务器、WebDAV 服务器或同一局域网内由你发起扫码配对的设备。
- 应用不会在后台连接开发者的任何中心化服务器。

### 4. Android 权限说明
- **所有文件访问权限（`MANAGE_EXTERNAL_STORAGE` / 存储权限）**：Orbis 的核心功能是本地与云端统一文件管理器，用于浏览本机任意目录、执行复制/移动/重命名/删除以及在本地存储与云端站点之间上传/下载文件与文件夹。
- **前台服务（`FOREGROUND_SERVICE_DATA_SYNC`）与通知（`POST_NOTIFICATIONS`）**：仅在进行文件上传或下载时显示实时传输进度通知，防止系统在锁屏或切到后台时中断传输任务；传输完成后立即结束服务并移除通知。
- **网络权限（`INTERNET`）与唤醒锁（`WAKE_LOCK`）**：用于连接你配置的远程或局域网存储站点，并在视频播放或传输期间保持正常连接与屏幕常亮。

### 5. 开源与联系我们
- Orbis 基于 [GNU General Public License v3.0 (GPL-3.0)](LICENSE) 开源，全部源代码公开可审计：https://github.com/BeingNoAbility/Orbis
- 如对本隐私政策有任何疑问，请通过 GitHub Issues 联系我们：https://github.com/BeingNoAbility/Orbis/issues

---

## English

Orbis is an open-source, local-first cross-platform OpenList, WebDAV, and local file manager & media client. We respect and protect your privacy.

### 1. Zero Data Collection
- Orbis **does not include** any analytics SDKs, advertising SDKs, telemetry, crash-reporting trackers, or third-party tracking services.
- The developer **never** collects, stores, sells, or shares your personal information, file listings, media files, or server credentials.

### 2. Local-Only Data Storage
- Your configured OpenList / WebDAV sites, directory caches, favorites, playback progress, and app preferences are stored strictly on your own device.
- Passwords, tokens, and 2FA secrets are stored encrypted using your operating system's secure credential vault (Android Keystore on Android; OS keychain / Secret Service on Desktop).
- You can clear browsing history, caches, or site configurations at any time inside **Settings**; uninstalling the app removes all private app data.

### 3. Network Communication
- Orbis communicates exclusively with the OpenList servers, WebDAV servers, or local-network devices (during user-initiated TV QR pairing) that you explicitly configure.
- Orbis never contacts any developer-operated backend server.

### 4. Android Permissions Explained
- **All Files Access (`MANAGE_EXTERNAL_STORAGE` / Storage)**: Required for Orbis's core functionality as a unified local and cloud file manager—allowing you to browse local folders, perform copy/move/rename/delete operations, and transfer files or entire folders between local storage and remote servers.
- **Foreground Service (`FOREGROUND_SERVICE_DATA_SYNC`) & Notifications (`POST_NOTIFICATIONS`)**: Used solely while active uploads or downloads are running to display progress and prevent the OS from interrupting background transfers; stopped automatically as soon as transfers finish.
- **Network (`INTERNET`) & Wake Lock (`WAKE_LOCK`)**: Used to connect to your configured servers and keep playback or active transfers uninterrupted.

### 5. Open Source & Contact
- Orbis is licensed under the [GNU General Public License v3.0 (GPL-3.0)](LICENSE). Full source code is publicly auditable at https://github.com/BeingNoAbility/Orbis.
- For privacy inquiries, please open an issue at https://github.com/BeingNoAbility/Orbis/issues.
