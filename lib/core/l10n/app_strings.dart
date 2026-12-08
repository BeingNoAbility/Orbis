import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/l10n/app_localizations_en.dart';
import 'package:orbis/l10n/app_localizations_zh.dart';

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

  static final AppLocalizations _enL10n = AppLocalizationsEn();
  static final AppLocalizations _zhL10n = AppLocalizationsZh();

  /// Generated Flutter ARB localizations bundle for this language.
  AppLocalizations get l10n => switch (language) {
    AppLanguage.zh => _zhL10n,
    AppLanguage.en => _enL10n,
  };

  /// Resolves the generated ARB bundle from a boolean flag.
  static AppLocalizations l10nFor(bool zhFlag) {
    if (zhFlag) return _zhL10n;
    return _enL10n;
  }

  /// True when rendering Simplified Chinese.
  bool get isZh => language == AppLanguage.zh;

  // -- Common & Navigation --
  String get files => l10n.files;
  String get library => l10n.libraryLabel;
  String get transfers => l10n.transfers;
  String get settings => l10n.settings;
  String get home => l10n.home;
  String get root => l10n.root;
  String get ok => l10n.ok;
  String get cancel => l10n.cancel;
  String get save => l10n.save;
  String get delete => l10n.delete;
  String get rename => l10n.rename;
  String get open => l10n.open;
  String get preview => l10n.preview;
  String get download => l10n.download;
  String get inspect => l10n.inspect;
  String get refresh => l10n.refresh;
  String get back => l10n.back;
  String get forward => l10n.forward;
  String get folder => l10n.folder;
  String get emptyFolder => l10n.emptyFolder;
  String get quickAccess => l10n.quickAccess;

  // -- Sites --
  String get addSite => l10n.addSite;
  String get editSite => l10n.editSite;
  String get deleteSite => l10n.deleteSite;
  String get sitesTooltip => l10n.sitesTooltip;
  String get displayName => l10n.displayName;
  String get baseUrl => l10n.baseUrl;
  String get username => l10n.username;
  String get password => l10n.password;
  String get allowInsecureTls => l10n.allowInsecureTls;
  String get testConnection => l10n.testConnection;

  // -- Toolbar & Context Menu --
  String get backToParent => l10n.backToParent;
  String get searchThisFolder => l10n.searchThisFolder;
  String get switchToGrid => l10n.switchToGrid;
  String get switchToList => l10n.switchToList;
  String get inspectorPane => l10n.inspectorPane;
  String get uploadFile => l10n.uploadFile;
  String get newFolder => l10n.newFolder;
  String get newTabTooltip => l10n.newTabTooltip;
  String get openExternalApp => l10n.openExternalApp;
  String get copyProxyLink => l10n.copyProxyLink;
  String get pinToQuickAccess => l10n.pinToQuickAccess;
  String get unpinFromSidebar => l10n.unpinFromSidebar;
  String get selectAll => l10n.selectAll;
  String get toggleGridPreview => l10n.toggleGridPreview;
  String get confirmDeleteTitle => l10n.confirmDeleteTitle;
  String confirmDeleteBody(String name) => l10n.confirmDeleteBody(name);
  String get sortName => l10n.sortName;
  String get sortSize => l10n.sortSize;
  String get sortModified => l10n.sortModified;
  String get colName => l10n.colName;
  String get colSize => l10n.colSize;
  String get colModified => l10n.colModified;

  // -- Settings --
  String get settingsTitle => l10n.settingsTitle;
  String get appearanceSection => l10n.appearanceSection;
  String get themeModeLabel => l10n.themeModeLabel;
  String get themeSystem => l10n.themeSystem;
  String get themeLight => l10n.themeLight;
  String get themeDark => l10n.themeDark;
  String get languageLabel => l10n.languageLabel;
  String get languageSystem => l10n.languageSystem;
  String get fontSizeLabel => l10n.fontSizeLabel;
  String get fontSizeSubtitle => l10n.fontSizeSubtitle;

  String get browsingSection => l10n.browsingSection;
  String get gridPreviewTitle => l10n.gridPreviewTitle;
  String get gridPreviewSubtitle => l10n.gridPreviewSubtitle;
  String get closeToTrayTitle => l10n.closeToTrayTitle;
  String get closeToTraySubtitle => l10n.closeToTraySubtitle;

  String get privacySection => l10n.privacySection;
  String get historyToggleTitle => l10n.historyToggleTitle;
  String get historyToggleSubtitle => l10n.historyToggleSubtitle;
  String get clearHistoryTitle => l10n.clearHistoryTitle;
  String get historyCleared => l10n.historyCleared;

  String get playbackSection => l10n.playbackSection;
  String get subtitleEncodingTitle => l10n.subtitleEncodingTitle;
  String get subtitleEncodingSubtitle => l10n.subtitleEncodingSubtitle;
  String get subtitleFontTitle => l10n.subtitleFontTitle;
  String get subtitleFontSubtitle => l10n.subtitleFontSubtitle;
  String get playerEngineTitle => l10n.playerEngineTitle;
  String get hwdecModeTitle => l10n.hwdecModeTitle;
  String get hwdecModeSubtitle => l10n.hwdecModeSubtitle;
  String get hwdecAutoSafe => l10n.hwdecAutoSafe;
  String get hwdecAutoCopy => l10n.hwdecAutoCopy;
  String get hwdecDisabled => l10n.hwdecDisabled;

  String get videoQualityTitle => l10n.videoQualityTitle;
  String get videoQualitySubtitle => l10n.videoQualitySubtitle;
  String get qualityFast => l10n.qualityFast;
  String get qualityBalanced => l10n.qualityBalanced;
  String get qualityHigh => l10n.qualityHigh;

  String get hdrToneMappingTitle => l10n.hdrToneMappingTitle;
  String get hdrToneMappingSubtitle => l10n.hdrToneMappingSubtitle;

  String get bufferSizeTitle => l10n.bufferSizeTitle;
  String get bufferSizeSubtitle => l10n.bufferSizeSubtitle;

  String get audioDownmixTitle => l10n.audioDownmixTitle;
  String get audioDownmixSubtitle => l10n.audioDownmixSubtitle;

  String get audioNightModeTitle => l10n.audioNightModeTitle;
  String get audioNightModeSubtitle => l10n.audioNightModeSubtitle;

  String get audioPassthroughTitle => l10n.audioPassthroughTitle;
  String get audioPassthroughSubtitle => l10n.audioPassthroughSubtitle;

  String get subtitleScaleTitle => l10n.subtitleScaleTitle;
  String get subtitlePosTitle => l10n.subtitlePosTitle;
  String get subtitleAssOverrideTitle => l10n.subtitleAssOverrideTitle;
  String get subtitleAssOverrideSubtitle => l10n.subtitleAssOverrideSubtitle;

  String get customMpvTitle => l10n.customMpvTitle;
  String get customMpvSubtitle => l10n.customMpvSubtitle;
  String get customMpvBlockedNotice => l10n.customMpvBlockedNotice;

  String get shortcutsSection => l10n.shortcutsSection;
  String get mouseShortcutsSummary => l10n.mouseShortcutsSummary;
  String get resetShortcuts => l10n.resetShortcuts;
  String get pressNewKeyHint => l10n.pressNewKeyHint;

  String get credentialStorageTitle => l10n.credentialStorageTitle;
  String get localProxyTitle => l10n.localProxyTitle;
  String get localProxySubtitle => l10n.localProxySubtitle;

  String get aboutSubtitle => l10n.aboutSubtitle;

  // -- Library & Transfers --
  String get transfersTitle => l10n.transfersTitle;
  String get libraryTitle => l10n.libraryTitle;
  String get favoritesTitle => l10n.favoritesTitle;
  String get recentHistoryTitle => l10n.recentHistoryTitle;
  String get historyPausedLabel => l10n.historyPausedLabel;
  String get noRecentFiles => l10n.noRecentFiles;
  String get noFavoritesYet => l10n.noFavoritesYet;

  // -- Player & Preview --
  String get subtitles => l10n.subtitles;
  String get audioTrack => l10n.audioTrack;
  String get episodes => l10n.episodes;
  String get playlist => l10n.playlist;
  String get autoNext => l10n.autoNext;
  String get fullscreen => l10n.fullscreen;
  String get exitFullscreen => l10n.exitFullscreen;
  String get playbackSpeed => l10n.playbackSpeed;
  String get subtitlesOff => l10n.subtitlesOff;
  String get embeddedTracks => l10n.embeddedTracks;
  String get sidecarSubtitles => l10n.sidecarSubtitles;
  String get fitContain => l10n.fitContain;
  String get fitCover => l10n.fitCover;
  String get fitStretch => l10n.fitStretch;

  String get fileInfoNoInlineTitle => l10n.fileInfoNoInlineTitle;
  String get linkCopied => l10n.linkCopied;
  String get binaryFallbackBanner => l10n.binaryFallbackBanner;
}
