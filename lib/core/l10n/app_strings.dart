/// Supported resolved UI display languages.
enum AppLanguage {
  /// English.
  en,

  /// Simplified Chinese.
  zh,
}

/// Complete, idiomatic bilingual string bundle for Orbis.
///
/// Rules:
/// - In Chinese mode, no redundant English annotations (only genuine technical
///   terms like OpenList, WebDAV, SMB, ICU4X, libmpv, Media3, HW/SW).
/// - In English mode, no leftover Chinese characters.
class AppStrings {
  /// Creates a string bundle for [language].
  const AppStrings(this.language);

  /// Active resolved language.
  final AppLanguage language;

  /// True when rendering Simplified Chinese.
  bool get isZh => language == AppLanguage.zh;

  // -- Common & Navigation --
  String get files => isZh ? '文件' : 'Files';
  String get library => isZh ? '收藏与历史' : 'Library';
  String get transfers => isZh ? '传输' : 'Transfers';
  String get settings => isZh ? '设置' : 'Settings';
  String get home => isZh ? '根目录' : 'Home';
  String get root => isZh ? '根目录' : 'Root';
  String get ok => isZh ? '确定' : 'OK';
  String get cancel => isZh ? '取消' : 'Cancel';
  String get save => isZh ? '保存' : 'Save';
  String get delete => isZh ? '删除' : 'Delete';
  String get rename => isZh ? '重命名' : 'Rename';
  String get open => isZh ? '打开' : 'Open';
  String get preview => isZh ? '预览' : 'Preview';
  String get download => isZh ? '下载' : 'Download';
  String get inspect => isZh ? '详情' : 'Inspect';
  String get refresh => isZh ? '刷新' : 'Refresh';
  String get back => isZh ? '返回' : 'Back';
  String get forward => isZh ? '前进' : 'Forward';
  String get folder => isZh ? '文件夹' : 'Folder';
  String get emptyFolder => isZh ? '此文件夹为空' : 'This folder is empty';
  String get quickAccess => isZh ? '快捷访问' : 'Quick Access';

  // -- Sites --
  String get addSite => isZh ? '添加站点' : 'Add site';
  String get editSite => isZh ? '编辑站点' : 'Edit site';
  String get deleteSite => isZh ? '删除站点' : 'Delete site';
  String get sitesTooltip => isZh ? '切换站点' : 'Sites';
  String get displayName => isZh ? '显示名称' : 'Display name';
  String get baseUrl => isZh ? '服务器地址' : 'Base URL';
  String get smbShareUrl => isZh ? 'SMB 共享地址' : 'SMB Share URL';
  String get username =>
      isZh ? '用户名（匿名可留空）' : 'Username (leave empty if anonymous)';
  String get smbUsername =>
      isZh ? '用户名（访客可留空）' : 'Username (leave empty for Guest)';
  String get password => isZh ? '密码' : 'Password';
  String get allowInsecureTls =>
      isZh ? '允许自签名 HTTPS 证书' : 'Allow self-signed TLS';
  String get testConnection => isZh ? '测试连接' : 'Test connection';
  String get smbBetaLabel => isZh ? 'SMB（实验性）' : 'SMB (Beta)';
  String get smbExperimentalHint => isZh
      ? '实验性 SMB 3.1.1 驱动 · 支持局域网共享与本地滑窗流媒体代理'
      : 'Experimental SMB 3.1.1 (Pure Rust) · LAN shares via sliding-window streaming proxy';

