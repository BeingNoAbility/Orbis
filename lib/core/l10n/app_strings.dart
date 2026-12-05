/// Supported UI display languages.
enum AppLanguage {
  /// English (default for consistent cross-platform/CI behavior).
  en,

  /// Simplified Chinese (简体中文).
  zh,
}

/// Lightweight, zero-overhead bilingual string table for Orbis UI.
class AppStrings {
  /// Creates a string bundle for [language].
  const AppStrings(this.language);

  /// Active language.
  final AppLanguage language;

  bool get _zh => language == AppLanguage.zh;

  String get settingsTitle => _zh ? '设置' : 'Settings';
  String get appearanceSection => _zh ? '外观与语言' : 'Appearance & Language';
  String get themeModeLabel => _zh ? '主题外观' : 'Theme Mode';
  String get themeSystem => _zh ? '跟随系统' : 'System';
  String get themeLight => _zh ? '浅色' : 'Light';
  String get themeDark => _zh ? '深色' : 'Dark';
  String get languageLabel => _zh ? '界面语言' : 'Language';

  String get privacySection => _zh ? '隐私与历史' : 'Privacy & History';
  String get historyToggleTitle =>
      _zh ? '记录浏览与播放历史' : 'Save Browsing & Playback History';
  String get historyToggleSubtitle => _zh
      ? '关闭后将不再记录最近打开的文件与剧集'
      : 'Turn off to stop recording recently opened files and media';
  String get clearHistoryTitle => _zh ? '清空历史记录' : 'Clear History';
  String get historyCleared => _zh ? '已清空历史记录' : 'History cleared';

  String get sitesSection => _zh ? '站点管理' : 'Sites';
  String get addSite => _zh ? '添加站点' : 'Add site';
  String get editTooltip => _zh ? '编辑' : 'Edit';
  String get deleteTooltip => _zh ? '删除' : 'Delete';

  String get sortingSection => _zh ? '目录与排序' : 'Directory & Sorting';
  String get naturalSortTitle =>
      _zh ? '自然排序规则 (ICU4X)' : 'Natural Sort Locale (ICU4X)';
  String get naturalSortSubtitle => _zh
      ? '仿 Windows 资源管理器自然数字 + 本地语言排序（拼音 / 假名 / 拉丁）'
      : 'Windows Explorer natural numbers + locale collation (Pinyin / Kana / Latin)';

  String get playbackSection => _zh ? '播放与解码' : 'Playback & Decoding';
  String get playerEngineTitle => _zh ? '播放器内核' : 'Player Engine';

  String get securitySection => _zh ? '安全与流媒体' : 'Security & Streaming';
  String get credentialStorageTitle => _zh ? '凭据安全存储' : 'Credential Storage';
  String get localProxyTitle => _zh ? '本地回环流媒体代理' : 'Local Streaming Proxy';
  String get localProxySubtitle => _zh
      ? '滑窗环形预读缓存 · 403 自动续期 · 302 重定向鉴权头保留'
      : 'Sliding-window RingBuffer read-ahead · 403 auto-refresh · 302 header preservation';

  String get aboutSection => _zh ? '关于' : 'About';
  String get aboutSubtitle => _zh
      ? '高性能跨平台 OpenList & WebDAV 客户端 · GPL-3.0'
      : 'High-Performance OpenList & WebDAV Client · GPL-3.0';

  String get transfersTitle => _zh ? '传输队列' : 'Transfers';
  String get libraryTitle => _zh ? '收藏与历史' : 'Library';
  String get favoritesTitle => _zh ? '我的收藏' : 'Favorites';
  String get recentHistoryTitle => _zh ? '最近打开' : 'Recent History';
  String get historyPausedLabel =>
      _zh ? '历史记录已在设置中关闭' : 'History recording is turned off in Settings';

  String get fileInfoNoInlineTitle =>
      _zh ? '此文件格式暂不支持内联预览' : 'Inline preview is not built in for this format';
  String get openExternalApp => _zh ? '使用外部应用打开' : 'Open in External App';
  String get copyProxyLink => _zh ? '复制本地代理直链' : 'Copy Stream Link';
  String get downloadToDevice => _zh ? '下载到本地' : 'Download';
  String get linkCopied => _zh ? '已复制代理链接' : 'Stream link copied';
  String get binaryFallbackBanner => _zh
      ? '检测到二进制内容，已阻止乱码渲染'
      : 'Binary content detected — rendering skipped to prevent garbled text';
}