  // -- Toolbar & Context Menu --
  String get backToParent => isZh ? '返回上级目录' : 'Back to parent';
  String get searchThisFolder => isZh ? '搜索或过滤当前目录' : 'Search this folder';
  String get switchToGrid => isZh ? '切换到缩略图网格' : 'Switch to thumbnail grid';
  String get switchToList => isZh ? '切换到详细列表' : 'Switch to details list';
  String get inspectorPane => isZh ? '属性面板' : 'Inspector pane';
  String get uploadFile => isZh ? '上传文件' : 'Upload file';
  String get newFolder => isZh ? '新建文件夹' : 'New folder';
  String get newTabTooltip => isZh ? '新建标签页' : 'New tab';
  String get openExternalApp => isZh ? '使用外部应用打开' : 'Open in External App';
  String get copyProxyLink => isZh ? '复制代理直链' : 'Copy Stream Link';
  String get pinToQuickAccess => isZh ? '固定到快捷访问' : 'Pin to Quick Access';
  String get unpinFromSidebar => isZh ? '取消固定' : 'Unpin from sidebar';
  String get selectAll => isZh ? '全选' : 'Select all';
  String get toggleGridPreview => isZh ? '网格图片实时预览' : 'Grid image preview';
  String get confirmDeleteTitle => isZh ? '确认删除' : 'Confirm Delete';
  String confirmDeleteBody(String name) =>
      isZh ? '确定删除“$name”？此操作不可撤销。' : 'Delete "$name"? This cannot be undone.';
  String get sortName => isZh ? '按名称（自然排序）' : 'Name (Natural)';
  String get sortSize => isZh ? '按大小' : 'Size';
  String get sortModified => isZh ? '按修改时间' : 'Modified';
  String get colName => isZh ? '名称' : 'Name';
  String get colSize => isZh ? '大小' : 'Size';
  String get colModified => isZh ? '修改时间' : 'Modified';
  String get speedUnlimited => isZh ? '不限速' : 'Unlimited';

  // -- Settings --
  String get settingsTitle => isZh ? '设置' : 'Settings';
  String get appearanceSection => isZh ? '外观与显示' : 'Appearance & Display';
  String get themeModeLabel => isZh ? '主题模式' : 'Theme Mode';
  String get themeSystem => isZh ? '跟随系统' : 'System';
  String get themeLight => isZh ? '浅色' : 'Light';
  String get themeDark => isZh ? '深色' : 'Dark';
  String get languageLabel => isZh ? '界面语言' : 'Language';
  String get languageSystem => isZh ? '跟随系统' : 'System';
  String get fontSizeLabel => isZh ? '界面字体大小' : 'UI Font Size';
  String get fontSizeSubtitle => isZh
      ? '自动适配系统 DPI，可按屏幕观感微调文字缩放'
      : 'Adapts to system DPI with customizable text scaling';

  String get browsingSection => isZh ? '浏览与桌面体验' : 'Browsing & Desktop';
  String get gridPreviewTitle =>
      isZh ? '缩略图网格实时预览图片' : 'Live Image Preview in Grid';
  String get gridPreviewSubtitle => isZh
      ? '开启后网格视图直接加载并缓存图片缩略图；公网慢速网络可关闭以省流量'
      : 'Render cached image thumbnails in grid mode; turn off on slow WAN links';
  String get closeToTrayTitle =>
      isZh ? '关闭窗口时最小化到任务栏托盘' : 'Close to System Tray';
  String get closeToTraySubtitle => isZh
      ? '点击右上角关闭按钮时隐藏至托盘图标，后台继续传输'
      : 'Hide to taskbar notification tray instead of quitting when closing window';

  String get privacySection => isZh ? '隐私与历史' : 'Privacy & History';
  String get historyToggleTitle =>
      isZh ? '记录浏览与播放历史' : 'Save Browsing & Playback History';
  String get historyToggleSubtitle => isZh
      ? '关闭后将不再记录最近打开的文件与视频'
      : 'Turn off to stop recording recently opened files and media';
  String get clearHistoryTitle => isZh ? '清空历史记录' : 'Clear History';
  String get historyCleared => isZh ? '已清空历史记录' : 'History cleared';

  String get sortingSection => isZh ? '目录与排序' : 'Directory & Sorting';
  String get naturalSortTitle =>
      isZh ? '自然排序规则 (ICU4X)' : 'Natural Sort Locale (ICU4X)';
  String get naturalSortSubtitle => isZh
      ? '仿资源管理器自然数字与本地语言排序（支持拼音、笔画、假名等）'
      : 'Explorer-style natural numbers and locale collation';

  String get playbackSection => isZh ? '播放与字幕' : 'Playback & Subtitles';
  String get subtitleEncodingTitle => isZh ? '字幕编码自动识别' : 'Subtitle Encoding';
  String get subtitleEncodingSubtitle => isZh
      ? '自动识别 UTF-8 / GB18030 / Big5 / Shift-JIS，防止中文字幕乱码'
      : 'Auto-detect UTF-8 / GB18030 / Big5 / Shift-JIS to prevent garbled subtitles';
  String get subtitleFontTitle => isZh ? '字幕兜底字体' : 'Subtitle Fallback Font';
  String get subtitleFontSubtitle => isZh
      ? '防止 TV 或系统缺字出现方块，也可将自定义字体放入应用 fonts 目录'
      : 'Fallback font for libass/libmpv; custom .ttf/.otf also loaded from app fonts/ folder';
  String get playerEngineTitle => isZh ? '播放器内核' : 'Player Engine';
  String get hwdecModeTitle => isZh ? '硬件解码策略' : 'Hardware Decode Mode';
  String get hwdecModeSubtitle => isZh
      ? '自动安全兼顾功耗与稳定；老显卡或花屏时可切换兼容拷贝或软解'
      : 'Auto-safe balances speed and stability; use auto-copy or software for compatibility';
  String get hwdecAutoSafe => isZh ? '自动安全' : 'Auto Safe';
  String get hwdecAutoCopy => isZh ? '兼容拷贝' : 'Auto Copy';
  String get hwdecDisabled => isZh ? '纯软解' : 'Software';

  String get videoQualityTitle => isZh ? '画质与去色带预设' : 'Video Quality & Deband';
  String get videoQualitySubtitle => isZh
      ? '全端兼容 libmpv 渲染；高画质启用锐利缩放与去色带，改善动漫与低码率片源'
      : 'Cross-platform libmpv scaling preset; High enables sharp scaling and debanding';
  String get qualityFast => isZh ? '省电流畅' : 'Fast';
  String get qualityBalanced => isZh ? '均衡' : 'Balanced';
  String get qualityHigh => isZh ? '高画质' : 'High';

  String get hdrToneMappingTitle => isZh ? 'HDR 色调映射' : 'HDR Tone Mapping';
  String get hdrToneMappingSubtitle => isZh
      ? '改善普通 SDR 屏幕播放 4K HDR 电影发灰的问题'
      : 'Maps HDR highlights naturally onto standard SDR displays';

  String get bufferSizeTitle => isZh ? '流媒体预读缓冲' : 'Streaming Buffer Size';
  String get bufferSizeSubtitle => isZh
      ? '配合本地滑窗代理使用；TV 端建议 32 MB，公网弱网可调至 256 MB'
      : 'Paired with the local sliding-window proxy (32 MB for TV, 256 MB for WAN)';

  String get audioDownmixTitle =>
      isZh ? '多声道下混为立体声' : 'Downmix Surround to Stereo';
  String get audioDownmixSubtitle => isZh
      ? '解决 5.1/7.1 片源在笔记本或耳机上人声偏小的问题'
      : 'Improves dialogue clarity for 5.1/7.1 audio on laptops and headphones';

  String get audioNightModeTitle =>
      isZh ? '夜间模式（人声均衡）' : 'Night Mode (Dynamic Compression)';
  String get audioNightModeSubtitle => isZh
      ? '压低爆炸声、抬高对白音量，深夜观影更舒适'
      : 'Compresses loud peaks and boosts quiet dialogue for late-night viewing';

  String get audioPassthroughTitle =>
      isZh ? '音频源码直通' : 'Audio Bitstream Passthrough';
  String get audioPassthroughSubtitle => isZh
      ? '将 AC3 / EAC3 / DTS / TrueHD 直通输出给功放或回音壁'
      : 'Pass AC3 / EAC3 / DTS / TrueHD directly to AV receivers or soundbars';

  String get subtitleScaleTitle => isZh ? '字幕缩放大小' : 'Subtitle Scale';
  String get subtitlePosTitle => isZh ? '字幕垂直位置' : 'Subtitle Vertical Position';
  String get subtitleAssOverrideTitle =>
      isZh ? '强制统一 ASS 字幕样式' : 'Override Embedded ASS Styles';
  String get subtitleAssOverrideSubtitle => isZh
      ? '忽略内嵌特效字体，强制应用上方字体与缩放大小'
      : 'Force user subtitle font and scale over embedded ASS/SSA styles';

  String get customMpvTitle =>
      isZh ? '高级自定义 mpv 参数' : 'Advanced Custom mpv Options';
  String get customMpvSubtitle => isZh
      ? '每行一条 key=value（自动拦截 vo=gpu-next 等会破坏嵌入画面的危险键）'
      : 'One key=value per line (unsafe renderer keys like vo=gpu-next are blocked)';
  String get customMpvBlockedNotice =>
      isZh ? '已自动拦截不兼容渲染键：' : 'Blocked unsafe renderer keys: ';

  String get shortcutsSection =>
      isZh ? '快捷键与鼠标操作' : 'Shortcuts & Mouse Controls';
  String get mouseShortcutsSummary => isZh
      ? '鼠标侧键：目录前进/后退 · 播放器双击：暂停/播放 · 目录/站点右键：快捷菜单'
      : 'Mouse side buttons: Back/Forward · Video double-click: Play/Pause · Right-click: Context menu';
  String get resetShortcuts => isZh ? '恢复默认按键' : 'Reset Defaults';
  String get pressNewKeyHint => isZh ? '请按下新的按键...' : 'Press a new key...';

  String get securitySection => isZh ? '安全与流媒体' : 'Security & Streaming';
  String get credentialStorageTitle => isZh ? '凭据安全存储' : 'Credential Storage';
  String get localProxyTitle => isZh ? '本地回环流媒体代理' : 'Local Streaming Proxy';
  String get localProxySubtitle => isZh
      ? '滑窗环形预读缓存 · 403 自动续期 · 302 重定向鉴权头保留'
      : 'Sliding-window RingBuffer read-ahead · 403 auto-refresh · 302 header preservation';

  String get aboutSection => isZh ? '关于' : 'About';
  String get aboutSubtitle => isZh
      ? '高性能跨平台 OpenList / WebDAV / SMB 客户端 · GPL-3.0'
      : 'High-Performance OpenList, WebDAV & SMB Client · GPL-3.0';

  // -- Library & Transfers --
  String get transfersTitle => isZh ? '传输队列' : 'Transfers';
  String get libraryTitle => isZh ? '收藏与历史' : 'Library';
  String get favoritesTitle => isZh ? '我的收藏' : 'Favorites';
  String get recentHistoryTitle => isZh ? '最近打开' : 'Recent History';
  String get historyPausedLabel =>
      isZh ? '历史记录已在设置中关闭' : 'History recording is turned off in Settings';
  String get noRecentFiles => isZh ? '暂无最近记录' : 'No recent files yet';
  String get noFavoritesYet => isZh ? '暂无收藏项目' : 'No favorites pinned yet';

  // -- Player & Preview --
  String get subtitles => isZh ? '字幕' : 'Subtitles';
  String get audioTrack => isZh ? '音轨' : 'Audio';
  String get episodes => isZh ? '选集' : 'Episodes';
  String get playlist => isZh ? '播放列表' : 'Playlist';
  String get autoNext => isZh ? '自动连播' : 'Auto-next';
  String get fullscreen => isZh ? '全屏' : 'Fullscreen';
  String get exitFullscreen => isZh ? '退出全屏' : 'Exit fullscreen';
  String get playbackSpeed => isZh ? '倍速播放' : 'Playback Speed';
  String get subtitlesOff => isZh ? '关闭字幕' : 'Off';
  String get embeddedTracks => isZh ? '内封字幕轨' : 'Embedded Tracks';
  String get sidecarSubtitles => isZh ? '同目录外挂字幕' : 'Same-Directory Subtitles';
  String get fitContain => isZh ? '适应' : 'Fit';
  String get fitCover => isZh ? '铺满' : 'Fill';
  String get fitStretch => isZh ? '拉伸' : 'Stretch';

  String get fileInfoNoInlineTitle =>
      isZh ? '此文件格式暂不支持内联预览' : 'Inline preview is not built in for this format';
  String get linkCopied => isZh ? '已复制代理直链' : 'Stream link copied';
  String get binaryFallbackBanner => isZh
      ? '检测到二进制内容，已阻止乱码渲染'
      : 'Binary content detected — rendering skipped to prevent garbled text';
}
