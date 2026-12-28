// ignore_for_file: deprecated_member_use
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_zh.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('zh'),
  ];

  /// No description provided for @files.
  ///
  /// In en, this message translates to:
  /// **'Files'**
  String get files;

  /// No description provided for @libraryLabel.
  ///
  /// In en, this message translates to:
  /// **'Library'**
  String get libraryLabel;

  /// No description provided for @transfers.
  ///
  /// In en, this message translates to:
  /// **'Transfers'**
  String get transfers;

  /// No description provided for @settings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get settings;

  /// No description provided for @home.
  ///
  /// In en, this message translates to:
  /// **'Home'**
  String get home;

  /// No description provided for @root.
  ///
  /// In en, this message translates to:
  /// **'Root'**
  String get root;

  /// No description provided for @ok.
  ///
  /// In en, this message translates to:
  /// **'OK'**
  String get ok;

  /// No description provided for @cancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get cancel;

  /// No description provided for @save.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get save;

  /// No description provided for @delete.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get delete;

  /// No description provided for @rename.
  ///
  /// In en, this message translates to:
  /// **'Rename'**
  String get rename;

  /// No description provided for @open.
  ///
  /// In en, this message translates to:
  /// **'Open'**
  String get open;

  /// No description provided for @preview.
  ///
  /// In en, this message translates to:
  /// **'Preview'**
  String get preview;

  /// No description provided for @download.
  ///
  /// In en, this message translates to:
  /// **'Download'**
  String get download;

  /// No description provided for @inspect.
  ///
  /// In en, this message translates to:
  /// **'Inspect'**
  String get inspect;

  /// No description provided for @refresh.
  ///
  /// In en, this message translates to:
  /// **'Refresh'**
  String get refresh;

  /// No description provided for @back.
  ///
  /// In en, this message translates to:
  /// **'Back'**
  String get back;

  /// No description provided for @folder.
  ///
  /// In en, this message translates to:
  /// **'Folder'**
  String get folder;

  /// No description provided for @emptyFolder.
  ///
  /// In en, this message translates to:
  /// **'This folder is empty'**
  String get emptyFolder;

  /// No description provided for @quickAccess.
  ///
  /// In en, this message translates to:
  /// **'Quick Access'**
  String get quickAccess;

  /// No description provided for @addSite.
  ///
  /// In en, this message translates to:
  /// **'Add site'**
  String get addSite;

  /// No description provided for @editSite.
  ///
  /// In en, this message translates to:
  /// **'Edit site'**
  String get editSite;

  /// No description provided for @deleteSite.
  ///
  /// In en, this message translates to:
  /// **'Delete site'**
  String get deleteSite;

  /// No description provided for @sitesTooltip.
  ///
  /// In en, this message translates to:
  /// **'Sites'**
  String get sitesTooltip;

  /// No description provided for @displayName.
  ///
  /// In en, this message translates to:
  /// **'Display name'**
  String get displayName;

  /// No description provided for @baseUrl.
  ///
  /// In en, this message translates to:
  /// **'Base URL'**
  String get baseUrl;

  /// No description provided for @username.
  ///
  /// In en, this message translates to:
  /// **'Username (leave empty if anonymous)'**
  String get username;

  /// No description provided for @password.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get password;

  /// No description provided for @allowInsecureTls.
  ///
  /// In en, this message translates to:
  /// **'Allow self-signed TLS'**
  String get allowInsecureTls;

  /// No description provided for @testConnection.
  ///
  /// In en, this message translates to:
  /// **'Test connection'**
  String get testConnection;

  /// No description provided for @backToParent.
  ///
  /// In en, this message translates to:
  /// **'Back to parent'**
  String get backToParent;

  /// No description provided for @searchThisFolder.
  ///
  /// In en, this message translates to:
  /// **'Search this folder'**
  String get searchThisFolder;

  /// No description provided for @switchToGrid.
  ///
  /// In en, this message translates to:
  /// **'Switch to thumbnail grid'**
  String get switchToGrid;

  /// No description provided for @switchToList.
  ///
  /// In en, this message translates to:
  /// **'Switch to details list'**
  String get switchToList;

  /// No description provided for @inspectorPane.
  ///
  /// In en, this message translates to:
  /// **'Inspector pane'**
  String get inspectorPane;

  /// No description provided for @uploadFile.
  ///
  /// In en, this message translates to:
  /// **'Upload file'**
  String get uploadFile;

  /// No description provided for @newFolder.
  ///
  /// In en, this message translates to:
  /// **'New folder'**
  String get newFolder;

  /// No description provided for @newTabTooltip.
  ///
  /// In en, this message translates to:
  /// **'New tab'**
  String get newTabTooltip;

  /// No description provided for @openExternalApp.
  ///
  /// In en, this message translates to:
  /// **'Open in External App'**
  String get openExternalApp;

  /// No description provided for @copyProxyLink.
  ///
  /// In en, this message translates to:
  /// **'Copy Stream Link'**
  String get copyProxyLink;

  /// No description provided for @pinToQuickAccess.
  ///
  /// In en, this message translates to:
  /// **'Pin to Quick Access'**
  String get pinToQuickAccess;

  /// No description provided for @unpinFromSidebar.
  ///
  /// In en, this message translates to:
  /// **'Unpin from sidebar'**
  String get unpinFromSidebar;

  /// No description provided for @selectAll.
  ///
  /// In en, this message translates to:
  /// **'Select all'**
  String get selectAll;

  /// No description provided for @toggleGridPreview.
  ///
  /// In en, this message translates to:
  /// **'Grid image preview'**
  String get toggleGridPreview;

  /// No description provided for @confirmDeleteTitle.
  ///
  /// In en, this message translates to:
  /// **'Confirm Delete'**
  String get confirmDeleteTitle;

  /// No description provided for @sortName.
  ///
  /// In en, this message translates to:
  /// **'Name (Natural)'**
  String get sortName;

  /// No description provided for @sortSize.
  ///
  /// In en, this message translates to:
  /// **'Size'**
  String get sortSize;

  /// No description provided for @sortModified.
  ///
  /// In en, this message translates to:
  /// **'Modified'**
  String get sortModified;

  /// No description provided for @colName.
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get colName;

  /// No description provided for @colSize.
  ///
  /// In en, this message translates to:
  /// **'Size'**
  String get colSize;

  /// No description provided for @colModified.
  ///
  /// In en, this message translates to:
  /// **'Modified'**
  String get colModified;

  /// No description provided for @appearanceSection.
  ///
  /// In en, this message translates to:
  /// **'Appearance & Display'**
  String get appearanceSection;

  /// No description provided for @themeModeLabel.
  ///
  /// In en, this message translates to:
  /// **'Theme Mode'**
  String get themeModeLabel;

  /// No description provided for @themeSystem.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get themeSystem;

  /// No description provided for @themeLight.
  ///
  /// In en, this message translates to:
  /// **'Light'**
  String get themeLight;

  /// No description provided for @themeDark.
  ///
  /// In en, this message translates to:
  /// **'Dark'**
  String get themeDark;

  /// No description provided for @languageLabel.
  ///
  /// In en, this message translates to:
  /// **'Language'**
  String get languageLabel;

  /// No description provided for @fontSizeLabel.
  ///
  /// In en, this message translates to:
  /// **'UI Font Size'**
  String get fontSizeLabel;

  /// No description provided for @fontSizeSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Adapts to system DPI with customizable text scaling'**
  String get fontSizeSubtitle;

  /// No description provided for @browsingSection.
  ///
  /// In en, this message translates to:
  /// **'Browsing & Desktop'**
  String get browsingSection;

  /// No description provided for @gridPreviewTitle.
  ///
  /// In en, this message translates to:
  /// **'Live Image Preview in Grid'**
  String get gridPreviewTitle;

  /// No description provided for @gridPreviewSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Render cached image thumbnails in grid mode; turn off on slow WAN links'**
  String get gridPreviewSubtitle;

  /// No description provided for @closeToTrayTitle.
  ///
  /// In en, this message translates to:
  /// **'Close to System Tray'**
  String get closeToTrayTitle;

  /// No description provided for @closeToTraySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Hide to taskbar notification tray instead of quitting when closing window'**
  String get closeToTraySubtitle;

  /// No description provided for @privacySection.
  ///
  /// In en, this message translates to:
  /// **'Privacy & History'**
  String get privacySection;

  /// No description provided for @historyToggleTitle.
  ///
  /// In en, this message translates to:
  /// **'Save Browsing & Playback History'**
  String get historyToggleTitle;

  /// No description provided for @historyToggleSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Turn off to stop recording recently opened files and media'**
  String get historyToggleSubtitle;

  /// No description provided for @clearHistoryTitle.
  ///
  /// In en, this message translates to:
  /// **'Clear History'**
  String get clearHistoryTitle;

  /// No description provided for @historyCleared.
  ///
  /// In en, this message translates to:
  /// **'History cleared'**
  String get historyCleared;

  /// No description provided for @playbackSection.
  ///
  /// In en, this message translates to:
  /// **'Playback & Subtitles'**
  String get playbackSection;

  /// No description provided for @subtitleEncodingTitle.
  ///
  /// In en, this message translates to:
  /// **'Subtitle Encoding'**
  String get subtitleEncodingTitle;

  /// No description provided for @subtitleEncodingSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Auto-detect UTF-8 / GB18030 / Big5 / Shift-JIS to prevent garbled subtitles'**
  String get subtitleEncodingSubtitle;

  /// No description provided for @subtitleFontTitle.
  ///
  /// In en, this message translates to:
  /// **'Subtitle Fallback Font'**
  String get subtitleFontTitle;

  /// No description provided for @subtitleFontSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Fallback font for libass/libmpv; custom .ttf/.otf also loaded from app fonts/ folder'**
  String get subtitleFontSubtitle;

  /// No description provided for @hwdecModeTitle.
  ///
  /// In en, this message translates to:
  /// **'Hardware Decode Mode'**
  String get hwdecModeTitle;

  /// No description provided for @hwdecModeSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Auto-safe balances speed and stability; use auto-copy or software for compatibility'**
  String get hwdecModeSubtitle;

  /// No description provided for @hwdecAutoSafe.
  ///
  /// In en, this message translates to:
  /// **'Auto Safe'**
  String get hwdecAutoSafe;

  /// No description provided for @hwdecAutoCopy.
  ///
  /// In en, this message translates to:
  /// **'Auto Copy'**
  String get hwdecAutoCopy;

  /// No description provided for @hwdecDisabled.
  ///
  /// In en, this message translates to:
  /// **'Software'**
  String get hwdecDisabled;

  /// No description provided for @videoQualityTitle.
  ///
  /// In en, this message translates to:
  /// **'Video Quality & Deband'**
  String get videoQualityTitle;

  /// No description provided for @videoQualitySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Cross-platform libmpv scaling preset; High enables sharp scaling and debanding'**
  String get videoQualitySubtitle;

  /// No description provided for @qualityFast.
  ///
  /// In en, this message translates to:
  /// **'Fast'**
  String get qualityFast;

  /// No description provided for @qualityBalanced.
  ///
  /// In en, this message translates to:
  /// **'Balanced'**
  String get qualityBalanced;

  /// No description provided for @qualityHigh.
  ///
  /// In en, this message translates to:
  /// **'High'**
  String get qualityHigh;

  /// No description provided for @hdrToneMappingTitle.
  ///
  /// In en, this message translates to:
  /// **'HDR Tone Mapping'**
  String get hdrToneMappingTitle;

  /// No description provided for @hdrToneMappingSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Maps HDR highlights naturally onto standard SDR displays'**
  String get hdrToneMappingSubtitle;

  /// No description provided for @bufferSizeTitle.
  ///
  /// In en, this message translates to:
  /// **'Streaming Buffer Size'**
  String get bufferSizeTitle;

  /// No description provided for @bufferSizeSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Paired with the local sliding-window proxy (32 MB for TV, 256 MB for WAN)'**
  String get bufferSizeSubtitle;

  /// No description provided for @audioDownmixTitle.
  ///
  /// In en, this message translates to:
  /// **'Downmix Surround to Stereo'**
  String get audioDownmixTitle;

  /// No description provided for @audioDownmixSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Improves dialogue clarity for 5.1/7.1 audio on laptops and headphones'**
  String get audioDownmixSubtitle;

  /// No description provided for @audioNightModeTitle.
  ///
  /// In en, this message translates to:
  /// **'Night Mode (Dynamic Compression)'**
  String get audioNightModeTitle;

  /// No description provided for @audioNightModeSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Compresses loud peaks and boosts quiet dialogue for late-night viewing'**
  String get audioNightModeSubtitle;

  /// No description provided for @audioPassthroughTitle.
  ///
  /// In en, this message translates to:
  /// **'Audio Bitstream Passthrough'**
  String get audioPassthroughTitle;

  /// No description provided for @audioPassthroughSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Pass AC3 / EAC3 / DTS / TrueHD directly to AV receivers or soundbars'**
  String get audioPassthroughSubtitle;

  /// No description provided for @subtitleScaleTitle.
  ///
  /// In en, this message translates to:
  /// **'Subtitle Scale'**
  String get subtitleScaleTitle;

  /// No description provided for @subtitlePosTitle.
  ///
  /// In en, this message translates to:
  /// **'Subtitle Vertical Position'**
  String get subtitlePosTitle;

  /// No description provided for @subtitleAssOverrideTitle.
  ///
  /// In en, this message translates to:
  /// **'Override Embedded ASS Styles'**
  String get subtitleAssOverrideTitle;

  /// No description provided for @subtitleAssOverrideSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Force user subtitle font and scale over embedded ASS/SSA styles'**
  String get subtitleAssOverrideSubtitle;

  /// No description provided for @customMpvTitle.
  ///
  /// In en, this message translates to:
  /// **'Advanced Custom mpv Options'**
  String get customMpvTitle;

  /// No description provided for @customMpvSubtitle.
  ///
  /// In en, this message translates to:
  /// **'One key=value per line (unsafe renderer keys like vo=gpu-next are blocked)'**
  String get customMpvSubtitle;

  /// No description provided for @customMpvBlockedNotice.
  ///
  /// In en, this message translates to:
  /// **'Blocked unsafe renderer keys: '**
  String get customMpvBlockedNotice;

  /// No description provided for @shortcutsSection.
  ///
  /// In en, this message translates to:
  /// **'Shortcuts & Mouse Controls'**
  String get shortcutsSection;

  /// No description provided for @mouseShortcutsSummary.
  ///
  /// In en, this message translates to:
  /// **'Mouse side buttons: Back/Forward · Middle-click: Open folder in new tab / Close tab · Esc/Right-click while dragging: Cancel drag · Video double-click: Play/Pause · Right-click: Context menu'**
  String get mouseShortcutsSummary;

  /// No description provided for @resetShortcuts.
  ///
  /// In en, this message translates to:
  /// **'Reset Defaults'**
  String get resetShortcuts;

  /// No description provided for @pressNewKeyHint.
  ///
  /// In en, this message translates to:
  /// **'Press a new key…'**
  String get pressNewKeyHint;

  /// No description provided for @credentialStorageTitle.
  ///
  /// In en, this message translates to:
  /// **'Credential Storage'**
  String get credentialStorageTitle;

  /// No description provided for @localProxyTitle.
  ///
  /// In en, this message translates to:
  /// **'Local Streaming Proxy'**
  String get localProxyTitle;

  /// No description provided for @localProxySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Sliding-window RingBuffer read-ahead · 403 auto-refresh · 302 header preservation'**
  String get localProxySubtitle;

  /// No description provided for @aboutSubtitle.
  ///
  /// In en, this message translates to:
  /// **'High-Performance OpenList & WebDAV Client · GPL-3.0'**
  String get aboutSubtitle;

  /// No description provided for @transfersTitle.
  ///
  /// In en, this message translates to:
  /// **'Transfers'**
  String get transfersTitle;

  /// No description provided for @favoritesTitle.
  ///
  /// In en, this message translates to:
  /// **'Favorites'**
  String get favoritesTitle;

  /// No description provided for @recentHistoryTitle.
  ///
  /// In en, this message translates to:
  /// **'Recent History'**
  String get recentHistoryTitle;

  /// No description provided for @historyPausedLabel.
  ///
  /// In en, this message translates to:
  /// **'History recording is turned off in Settings'**
  String get historyPausedLabel;

  /// No description provided for @noRecentFiles.
  ///
  /// In en, this message translates to:
  /// **'No recent files yet'**
  String get noRecentFiles;

  /// No description provided for @noFavoritesYet.
  ///
  /// In en, this message translates to:
  /// **'No favorites pinned yet'**
  String get noFavoritesYet;

  /// No description provided for @subtitles.
  ///
  /// In en, this message translates to:
  /// **'Subtitles'**
  String get subtitles;

  /// No description provided for @audioTrack.
  ///
  /// In en, this message translates to:
  /// **'Audio'**
  String get audioTrack;

  /// No description provided for @episodes.
  ///
  /// In en, this message translates to:
  /// **'Episodes'**
  String get episodes;

  /// No description provided for @playlist.
  ///
  /// In en, this message translates to:
  /// **'Playlist'**
  String get playlist;

  /// No description provided for @autoNext.
  ///
  /// In en, this message translates to:
  /// **'Auto-next'**
  String get autoNext;

  /// No description provided for @fullscreen.
  ///
  /// In en, this message translates to:
  /// **'Fullscreen'**
  String get fullscreen;

  /// No description provided for @exitFullscreen.
  ///
  /// In en, this message translates to:
  /// **'Exit fullscreen'**
  String get exitFullscreen;

  /// No description provided for @playbackSpeed.
  ///
  /// In en, this message translates to:
  /// **'Playback Speed'**
  String get playbackSpeed;

  /// No description provided for @subtitlesOff.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get subtitlesOff;

  /// No description provided for @embeddedTracks.
  ///
  /// In en, this message translates to:
  /// **'Embedded Tracks'**
  String get embeddedTracks;

  /// No description provided for @sidecarSubtitles.
  ///
  /// In en, this message translates to:
  /// **'Same-Directory Subtitles'**
  String get sidecarSubtitles;

  /// No description provided for @fitContain.
  ///
  /// In en, this message translates to:
  /// **'Fit'**
  String get fitContain;

  /// No description provided for @fitCover.
  ///
  /// In en, this message translates to:
  /// **'Fill'**
  String get fitCover;

  /// No description provided for @fitStretch.
  ///
  /// In en, this message translates to:
  /// **'Stretch'**
  String get fitStretch;

  /// No description provided for @fileInfoNoInlineTitle.
  ///
  /// In en, this message translates to:
  /// **'Inline preview is not built in for this format'**
  String get fileInfoNoInlineTitle;

  /// No description provided for @linkCopied.
  ///
  /// In en, this message translates to:
  /// **'Stream link copied'**
  String get linkCopied;

  /// No description provided for @binaryFallbackBanner.
  ///
  /// In en, this message translates to:
  /// **'Binary content detected — rendering skipped to prevent garbled text'**
  String get binaryFallbackBanner;

  /// No description provided for @confirmDeleteBody.
  ///
  /// In en, this message translates to:
  /// **'Delete \"{name}\"? This cannot be undone.'**
  String confirmDeleteBody(Object name);

  /// No description provided for @copiedJsonBundleToClipboard.
  ///
  /// In en, this message translates to:
  /// **'Copied JSON bundle to clipboard'**
  String get copiedJsonBundleToClipboard;

  /// No description provided for @exportOrbisConfiguration.
  ///
  /// In en, this message translates to:
  /// **'Export Orbis Configuration'**
  String get exportOrbisConfiguration;

  /// No description provided for @savedTo.
  ///
  /// In en, this message translates to:
  /// **'Saved to {path}'**
  String savedTo(String path);

  /// No description provided for @saveFailed.
  ///
  /// In en, this message translates to:
  /// **'Save failed: {error}'**
  String saveFailed(Object error);

  /// No description provided for @selectOrbisSyncConfigJson.
  ///
  /// In en, this message translates to:
  /// **'Select Orbis Sync Config (.json)'**
  String get selectOrbisSyncConfigJson;

  /// No description provided for @loadedFileClickImportBelow.
  ///
  /// In en, this message translates to:
  /// **'Loaded file — click Import below'**
  String get loadedFileClickImportBelow;

  /// No description provided for @failedToReadFile.
  ///
  /// In en, this message translates to:
  /// **'Failed to read file: {error}'**
  String failedToReadFile(Object error);

  /// No description provided for @added.
  ///
  /// In en, this message translates to:
  /// **'{count} added'**
  String added(int count);

  /// No description provided for @updated.
  ///
  /// In en, this message translates to:
  /// **'{count} updated'**
  String updated(int count);

  /// No description provided for @skipped.
  ///
  /// In en, this message translates to:
  /// **'{count} skipped'**
  String skipped(int count);

  /// No description provided for @msgText.
  ///
  /// In en, this message translates to:
  /// **', '**
  String get msgText;

  /// No description provided for @importedPreferencesApplied.
  ///
  /// In en, this message translates to:
  /// **'Imported: {summary} · preferences applied'**
  String importedPreferencesApplied(String summary);

  /// No description provided for @imported.
  ///
  /// In en, this message translates to:
  /// **'Imported: {summary}'**
  String imported(String summary);

  /// No description provided for @importFailedInvalidBundle.
  ///
  /// In en, this message translates to:
  /// **'Import failed: invalid bundle ({error})'**
  String importFailedInvalidBundle(Object error);

  /// No description provided for @crossDeviceConfigSync.
  ///
  /// In en, this message translates to:
  /// **'Cross-Device Config Sync'**
  String get crossDeviceConfigSync;

  /// No description provided for @l10nExport.
  ///
  /// In en, this message translates to:
  /// **'Export'**
  String get l10nExport;

  /// No description provided for @l10nImport.
  ///
  /// In en, this message translates to:
  /// **'Import'**
  String get l10nImport;

  /// No description provided for @close.
  ///
  /// In en, this message translates to:
  /// **'Close'**
  String get close;

  /// No description provided for @includeSitePasswordsOffBy.
  ///
  /// In en, this message translates to:
  /// **'Include site passwords (OFF by default)'**
  String get includeSitePasswordsOffBy;

  /// No description provided for @enableOnlyBetweenYourOwn.
  ///
  /// In en, this message translates to:
  /// **'Enable only between your own trusted devices; never share screenshots'**
  String get enableOnlyBetweenYourOwn;

  /// No description provided for @exportBundleCurrentlyContainsPlaintext.
  ///
  /// In en, this message translates to:
  /// **'Export bundle currently contains plaintext site passwords.'**
  String get exportBundleCurrentlyContainsPlaintext;

  /// No description provided for @includeAppearancePlaybackSettings.
  ///
  /// In en, this message translates to:
  /// **'Include appearance & playback settings'**
  String get includeAppearancePlaybackSettings;

  /// No description provided for @payloadSizeBytesQrScan.
  ///
  /// In en, this message translates to:
  /// **'Payload size: {bytes} bytes · QR scan ready'**
  String payloadSizeBytesQrScan(int bytes);

  /// No description provided for @payloadSizeBytesOverLimit.
  ///
  /// In en, this message translates to:
  /// **'Payload size: {bytes} bytes · Over 1,800 B — use Copy or Save JSON'**
  String payloadSizeBytesOverLimit(int bytes);

  /// No description provided for @copyJson.
  ///
  /// In en, this message translates to:
  /// **'Copy JSON'**
  String get copyJson;

  /// No description provided for @saveJsonFile.
  ///
  /// In en, this message translates to:
  /// **'Save .json File'**
  String get saveJsonFile;

  /// No description provided for @pasteOrbisSyncV1Json.
  ///
  /// In en, this message translates to:
  /// **'Paste orbis_sync_v1 JSON'**
  String get pasteOrbisSyncV1Json;

  /// No description provided for @applyAppearancePlaybackSettings.
  ///
  /// In en, this message translates to:
  /// **'Apply appearance & playback settings'**
  String get applyAppearancePlaybackSettings;

  /// No description provided for @pasteClipboard.
  ///
  /// In en, this message translates to:
  /// **'Paste Clipboard'**
  String get pasteClipboard;

  /// No description provided for @loadJsonFile.
  ///
  /// In en, this message translates to:
  /// **'Load .json File'**
  String get loadJsonFile;

  /// No description provided for @parseImport.
  ///
  /// In en, this message translates to:
  /// **'Parse & Import'**
  String get parseImport;

  /// No description provided for @couldNotLaunchBrowserOpen.
  ///
  /// In en, this message translates to:
  /// **'Could not launch browser — open {url} manually'**
  String couldNotLaunchBrowserOpen(String url);

  /// No description provided for @noSavedAdminPasswordYet.
  ///
  /// In en, this message translates to:
  /// **'No saved admin password yet — reset it under Advanced below.'**
  String get noSavedAdminPasswordYet;

  /// No description provided for @copiedAdminPasswordUsernameAdmin.
  ///
  /// In en, this message translates to:
  /// **'Copied admin password (username: admin)'**
  String get copiedAdminPasswordUsernameAdmin;

  /// No description provided for @localOpenlistLan.
  ///
  /// In en, this message translates to:
  /// **'Local OpenList (LAN)'**
  String get localOpenlistLan;

  /// No description provided for @selectOpenlistBinaryOrRelease.
  ///
  /// In en, this message translates to:
  /// **'Select OpenList Binary or Release Archive (.tar.gz / .zip)'**
  String get selectOpenlistBinaryOrRelease;

  /// No description provided for @importedOpenlistBinaryClickStart.
  ///
  /// In en, this message translates to:
  /// **'Imported OpenList binary — click Start Engine to launch.'**
  String get importedOpenlistBinaryClickStart;

  /// No description provided for @localOpenlist5244.
  ///
  /// In en, this message translates to:
  /// **'Local OpenList (5244)'**
  String get localOpenlist5244;

  /// No description provided for @running.
  ///
  /// In en, this message translates to:
  /// **'Running'**
  String get running;

  /// No description provided for @starting.
  ///
  /// In en, this message translates to:
  /// **'Starting…'**
  String get starting;

  /// No description provided for @downloading.
  ///
  /// In en, this message translates to:
  /// **'Downloading…'**
  String get downloading;

  /// No description provided for @extracting.
  ///
  /// In en, this message translates to:
  /// **'Extracting…'**
  String get extracting;

  /// No description provided for @stopped.
  ///
  /// In en, this message translates to:
  /// **'Stopped'**
  String get stopped;

  /// No description provided for @error.
  ///
  /// In en, this message translates to:
  /// **'Error'**
  String get error;

  /// No description provided for @notInstalled.
  ///
  /// In en, this message translates to:
  /// **'Not Installed'**
  String get notInstalled;

  /// No description provided for @localCloudAggregationServiceOpenlist.
  ///
  /// In en, this message translates to:
  /// **'Local Cloud Aggregation Service (OpenList)'**
  String get localCloudAggregationServiceOpenlist;

  /// No description provided for @optionalServiceMount40Cloud.
  ///
  /// In en, this message translates to:
  /// **'Optional service: mount 40+ cloud drives locally (not needed for existing remote sites)'**
  String get optionalServiceMount40Cloud;

  /// No description provided for @verifyingMd5AndExtractingOpenlist.
  ///
  /// In en, this message translates to:
  /// **'Verifying MD5 and extracting OpenList…'**
  String get verifyingMd5AndExtractingOpenlist;

  /// No description provided for @connectingToGithubReleases.
  ///
  /// In en, this message translates to:
  /// **'Connecting to GitHub Releases…'**
  String get connectingToGithubReleases;

  /// No description provided for @detectedAnExistingOpenlistOn.
  ///
  /// In en, this message translates to:
  /// **'Detected an existing OpenList on port 5244. Connect to it directly, or run an isolated instance on port 15244.'**
  String get detectedAnExistingOpenlistOn;

  /// No description provided for @connect5244.
  ///
  /// In en, this message translates to:
  /// **'Connect 5244'**
  String get connect5244;

  /// No description provided for @localOpenlistStartedConnectedOpen.
  ///
  /// In en, this message translates to:
  /// **'Local OpenList started & connected! Open WebUI to mount drives.'**
  String get localOpenlistStartedConnectedOpen;

  /// No description provided for @downloadStart.
  ///
  /// In en, this message translates to:
  /// **'Download & Start'**
  String get downloadStart;

  /// No description provided for @importBinary.
  ///
  /// In en, this message translates to:
  /// **'Import Binary'**
  String get importBinary;

  /// No description provided for @startEngine.
  ///
  /// In en, this message translates to:
  /// **'Start Engine'**
  String get startEngine;

  /// No description provided for @replaceBinary.
  ///
  /// In en, this message translates to:
  /// **'Replace Binary'**
  String get replaceBinary;

  /// No description provided for @openWebuiAdmin.
  ///
  /// In en, this message translates to:
  /// **'Open WebUI Admin'**
  String get openWebuiAdmin;

  /// No description provided for @copyAdminPassword.
  ///
  /// In en, this message translates to:
  /// **'Copy Admin Password'**
  String get copyAdminPassword;

  /// No description provided for @browseNow.
  ///
  /// In en, this message translates to:
  /// **'Browse Now'**
  String get browseNow;

  /// No description provided for @restart.
  ///
  /// In en, this message translates to:
  /// **'Restart'**
  String get restart;

  /// No description provided for @stop.
  ///
  /// In en, this message translates to:
  /// **'Stop'**
  String get stop;

  /// No description provided for @quickGuideSignInTo.
  ///
  /// In en, this message translates to:
  /// **'Quick guide: Sign in to WebUI as \"admin\" (copy password above) → add Alibaba, Quark, OneDrive, S3, SMB, etc. under Storages → return to Orbis and refresh.'**
  String get quickGuideSignInTo;

  /// No description provided for @localListeningPort.
  ///
  /// In en, this message translates to:
  /// **'Local Listening Port'**
  String get localListeningPort;

  /// No description provided for @enterAValidPortBetween.
  ///
  /// In en, this message translates to:
  /// **'Enter a valid port between 1024 and 65000'**
  String get enterAValidPortBetween;

  /// No description provided for @apply.
  ///
  /// In en, this message translates to:
  /// **'Apply'**
  String get apply;

  /// No description provided for @autoStartWithOrbis.
  ///
  /// In en, this message translates to:
  /// **'Auto-start with Orbis'**
  String get autoStartWithOrbis;

  /// No description provided for @startsSilentlyOnDesktopLaunch.
  ///
  /// In en, this message translates to:
  /// **'Starts silently on desktop launch and exits cleanly when Orbis quits'**
  String get startsSilentlyOnDesktopLaunch;

  /// No description provided for @allowLanAccessShareTo.
  ///
  /// In en, this message translates to:
  /// **'Allow LAN Access (Share to Mobile / TV)'**
  String get allowLanAccessShareTo;

  /// No description provided for @binds0000.
  ///
  /// In en, this message translates to:
  /// **'Binds 0.0.0.0 so Mobile & TV Orbis on the same Wi-Fi can scan & connect'**
  String get binds0000;

  /// No description provided for @lanQuickConnectQr.
  ///
  /// In en, this message translates to:
  /// **'LAN Quick Connect QR'**
  String get lanQuickConnectQr;

  /// No description provided for @scanViaConfigSyncImport.
  ///
  /// In en, this message translates to:
  /// **'Scan via Config Sync → Import on Mobile/TV, or enter the LAN URL above.'**
  String get scanViaConfigSyncImport;

  /// No description provided for @includeAdminPasswordInQr.
  ///
  /// In en, this message translates to:
  /// **'Include admin password in QR'**
  String get includeAdminPasswordInQr;

  /// No description provided for @copiedLanUrl.
  ///
  /// In en, this message translates to:
  /// **'Copied LAN URL: {url}'**
  String copiedLanUrl(String url);

  /// No description provided for @copyLanUrl.
  ///
  /// In en, this message translates to:
  /// **'Copy LAN URL'**
  String get copyLanUrl;

  /// No description provided for @advancedMirrorUpdateLogsUninstall.
  ///
  /// In en, this message translates to:
  /// **'Advanced (Mirror / Update / Logs / Uninstall)'**
  String get advancedMirrorUpdateLogsUninstall;

  /// No description provided for @customGithubMirrorPrefixOptional.
  ///
  /// In en, this message translates to:
  /// **'Custom GitHub Mirror Prefix (optional)'**
  String get customGithubMirrorPrefixOptional;

  /// No description provided for @downloadUpdateCore.
  ///
  /// In en, this message translates to:
  /// **'Download / Update Core'**
  String get downloadUpdateCore;

  /// No description provided for @importLocalBinary.
  ///
  /// In en, this message translates to:
  /// **'Import Local Binary'**
  String get importLocalBinary;

  /// No description provided for @adminPasswordResetSyncedTo.
  ///
  /// In en, this message translates to:
  /// **'Admin password reset, synced to Keychain, and copied.'**
  String get adminPasswordResetSyncedTo;

  /// No description provided for @resetAdminPassword.
  ///
  /// In en, this message translates to:
  /// **'Reset Admin Password'**
  String get resetAdminPassword;

  /// No description provided for @recentLogs.
  ///
  /// In en, this message translates to:
  /// **'Recent Logs ({count})'**
  String recentLogs(int count);

  /// No description provided for @copiedLogs.
  ///
  /// In en, this message translates to:
  /// **'Copied logs'**
  String get copiedLogs;

  /// No description provided for @copyLogs.
  ///
  /// In en, this message translates to:
  /// **'Copy'**
  String get copyLogs;

  /// No description provided for @alsoDeleteOpenlistDataDirectory.
  ///
  /// In en, this message translates to:
  /// **'Also delete OpenList data directory (removes mounted storages)'**
  String get alsoDeleteOpenlistDataDirectory;

  /// No description provided for @uninstall.
  ///
  /// In en, this message translates to:
  /// **'Uninstall'**
  String get uninstall;

  /// No description provided for @noOpenlistServerYetLaunch.
  ///
  /// In en, this message translates to:
  /// **'No OpenList server yet? Launch Local Engine →'**
  String get noOpenlistServerYetLaunch;

  /// No description provided for @authenticationFailedCheckUsernameAnd.
  ///
  /// In en, this message translates to:
  /// **'Authentication failed: check username and password.'**
  String get authenticationFailedCheckUsernameAnd;

  /// No description provided for @endpointReturned404VerifySubpath.
  ///
  /// In en, this message translates to:
  /// **'Endpoint returned 404: verify subpath (e.g. /openlist or /dav).'**
  String get endpointReturned404VerifySubpath;

  /// No description provided for @tlsHandshakeFailedEnableAllow.
  ///
  /// In en, this message translates to:
  /// **'TLS handshake failed: enable \"Allow self-signed TLS\" for private certs.'**
  String get tlsHandshakeFailedEnableAllow;

  /// No description provided for @couldNotReachServerCheck.
  ///
  /// In en, this message translates to:
  /// **'Could not reach server: check host, port, and network connectivity.'**
  String get couldNotReachServerCheck;

  /// No description provided for @pleaseEnterAServerUrl.
  ///
  /// In en, this message translates to:
  /// **'Please enter a server URL first.'**
  String get pleaseEnterAServerUrl;

  /// No description provided for @serverUrlIsRequired.
  ///
  /// In en, this message translates to:
  /// **'Server URL is required'**
  String get serverUrlIsRequired;

  /// No description provided for @autoFilledFromHostIf.
  ///
  /// In en, this message translates to:
  /// **'Auto-filled from host if blank'**
  String get autoFilledFromHostIf;

  /// No description provided for @recommendedNativeServerSearchPagination.
  ///
  /// In en, this message translates to:
  /// **'Recommended: native server search, pagination, thumbnails & direct stream'**
  String get recommendedNativeServerSearchPagination;

  /// No description provided for @universalCompatibleWithOpenlistDav.
  ///
  /// In en, this message translates to:
  /// **'Universal: compatible with OpenList /dav, Synology/QNAP NAS, Nextcloud'**
  String get universalCompatibleWithOpenlistDav;

  /// No description provided for @detectedDavPathSwitchTo.
  ///
  /// In en, this message translates to:
  /// **'Detected /dav path — switch to WebDAV'**
  String get detectedDavPathSwitchTo;

  /// No description provided for @optionalForPublicSites.
  ///
  /// In en, this message translates to:
  /// **'Optional for public sites'**
  String get optionalForPublicSites;

  /// No description provided for @showPassword.
  ///
  /// In en, this message translates to:
  /// **'Show password'**
  String get showPassword;

  /// No description provided for @hidePassword.
  ///
  /// In en, this message translates to:
  /// **'Hide password'**
  String get hidePassword;

  /// No description provided for @advancedRootPath.
  ///
  /// In en, this message translates to:
  /// **'Advanced (Root Path)'**
  String get advancedRootPath;

  /// No description provided for @startingRootPath.
  ///
  /// In en, this message translates to:
  /// **'Starting root path'**
  String get startingRootPath;

  /// No description provided for @removeFromFavorites.
  ///
  /// In en, this message translates to:
  /// **'Remove from Favorites'**
  String get removeFromFavorites;

  /// No description provided for @favoriteFolder.
  ///
  /// In en, this message translates to:
  /// **'Favorite folder'**
  String get favoriteFolder;

  /// No description provided for @editPath.
  ///
  /// In en, this message translates to:
  /// **'Edit path'**
  String get editPath;

  /// No description provided for @actions.
  ///
  /// In en, this message translates to:
  /// **'Actions'**
  String get actions;

  /// No description provided for @passwordRequired.
  ///
  /// In en, this message translates to:
  /// **'Password required'**
  String get passwordRequired;

  /// No description provided for @directoryPassword.
  ///
  /// In en, this message translates to:
  /// **'Directory password'**
  String get directoryPassword;

  /// No description provided for @unlock.
  ///
  /// In en, this message translates to:
  /// **'Unlock'**
  String get unlock;

  /// No description provided for @local.
  ///
  /// In en, this message translates to:
  /// **'Local'**
  String get local;

  /// No description provided for @localStorage.
  ///
  /// In en, this message translates to:
  /// **'Local Storage'**
  String get localStorage;

  /// No description provided for @removeFavorite.
  ///
  /// In en, this message translates to:
  /// **'Remove favorite'**
  String get removeFavorite;

  /// No description provided for @reEnableHistoryRecordingTo.
  ///
  /// In en, this message translates to:
  /// **'Re-enable history recording to track opened files here'**
  String get reEnableHistoryRecordingTo;

  /// No description provided for @filesYouPreviewOrPlay.
  ///
  /// In en, this message translates to:
  /// **'Files you preview or play will appear here automatically'**
  String get filesYouPreviewOrPlay;

  /// No description provided for @openEnclosingFolder.
  ///
  /// In en, this message translates to:
  /// **'Open enclosing folder'**
  String get openEnclosingFolder;

  /// No description provided for @newFolderName.
  ///
  /// In en, this message translates to:
  /// **'New folder name'**
  String get newFolderName;

  /// No description provided for @moveToDestination.
  ///
  /// In en, this message translates to:
  /// **'Move to Destination'**
  String get moveToDestination;

  /// No description provided for @copyToDestination.
  ///
  /// In en, this message translates to:
  /// **'Copy to Destination'**
  String get copyToDestination;

  /// No description provided for @target.
  ///
  /// In en, this message translates to:
  /// **'Target'**
  String get target;

  /// No description provided for @moveHere.
  ///
  /// In en, this message translates to:
  /// **'Move Here'**
  String get moveHere;

  /// No description provided for @copyHere.
  ///
  /// In en, this message translates to:
  /// **'Copy Here'**
  String get copyHere;

  /// No description provided for @cloudSites.
  ///
  /// In en, this message translates to:
  /// **'Cloud Sites'**
  String get cloudSites;

  /// No description provided for @localDrives.
  ///
  /// In en, this message translates to:
  /// **'Local Drives'**
  String get localDrives;

  /// No description provided for @here.
  ///
  /// In en, this message translates to:
  /// **'Here'**
  String get here;

  /// No description provided for @readOnly.
  ///
  /// In en, this message translates to:
  /// **'Read-only'**
  String get readOnly;

  /// No description provided for @localShortLabel.
  ///
  /// In en, this message translates to:
  /// **'Local'**
  String get localShortLabel;

  /// No description provided for @current.
  ///
  /// In en, this message translates to:
  /// **'Current'**
  String get current;

  /// No description provided for @crossSite.
  ///
  /// In en, this message translates to:
  /// **'Cross-Site'**
  String get crossSite;

  /// No description provided for @readOnlyDestination.
  ///
  /// In en, this message translates to:
  /// **'Read-only destination'**
  String get readOnlyDestination;

  /// No description provided for @noSameSiteCopyPermission.
  ///
  /// In en, this message translates to:
  /// **'No same-site copy permission; pick Local or another writable site'**
  String get noSameSiteCopyPermission;

  /// No description provided for @destinationIsReadOnlyChoose.
  ///
  /// In en, this message translates to:
  /// **'Destination is read-only; choose a writable location'**
  String get destinationIsReadOnlyChoose;

  /// No description provided for @noSubfoldersHereYouCan.
  ///
  /// In en, this message translates to:
  /// **'No subfolders here — you can select this folder directly'**
  String get noSubfoldersHereYouCan;

  /// No description provided for @confirmPermanentDelete.
  ///
  /// In en, this message translates to:
  /// **'Confirm Permanent Delete'**
  String get confirmPermanentDelete;

  /// No description provided for @folderAndAllOfIts.
  ///
  /// In en, this message translates to:
  /// **'folder and all of its contents'**
  String get folderAndAllOfIts;

  /// No description provided for @file.
  ///
  /// In en, this message translates to:
  /// **'file'**
  String get file;

  /// No description provided for @permanentlyDeleteLocalThisCannot.
  ///
  /// In en, this message translates to:
  /// **'Permanently delete local {itemType} \"{name}\"? This cannot be undone.'**
  String permanentlyDeleteLocalThisCannot(String itemType, String name);

  /// No description provided for @permanentlyDeleteThisCannotBe.
  ///
  /// In en, this message translates to:
  /// **'Permanently delete {itemType} \"{name}\"? This cannot be undone.'**
  String permanentlyDeleteThisCannotBe(String itemType, String name);

  /// No description provided for @includingFolderS.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{ (including 1 folder)} other{ (including {count} folders)}}'**
  String includingFolderS(int count);

  /// No description provided for @permanentlyDeleteSelectedItemsThis.
  ///
  /// In en, this message translates to:
  /// **'Permanently delete {count} selected items{folderNote}? This cannot be undone.'**
  String permanentlyDeleteSelectedItemsThis(int count, String folderNote);

  /// No description provided for @noSitesYetAddSite.
  ///
  /// In en, this message translates to:
  /// **'No sites yet — Add Site…'**
  String get noSitesYetAddSite;

  /// No description provided for @thisDevice.
  ///
  /// In en, this message translates to:
  /// **'This Device'**
  String get thisDevice;

  /// No description provided for @browseLocalDrivesFolders.
  ///
  /// In en, this message translates to:
  /// **'Browse local drives & folders'**
  String get browseLocalDrivesFolders;

  /// No description provided for @couldNotOpenSystemShare.
  ///
  /// In en, this message translates to:
  /// **'Could not open system share sheet'**
  String get couldNotOpenSystemShare;

  /// No description provided for @shareFile.
  ///
  /// In en, this message translates to:
  /// **'Share File'**
  String get shareFile;

  /// No description provided for @webdavLinksRequireServerCredentials.
  ///
  /// In en, this message translates to:
  /// **'WebDAV links require server credentials and are not anonymous.'**
  String get webdavLinksRequireServerCredentials;

  /// No description provided for @openlistSignedDirectLinkWorks.
  ///
  /// In en, this message translates to:
  /// **'OpenList signed direct link — works across devices without login. Share responsibly.'**
  String get openlistSignedDirectLinkWorks;

  /// No description provided for @copiedShareableDirectLink.
  ///
  /// In en, this message translates to:
  /// **'Copied shareable direct link'**
  String get copiedShareableDirectLink;

  /// No description provided for @copyDirectLink.
  ///
  /// In en, this message translates to:
  /// **'Copy Direct Link'**
  String get copyDirectLink;

  /// No description provided for @shareLink.
  ///
  /// In en, this message translates to:
  /// **'Share Link'**
  String get shareLink;

  /// No description provided for @downloadAndShareFile.
  ///
  /// In en, this message translates to:
  /// **'Share File'**
  String get downloadAndShareFile;

  /// No description provided for @folderName.
  ///
  /// In en, this message translates to:
  /// **'Folder name'**
  String get folderName;

  /// No description provided for @newName.
  ///
  /// In en, this message translates to:
  /// **'New name'**
  String get newName;

  /// No description provided for @queuedTransferS.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Queued 1 transfer -> {destination}} other{Queued {count} transfers -> {destination}}}'**
  String queuedTransferS(int count, String destination);

  /// No description provided for @copiedItemSTo.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Copied 1 item to {destination} · {target}} other{Copied {count} items to {destination} · {target}}}'**
  String copiedItemSTo(int count, String destination, String target);

  /// No description provided for @movedItemSTo.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Moved 1 item to {destination} · {target}} other{Moved {count} items to {destination} · {target}}}'**
  String movedItemSTo(int count, String destination, String target);

  /// No description provided for @selectFilesToUpload.
  ///
  /// In en, this message translates to:
  /// **'Select Files to Upload'**
  String get selectFilesToUpload;

  /// No description provided for @localFilePath.
  ///
  /// In en, this message translates to:
  /// **'Local file path'**
  String get localFilePath;

  /// No description provided for @queuedFileSForUpload.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Queued 1 file for upload} other{Queued {count} files for upload}}'**
  String queuedFileSForUpload(int count);

  /// No description provided for @unlockWithPassword.
  ///
  /// In en, this message translates to:
  /// **'Unlock'**
  String get unlockWithPassword;

  /// No description provided for @cloudSitesLocalLocations.
  ///
  /// In en, this message translates to:
  /// **'{cloudCount} cloud sites · {localCount} local locations'**
  String cloudSitesLocalLocations(int cloudCount, int localCount);

  /// No description provided for @favorites.
  ///
  /// In en, this message translates to:
  /// **'{count} favorites'**
  String favorites(int count);

  /// No description provided for @recentItems.
  ///
  /// In en, this message translates to:
  /// **'{count} recent items'**
  String recentItems(int count);

  /// No description provided for @pressBackAgainToExit.
  ///
  /// In en, this message translates to:
  /// **'Press back again to exit Orbis'**
  String get pressBackAgainToExit;

  /// No description provided for @createOrUpload.
  ///
  /// In en, this message translates to:
  /// **'Create or Upload'**
  String get createOrUpload;

  /// No description provided for @l10nLibrary.
  ///
  /// In en, this message translates to:
  /// **'Library'**
  String get l10nLibrary;

  /// No description provided for @selected.
  ///
  /// In en, this message translates to:
  /// **'{count} selected'**
  String selected(int count);

  /// No description provided for @pauseHistory.
  ///
  /// In en, this message translates to:
  /// **'Pause History'**
  String get pauseHistory;

  /// No description provided for @resumeHistory.
  ///
  /// In en, this message translates to:
  /// **'Resume History'**
  String get resumeHistory;

  /// No description provided for @addCloudOfflineDownload.
  ///
  /// In en, this message translates to:
  /// **'Add Cloud Offline Download'**
  String get addCloudOfflineDownload;

  /// No description provided for @clearFinishedTasks.
  ///
  /// In en, this message translates to:
  /// **'Clear finished tasks'**
  String get clearFinishedTasks;

  /// No description provided for @sort.
  ///
  /// In en, this message translates to:
  /// **'Sort'**
  String get sort;

  /// No description provided for @removeFolderFromFavorites.
  ///
  /// In en, this message translates to:
  /// **'Remove folder from Favorites'**
  String get removeFolderFromFavorites;

  /// No description provided for @addFolderToFavorites.
  ///
  /// In en, this message translates to:
  /// **'Add folder to Favorites'**
  String get addFolderToFavorites;

  /// No description provided for @loadMore.
  ///
  /// In en, this message translates to:
  /// **'Load more'**
  String get loadMore;

  /// No description provided for @allFilesAccessRequired.
  ///
  /// In en, this message translates to:
  /// **'All Files Access Required'**
  String get allFilesAccessRequired;

  /// No description provided for @grantFullLocalStorageAccess.
  ///
  /// In en, this message translates to:
  /// **'Grant full local storage access to browse device folders and copy or move files directly with your cloud sites.'**
  String get grantFullLocalStorageAccess;

  /// No description provided for @grantAllFilesAccess.
  ///
  /// In en, this message translates to:
  /// **'Grant All Files Access'**
  String get grantAllFilesAccess;

  /// No description provided for @noServer.
  ///
  /// In en, this message translates to:
  /// **'No Server'**
  String get noServer;

  /// No description provided for @search.
  ///
  /// In en, this message translates to:
  /// **'Search: {query}'**
  String search(String query);

  /// No description provided for @media.
  ///
  /// In en, this message translates to:
  /// **'Media'**
  String get media;

  /// No description provided for @mediaTabLabel.
  ///
  /// In en, this message translates to:
  /// **'Media'**
  String get mediaTabLabel;

  /// No description provided for @all.
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get all;

  /// No description provided for @mediaOnlyFilterOnClick.
  ///
  /// In en, this message translates to:
  /// **'Media-only filter on; click to show all'**
  String get mediaOnlyFilterOnClick;

  /// No description provided for @showingAllFilesClickFor.
  ///
  /// In en, this message translates to:
  /// **'Showing all files; click for media only'**
  String get showingAllFilesClickFor;

  /// No description provided for @clear.
  ///
  /// In en, this message translates to:
  /// **'Clear'**
  String get clear;

  /// No description provided for @searchAction.
  ///
  /// In en, this message translates to:
  /// **'Search'**
  String get searchAction;

  /// No description provided for @searchLibraryAction.
  ///
  /// In en, this message translates to:
  /// **'Search'**
  String get searchLibraryAction;

  /// No description provided for @scanToPair.
  ///
  /// In en, this message translates to:
  /// **'Scan to pair'**
  String get scanToPair;

  /// No description provided for @dPadToMoveOk.
  ///
  /// In en, this message translates to:
  /// **'D-pad to move  ·  OK to open  ·  Hold OK / Menu for favorites & refresh  ·  BACK to go up'**
  String get dPadToMoveOk;

  /// No description provided for @closeSplitView.
  ///
  /// In en, this message translates to:
  /// **'Close Split View'**
  String get closeSplitView;

  /// No description provided for @toggleSplitView.
  ///
  /// In en, this message translates to:
  /// **'Toggle Split View'**
  String get toggleSplitView;

  /// No description provided for @dragToResizeNameSize.
  ///
  /// In en, this message translates to:
  /// **'Drag to resize Name/Size (double-click to reset)'**
  String get dragToResizeNameSize;

  /// No description provided for @dragToResizeSizeModified.
  ///
  /// In en, this message translates to:
  /// **'Drag to resize Size/Modified (double-click to reset)'**
  String get dragToResizeSizeModified;

  /// No description provided for @copy.
  ///
  /// In en, this message translates to:
  /// **'Copy'**
  String get copy;

  /// No description provided for @copyTo.
  ///
  /// In en, this message translates to:
  /// **'Copy to…'**
  String get copyTo;

  /// No description provided for @cut.
  ///
  /// In en, this message translates to:
  /// **'Cut'**
  String get cut;

  /// No description provided for @copyRight.
  ///
  /// In en, this message translates to:
  /// **'Copy Right'**
  String get copyRight;

  /// No description provided for @moveTo.
  ///
  /// In en, this message translates to:
  /// **'Move to…'**
  String get moveTo;

  /// No description provided for @renameF2.
  ///
  /// In en, this message translates to:
  /// **'Rename (F2)'**
  String get renameF2;

  /// No description provided for @clearSelectionEsc.
  ///
  /// In en, this message translates to:
  /// **'Clear selection (Esc)'**
  String get clearSelectionEsc;

  /// No description provided for @speedUnlimited.
  ///
  /// In en, this message translates to:
  /// **'Speed: Unlimited'**
  String get speedUnlimited;

  /// No description provided for @capS.
  ///
  /// In en, this message translates to:
  /// **'Cap: {speed}/s'**
  String capS(String speed);

  /// No description provided for @loadedOf.
  ///
  /// In en, this message translates to:
  /// **'{loaded} loaded of {total}'**
  String loadedOf(int loaded, int total);

  /// No description provided for @items.
  ///
  /// In en, this message translates to:
  /// **'{count} items'**
  String items(int count);

  /// No description provided for @selectedItemsWithDetail.
  ///
  /// In en, this message translates to:
  /// **'{count} selected{detail}'**
  String selectedItemsWithDetail(int count, String detail);

  /// No description provided for @swrCache.
  ///
  /// In en, this message translates to:
  /// **'SWR cache'**
  String get swrCache;

  /// No description provided for @active.
  ///
  /// In en, this message translates to:
  /// **'{count} active'**
  String active(int count);

  /// No description provided for @transferSpeedCap.
  ///
  /// In en, this message translates to:
  /// **'Transfer Speed Cap'**
  String get transferSpeedCap;

  /// No description provided for @unlimited.
  ///
  /// In en, this message translates to:
  /// **'Unlimited'**
  String get unlimited;

  /// No description provided for @customSpeed.
  ///
  /// In en, this message translates to:
  /// **'Custom speed…'**
  String get customSpeed;

  /// No description provided for @pasteHereMove.
  ///
  /// In en, this message translates to:
  /// **'Paste Here (Move {count})'**
  String pasteHereMove(int count);

  /// No description provided for @pasteHereCopy.
  ///
  /// In en, this message translates to:
  /// **'Paste Here (Copy {count})'**
  String pasteHereCopy(int count);

  /// No description provided for @downloadTo.
  ///
  /// In en, this message translates to:
  /// **'Download to…'**
  String get downloadTo;

  /// No description provided for @shareLinkQr.
  ///
  /// In en, this message translates to:
  /// **'Share Link / QR'**
  String get shareLinkQr;

  /// No description provided for @addToFavorites.
  ///
  /// In en, this message translates to:
  /// **'Add to Favorites'**
  String get addToFavorites;

  /// No description provided for @allLocations.
  ///
  /// In en, this message translates to:
  /// **'All Locations'**
  String get allLocations;

  /// No description provided for @browseAllConnectedCloudSites.
  ///
  /// In en, this message translates to:
  /// **'Browse all connected cloud sites and local drives in one place'**
  String get browseAllConnectedCloudSites;

  /// No description provided for @cloudSitesCount.
  ///
  /// In en, this message translates to:
  /// **'Cloud Sites ({count})'**
  String cloudSitesCount(int count);

  /// No description provided for @noCloudSitesYetConnect.
  ///
  /// In en, this message translates to:
  /// **'No cloud sites yet — connect an OpenList/WebDAV server or optionally launch the Local Cloud Aggregation Service for 40+ drives.'**
  String get noCloudSitesYetConnect;

  /// No description provided for @localCloudAggregationService.
  ///
  /// In en, this message translates to:
  /// **'Local Cloud Aggregation Service'**
  String get localCloudAggregationService;

  /// No description provided for @localDrivesCountHeader.
  ///
  /// In en, this message translates to:
  /// **'Local Drives ({count})'**
  String localDrivesCountHeader(int count);

  /// No description provided for @ro.
  ///
  /// In en, this message translates to:
  /// **'RO'**
  String get ro;

  /// No description provided for @favoritesCountHeader.
  ///
  /// In en, this message translates to:
  /// **'Favorites ({count})'**
  String favoritesCountHeader(int count);

  /// No description provided for @history.
  ///
  /// In en, this message translates to:
  /// **'History ({count})'**
  String history(int count);

  /// No description provided for @pauseHistoryShort.
  ///
  /// In en, this message translates to:
  /// **'Pause History'**
  String get pauseHistoryShort;

  /// No description provided for @resumeHistoryShort.
  ///
  /// In en, this message translates to:
  /// **'Resume History'**
  String get resumeHistoryShort;

  /// No description provided for @clearHistory.
  ///
  /// In en, this message translates to:
  /// **'Clear History'**
  String get clearHistory;

  /// No description provided for @rightClickAnyFolderOr.
  ///
  /// In en, this message translates to:
  /// **'Right-click any folder or file to star it for quick access'**
  String get rightClickAnyFolderOr;

  /// No description provided for @inspector.
  ///
  /// In en, this message translates to:
  /// **'Inspector'**
  String get inspector;

  /// No description provided for @closeInspector.
  ///
  /// In en, this message translates to:
  /// **'Close inspector'**
  String get closeInspector;

  /// No description provided for @selectAnItemToInspect.
  ///
  /// In en, this message translates to:
  /// **'Select an item to inspect details.'**
  String get selectAnItemToInspect;

  /// No description provided for @l10nType.
  ///
  /// In en, this message translates to:
  /// **'Type'**
  String get l10nType;

  /// No description provided for @path.
  ///
  /// In en, this message translates to:
  /// **'Path'**
  String get path;

  /// No description provided for @openFolder.
  ///
  /// In en, this message translates to:
  /// **'Open Folder'**
  String get openFolder;

  /// No description provided for @shareDirectLink.
  ///
  /// In en, this message translates to:
  /// **'Share Link'**
  String get shareDirectLink;

  /// No description provided for @itemsSelected.
  ///
  /// In en, this message translates to:
  /// **'{count} items selected'**
  String itemsSelected(int count);

  /// No description provided for @fileCountColumn.
  ///
  /// In en, this message translates to:
  /// **'Files'**
  String get fileCountColumn;

  /// No description provided for @folders.
  ///
  /// In en, this message translates to:
  /// **'Folders'**
  String get folders;

  /// No description provided for @totalSize.
  ///
  /// In en, this message translates to:
  /// **'Total size'**
  String get totalSize;

  /// No description provided for @batchDownloadCount.
  ///
  /// In en, this message translates to:
  /// **'Download ({count})'**
  String batchDownloadCount(int count);

  /// No description provided for @batchDeleteCount.
  ///
  /// In en, this message translates to:
  /// **'Delete ({count})'**
  String batchDeleteCount(int count);

  /// No description provided for @chooseDownloadFolder.
  ///
  /// In en, this message translates to:
  /// **'Choose Download Folder'**
  String get chooseDownloadFolder;

  /// No description provided for @queuedFileSForDownload.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Queued 1 file for download} other{Queued {count} files for download}}'**
  String queuedFileSForDownload(int count);

  /// No description provided for @saveFileAs.
  ///
  /// In en, this message translates to:
  /// **'Save File As'**
  String get saveFileAs;

  /// No description provided for @saveFileTo.
  ///
  /// In en, this message translates to:
  /// **'Save File To'**
  String get saveFileTo;

  /// No description provided for @destinationPath.
  ///
  /// In en, this message translates to:
  /// **'Destination path'**
  String get destinationPath;

  /// No description provided for @queuedDownload.
  ///
  /// In en, this message translates to:
  /// **'Queued download: {name} -> {destination}'**
  String queuedDownload(String name, String destination);

  /// No description provided for @cutItemSPressCtrl.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Cut 1 item — press Ctrl+V or paste in destination} other{Cut {count} items — press Ctrl+V or paste in destination}}'**
  String cutItemSPressCtrl(int count);

  /// No description provided for @copiedItemSPressCtrl.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Copied 1 item — press Ctrl+V or paste in destination} other{Copied {count} items — press Ctrl+V or paste in destination}}'**
  String copiedItemSPressCtrl(int count);

  /// No description provided for @queuedItemSForTransfer.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Queued 1 item for transfer} other{Queued {count} items for transfer}}'**
  String queuedItemSForTransfer(int count);

  /// No description provided for @movedItemSHere.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Moved 1 item here} other{Moved {count} items here}}'**
  String movedItemSHere(int count);

  /// No description provided for @copiedItemSHere.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Copied 1 item here} other{Copied {count} items here}}'**
  String copiedItemSHere(int count);

  /// No description provided for @queuedFileSForTransfer.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Queued 1 file for transfer} other{Queued {count} files for transfer}}'**
  String queuedFileSForTransfer(int count);

  /// No description provided for @movedItemSToRight.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Moved 1 item to right pane} other{Moved {count} items to right pane}}'**
  String movedItemSToRight(int count);

  /// No description provided for @copiedItemSToRight.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Copied 1 item to right pane} other{Copied {count} items to right pane}}'**
  String copiedItemSToRight(int count);

  /// No description provided for @customTransferSpeedLimit.
  ///
  /// In en, this message translates to:
  /// **'Custom Transfer Speed Limit'**
  String get customTransferSpeedLimit;

  /// No description provided for @limitInMbS0.
  ///
  /// In en, this message translates to:
  /// **'Limit in MB/s (0 = unlimited)'**
  String get limitInMbS0;

  /// No description provided for @copiedLocalProxyStreamUrl.
  ///
  /// In en, this message translates to:
  /// **'Copied local proxy stream URL: {name}'**
  String copiedLocalProxyStreamUrl(String name);

  /// No description provided for @noMediaServersConnectedYet.
  ///
  /// In en, this message translates to:
  /// **'No Media Servers Connected Yet'**
  String get noMediaServersConnectedYet;

  /// No description provided for @connectAnOpenlistOrWebdav.
  ///
  /// In en, this message translates to:
  /// **'Connect an OpenList or WebDAV site to browse, stream, and transfer files at full speed.'**
  String get connectAnOpenlistOrWebdav;

  /// No description provided for @addFirstSite.
  ///
  /// In en, this message translates to:
  /// **'Add First Site'**
  String get addFirstSite;

  /// No description provided for @openSetupWizard.
  ///
  /// In en, this message translates to:
  /// **'Open Setup Wizard'**
  String get openSetupWizard;

  /// No description provided for @currentFolderOrSiteIs.
  ///
  /// In en, this message translates to:
  /// **'Current folder or site is read-only'**
  String get currentFolderOrSiteIs;

  /// No description provided for @cannotPasteClipboardItemsHere.
  ///
  /// In en, this message translates to:
  /// **'Cannot paste clipboard items here'**
  String get cannotPasteClipboardItemsHere;

  /// No description provided for @backAltLeft.
  ///
  /// In en, this message translates to:
  /// **'Back (Alt+Left)'**
  String get backAltLeft;

  /// No description provided for @forwardAltRight.
  ///
  /// In en, this message translates to:
  /// **'Forward (Alt+Right)'**
  String get forwardAltRight;

  /// No description provided for @backToAllLocations.
  ///
  /// In en, this message translates to:
  /// **'All Locations'**
  String get backToAllLocations;

  /// No description provided for @allLocationsShort.
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get allLocationsShort;

  /// No description provided for @addCurrentFolderToFavorites.
  ///
  /// In en, this message translates to:
  /// **'Add folder to Favorites'**
  String get addCurrentFolderToFavorites;

  /// No description provided for @favoritesNavLabel.
  ///
  /// In en, this message translates to:
  /// **'Favorites'**
  String get favoritesNavLabel;

  /// No description provided for @recentHistory.
  ///
  /// In en, this message translates to:
  /// **'Recent History'**
  String get recentHistory;

  /// No description provided for @filterPageEnterToSearch.
  ///
  /// In en, this message translates to:
  /// **'Filter page · Enter to search all'**
  String get filterPageEnterToSearch;

  /// No description provided for @filterCurrentFolder.
  ///
  /// In en, this message translates to:
  /// **'Filter current folder…'**
  String get filterCurrentFolder;

  /// No description provided for @searchEntireServerEnter.
  ///
  /// In en, this message translates to:
  /// **'Search entire server (Enter)'**
  String get searchEntireServerEnter;

  /// No description provided for @clearSearch.
  ///
  /// In en, this message translates to:
  /// **'Clear search'**
  String get clearSearch;

  /// No description provided for @hideDotfiles.
  ///
  /// In en, this message translates to:
  /// **'Hide dotfiles'**
  String get hideDotfiles;

  /// No description provided for @showHiddenDotfiles.
  ///
  /// In en, this message translates to:
  /// **'Show hidden dotfiles'**
  String get showHiddenDotfiles;

  /// No description provided for @cloudOfflineDownload.
  ///
  /// In en, this message translates to:
  /// **'Cloud Offline Download'**
  String get cloudOfflineDownload;

  /// No description provided for @readOnlyAccount.
  ///
  /// In en, this message translates to:
  /// **'Read-only account'**
  String get readOnlyAccount;

  /// No description provided for @readOnlyCannotCreateFolder.
  ///
  /// In en, this message translates to:
  /// **'Read-only account'**
  String get readOnlyCannotCreateFolder;

  /// No description provided for @noCloudSitesYet.
  ///
  /// In en, this message translates to:
  /// **'No cloud sites yet'**
  String get noCloudSitesYet;

  /// No description provided for @localLocationsLabel.
  ///
  /// In en, this message translates to:
  /// **'Local Drives'**
  String get localLocationsLabel;

  /// No description provided for @addOrRestoreLocalFolders.
  ///
  /// In en, this message translates to:
  /// **'Add or restore local folders'**
  String get addOrRestoreLocalFolders;

  /// No description provided for @removeFromSidebar.
  ///
  /// In en, this message translates to:
  /// **'Remove from sidebar'**
  String get removeFromSidebar;

  /// No description provided for @unpin.
  ///
  /// In en, this message translates to:
  /// **'Unpin'**
  String get unpin;

  /// No description provided for @localEngineRunning.
  ///
  /// In en, this message translates to:
  /// **'Local Engine · Running'**
  String get localEngineRunning;

  /// No description provided for @localEngineStarting.
  ///
  /// In en, this message translates to:
  /// **'Local Engine · Starting…'**
  String get localEngineStarting;

  /// No description provided for @localEngineStopped.
  ///
  /// In en, this message translates to:
  /// **'Local Engine · Stopped'**
  String get localEngineStopped;

  /// No description provided for @stopLocalEngine.
  ///
  /// In en, this message translates to:
  /// **'Stop Local Engine'**
  String get stopLocalEngine;

  /// No description provided for @startLocalEngine.
  ///
  /// In en, this message translates to:
  /// **'Start Local Engine'**
  String get startLocalEngine;

  /// No description provided for @openWebuiAdminConsole.
  ///
  /// In en, this message translates to:
  /// **'Open WebUI Admin'**
  String get openWebuiAdminConsole;

  /// No description provided for @localEngineConsole.
  ///
  /// In en, this message translates to:
  /// **'Local Engine Console…'**
  String get localEngineConsole;

  /// No description provided for @removeFromSidebarTitle.
  ///
  /// In en, this message translates to:
  /// **'Remove from Sidebar'**
  String get removeFromSidebarTitle;

  /// No description provided for @pinLocalFolder.
  ///
  /// In en, this message translates to:
  /// **'Pin Local Folder…'**
  String get pinLocalFolder;

  /// No description provided for @restore.
  ///
  /// In en, this message translates to:
  /// **'Restore {label}'**
  String restore(String label);

  /// No description provided for @restoreAllDefaults.
  ///
  /// In en, this message translates to:
  /// **'Restore All Defaults'**
  String get restoreAllDefaults;

  /// No description provided for @chooseFolderToPin.
  ///
  /// In en, this message translates to:
  /// **'Choose folder to pin'**
  String get chooseFolderToPin;

  /// No description provided for @closeSplitPane.
  ///
  /// In en, this message translates to:
  /// **'Close Split View'**
  String get closeSplitPane;

  /// No description provided for @select.
  ///
  /// In en, this message translates to:
  /// **'Select'**
  String get select;

  /// No description provided for @copyLeft.
  ///
  /// In en, this message translates to:
  /// **'Copy Left'**
  String get copyLeft;

  /// No description provided for @moveLeft.
  ///
  /// In en, this message translates to:
  /// **'Move Left'**
  String get moveLeft;

  /// No description provided for @tapOnAnyFolderOr.
  ///
  /// In en, this message translates to:
  /// **'Tap ⋮ on any folder or file to star it here'**
  String get tapOnAnyFolderOr;

  /// No description provided for @reEnableHistoryRecordingFrom.
  ///
  /// In en, this message translates to:
  /// **'Re-enable history recording from the top bar'**
  String get reEnableHistoryRecordingFrom;

  /// No description provided for @tapToGrantFullStorage.
  ///
  /// In en, this message translates to:
  /// **'Tap to grant full storage access'**
  String get tapToGrantFullStorage;

  /// No description provided for @welcomeToOrbis.
  ///
  /// In en, this message translates to:
  /// **'Welcome to Orbis'**
  String get welcomeToOrbis;

  /// No description provided for @addYourFirstSite.
  ///
  /// In en, this message translates to:
  /// **'Add your first site'**
  String get addYourFirstSite;

  /// No description provided for @share.
  ///
  /// In en, this message translates to:
  /// **'Share'**
  String get share;

  /// No description provided for @l10nExternal.
  ///
  /// In en, this message translates to:
  /// **'External'**
  String get l10nExternal;

  /// No description provided for @cutItemS.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Cut 1 item} other{Cut {count} items}}'**
  String cutItemS(int count);

  /// No description provided for @copiedItemS.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Copied 1 item} other{Copied {count} items}}'**
  String copiedItemS(int count);

  /// No description provided for @paste.
  ///
  /// In en, this message translates to:
  /// **'Paste'**
  String get paste;

  /// No description provided for @activeTransfersDetail.
  ///
  /// In en, this message translates to:
  /// **'{count} active · {detail}'**
  String activeTransfersDetail(int count, String detail);

  /// No description provided for @searchMediaLibrary.
  ///
  /// In en, this message translates to:
  /// **'Search Media Library'**
  String get searchMediaLibrary;

  /// No description provided for @typeMovieOrAnimeTitle.
  ///
  /// In en, this message translates to:
  /// **'Type movie or anime title and press Enter'**
  String get typeMovieOrAnimeTitle;

  /// No description provided for @clearSearchButton.
  ///
  /// In en, this message translates to:
  /// **'Clear'**
  String get clearSearchButton;

  /// No description provided for @couldNotStartPairingServer.
  ///
  /// In en, this message translates to:
  /// **'Could not start pairing server: {error}'**
  String couldNotStartPairingServer(Object error);

  /// No description provided for @switchMediaServer.
  ///
  /// In en, this message translates to:
  /// **'Switch Media Server'**
  String get switchMediaServer;

  /// No description provided for @scanToPairWithPhone.
  ///
  /// In en, this message translates to:
  /// **'Scan to Pair with Phone'**
  String get scanToPairWithPhone;

  /// No description provided for @msg1ConnectPhoneToThe.
  ///
  /// In en, this message translates to:
  /// **'1. Connect phone to the same Wi-Fi\n2. Scan QR or open URL in browser\n3. Enter PIN to push OpenList / WebDAV config'**
  String get msg1ConnectPhoneToThe;

  /// No description provided for @oneTimePin.
  ///
  /// In en, this message translates to:
  /// **'ONE-TIME PIN'**
  String get oneTimePin;

  /// No description provided for @pressBackAgainToExitTv.
  ///
  /// In en, this message translates to:
  /// **'Press BACK again to exit Orbis'**
  String get pressBackAgainToExitTv;

  /// No description provided for @useScanToPairAbove.
  ///
  /// In en, this message translates to:
  /// **'Use \"Scan to pair\" above to add an OpenList / WebDAV site'**
  String get useScanToPairAbove;

  /// No description provided for @loadingFullDirectoryIndex.
  ///
  /// In en, this message translates to:
  /// **'Loading full directory index…'**
  String get loadingFullDirectoryIndex;

  /// No description provided for @noMediaFilesHereNon.
  ///
  /// In en, this message translates to:
  /// **'No media files here ({count} non-media files hidden)'**
  String noMediaFilesHereNon(int count);

  /// No description provided for @noItemsInThisFolder.
  ///
  /// In en, this message translates to:
  /// **'No \"{bucket}\" items in this folder'**
  String noItemsInThisFolder(String bucket);

  /// No description provided for @thisFolderIsEmpty.
  ///
  /// In en, this message translates to:
  /// **'This folder is empty'**
  String get thisFolderIsEmpty;

  /// No description provided for @scanQrToAddSite.
  ///
  /// In en, this message translates to:
  /// **'Scan QR to Add Site'**
  String get scanQrToAddSite;

  /// No description provided for @showAllFiles.
  ///
  /// In en, this message translates to:
  /// **'Show All Files'**
  String get showAllFiles;

  /// No description provided for @goUp.
  ///
  /// In en, this message translates to:
  /// **'Go Up'**
  String get goUp;

  /// No description provided for @folderBadge.
  ///
  /// In en, this message translates to:
  /// **'FOLDER'**
  String get folderBadge;

  /// No description provided for @openCardHint.
  ///
  /// In en, this message translates to:
  /// **'OPEN'**
  String get openCardHint;

  /// No description provided for @playView.
  ///
  /// In en, this message translates to:
  /// **'PLAY / VIEW'**
  String get playView;

  /// No description provided for @enterFolderToBrowse.
  ///
  /// In en, this message translates to:
  /// **'Enter folder to browse'**
  String get enterFolderToBrowse;

  /// No description provided for @continueWatching.
  ///
  /// In en, this message translates to:
  /// **'Continue Watching'**
  String get continueWatching;

  /// No description provided for @stored.
  ///
  /// In en, this message translates to:
  /// **'Stored'**
  String get stored;

  /// No description provided for @deflated.
  ///
  /// In en, this message translates to:
  /// **'Deflated'**
  String get deflated;

  /// No description provided for @method.
  ///
  /// In en, this message translates to:
  /// **'Method {methodId}'**
  String method(int methodId);

  /// No description provided for @noServerSelected.
  ///
  /// In en, this message translates to:
  /// **'No server selected'**
  String get noServerSelected;

  /// No description provided for @extractFailed.
  ///
  /// In en, this message translates to:
  /// **'Extract failed: {error}'**
  String extractFailed(Object error);

  /// No description provided for @extractedImagePreviewUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Extracted {size} (image preview unavailable)'**
  String extractedImagePreviewUnavailable(String size);

  /// No description provided for @showingFirst256KbOf.
  ///
  /// In en, this message translates to:
  /// **'Showing first 256 KB of {size}'**
  String showingFirst256KbOf(String size);

  /// No description provided for @archiveListView.
  ///
  /// In en, this message translates to:
  /// **'Archive list view'**
  String get archiveListView;

  /// No description provided for @retry.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get retry;

  /// No description provided for @page.
  ///
  /// In en, this message translates to:
  /// **'Page {pageNumber}: {name} ({size})'**
  String page(int pageNumber, String name, String size);

  /// No description provided for @localArchiveFiles.
  ///
  /// In en, this message translates to:
  /// **'Local Archive · {count} files · {size}'**
  String localArchiveFiles(int count, String size);

  /// No description provided for @onlinePeekFiles.
  ///
  /// In en, this message translates to:
  /// **'Online Peek · {count} files · {size}'**
  String onlinePeekFiles(int count, String size);

  /// No description provided for @comicMode.
  ///
  /// In en, this message translates to:
  /// **'Comic Mode'**
  String get comicMode;

  /// No description provided for @directoryIndexedUsingOnlyBandwidth.
  ///
  /// In en, this message translates to:
  /// **'Directory indexed using only {size} ({percent}% bandwidth saved — no full download).'**
  String directoryIndexedUsingOnlyBandwidth(String size, String percent);

  /// No description provided for @peek.
  ///
  /// In en, this message translates to:
  /// **'Peek'**
  String get peek;

  /// No description provided for @extract.
  ///
  /// In en, this message translates to:
  /// **'Extract'**
  String get extract;

  /// No description provided for @chapters.
  ///
  /// In en, this message translates to:
  /// **'chapters'**
  String get chapters;

  /// No description provided for @light.
  ///
  /// In en, this message translates to:
  /// **'Light'**
  String get light;

  /// No description provided for @sepia.
  ///
  /// In en, this message translates to:
  /// **'Sepia'**
  String get sepia;

  /// No description provided for @dark.
  ///
  /// In en, this message translates to:
  /// **'Dark'**
  String get dark;

  /// No description provided for @decreaseFontSize.
  ///
  /// In en, this message translates to:
  /// **'Decrease font size'**
  String get decreaseFontSize;

  /// No description provided for @increaseFontSize.
  ///
  /// In en, this message translates to:
  /// **'Increase font size'**
  String get increaseFontSize;

  /// No description provided for @tableOfContents.
  ///
  /// In en, this message translates to:
  /// **'Table of Contents'**
  String get tableOfContents;

  /// No description provided for @streamingEpubIndexViaHttp.
  ///
  /// In en, this message translates to:
  /// **'Streaming EPUB index via HTTP Range…'**
  String get streamingEpubIndexViaHttp;

  /// No description provided for @thisChapterContainsNoReadable.
  ///
  /// In en, this message translates to:
  /// **'This chapter contains no readable text.'**
  String get thisChapterContainsNoReadable;

  /// No description provided for @previous.
  ///
  /// In en, this message translates to:
  /// **'Previous'**
  String get previous;

  /// No description provided for @chPx.
  ///
  /// In en, this message translates to:
  /// **'Ch {current} / {total} · {fontSize}px'**
  String chPx(int current, int total, int fontSize);

  /// No description provided for @next.
  ///
  /// In en, this message translates to:
  /// **'Next'**
  String get next;

  /// No description provided for @previousImage.
  ///
  /// In en, this message translates to:
  /// **'Previous image'**
  String get previousImage;

  /// No description provided for @nextImage.
  ///
  /// In en, this message translates to:
  /// **'Next image'**
  String get nextImage;

  /// No description provided for @zoomOut.
  ///
  /// In en, this message translates to:
  /// **'Zoom out'**
  String get zoomOut;

  /// No description provided for @fitPage.
  ///
  /// In en, this message translates to:
  /// **'Fit page'**
  String get fitPage;

  /// No description provided for @zoomIn.
  ///
  /// In en, this message translates to:
  /// **'Zoom in'**
  String get zoomIn;

  /// No description provided for @previousPage.
  ///
  /// In en, this message translates to:
  /// **'Previous page'**
  String get previousPage;

  /// No description provided for @nextPage.
  ///
  /// In en, this message translates to:
  /// **'Next page'**
  String get nextPage;

  /// No description provided for @truncatedTo256Kb.
  ///
  /// In en, this message translates to:
  /// **'truncated to 256 KB'**
  String get truncatedTo256Kb;

  /// No description provided for @switchedToMedia3HwEngine.
  ///
  /// In en, this message translates to:
  /// **'Switched to Media3 HW Engine'**
  String get switchedToMedia3HwEngine;

  /// No description provided for @switchedToLibmpvSubtitleEngine.
  ///
  /// In en, this message translates to:
  /// **'Switched to libmpv Subtitle Engine'**
  String get switchedToLibmpvSubtitleEngine;

  /// No description provided for @muted.
  ///
  /// In en, this message translates to:
  /// **'Muted'**
  String get muted;

  /// No description provided for @volume.
  ///
  /// In en, this message translates to:
  /// **'Volume'**
  String get volume;

  /// No description provided for @noSubtitleTracks.
  ///
  /// In en, this message translates to:
  /// **'No subtitle tracks'**
  String get noSubtitleTracks;

  /// No description provided for @brightness.
  ///
  /// In en, this message translates to:
  /// **'Brightness'**
  String get brightness;

  /// No description provided for @paused.
  ///
  /// In en, this message translates to:
  /// **'Paused'**
  String get paused;

  /// No description provided for @playing.
  ///
  /// In en, this message translates to:
  /// **'Playing'**
  String get playing;

  /// No description provided for @switchingEngineResuming.
  ///
  /// In en, this message translates to:
  /// **'Switching engine & resuming…'**
  String get switchingEngineResuming;

  /// No description provided for @seekStepS.
  ///
  /// In en, this message translates to:
  /// **'Seek step: {seconds}s'**
  String seekStepS(int seconds);

  /// No description provided for @playbackError.
  ///
  /// In en, this message translates to:
  /// **'Playback error'**
  String get playbackError;

  /// No description provided for @retryPlayback.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get retryPlayback;

  /// No description provided for @more.
  ///
  /// In en, this message translates to:
  /// **'More'**
  String get more;

  /// No description provided for @previousEpisode.
  ///
  /// In en, this message translates to:
  /// **'Previous episode'**
  String get previousEpisode;

  /// No description provided for @seekBackS.
  ///
  /// In en, this message translates to:
  /// **'Seek back {seconds}s'**
  String seekBackS(int seconds);

  /// No description provided for @seekForwardS.
  ///
  /// In en, this message translates to:
  /// **'Seek forward {seconds}s'**
  String seekForwardS(int seconds);

  /// No description provided for @nextEpisode.
  ///
  /// In en, this message translates to:
  /// **'Next episode'**
  String get nextEpisode;

  /// No description provided for @hotSwitchEngineMedia3Libmpv.
  ///
  /// In en, this message translates to:
  /// **'Hot-switch engine (Media3 / libmpv, keeps position)'**
  String get hotSwitchEngineMedia3Libmpv;

  /// No description provided for @aspectRatioHwDecodeSeek.
  ///
  /// In en, this message translates to:
  /// **'Aspect Ratio / HW Decode / Seek Step'**
  String get aspectRatioHwDecodeSeek;

  /// No description provided for @unmuteM.
  ///
  /// In en, this message translates to:
  /// **'Unmute (M)'**
  String get unmuteM;

  /// No description provided for @muteM.
  ///
  /// In en, this message translates to:
  /// **'Mute (M)'**
  String get muteM;

  /// No description provided for @bluRayPgs.
  ///
  /// In en, this message translates to:
  /// **'Blu-ray PGS'**
  String get bluRayPgs;

  /// No description provided for @dvdVobsub.
  ///
  /// In en, this message translates to:
  /// **'DVD VobSub'**
  String get dvdVobsub;

  /// No description provided for @assSsa.
  ///
  /// In en, this message translates to:
  /// **'ASS/SSA'**
  String get assSsa;

  /// No description provided for @defaultAudioStream.
  ///
  /// In en, this message translates to:
  /// **'Default audio stream'**
  String get defaultAudioStream;

  /// No description provided for @aspectRatio.
  ///
  /// In en, this message translates to:
  /// **'Aspect Ratio'**
  String get aspectRatio;

  /// No description provided for @hardwareDecoding.
  ///
  /// In en, this message translates to:
  /// **'Hardware Decoding'**
  String get hardwareDecoding;

  /// No description provided for @hotSwitchEngine.
  ///
  /// In en, this message translates to:
  /// **'Hot-Switch Engine'**
  String get hotSwitchEngine;

  /// No description provided for @playbackOptions.
  ///
  /// In en, this message translates to:
  /// **'Playback Options'**
  String get playbackOptions;

  /// No description provided for @seekForwardBackStep.
  ///
  /// In en, this message translates to:
  /// **'Seek Forward / Back Step'**
  String get seekForwardBackStep;

  /// No description provided for @sidecarRunningSummary.
  ///
  /// In en, this message translates to:
  /// **'Running · {url}{extra}'**
  String sidecarRunningSummary(String url, String extra);

  /// No description provided for @installedStopped.
  ///
  /// In en, this message translates to:
  /// **'Installed · Stopped'**
  String get installedStopped;

  /// No description provided for @notInstalledOnDemand40.
  ///
  /// In en, this message translates to:
  /// **'Not installed · On-demand 40+ cloud & protocol engine'**
  String get notInstalledOnDemand40;

  /// No description provided for @localCloudServiceSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Local Cloud Aggregation Service'**
  String get localCloudServiceSubtitle;

  /// No description provided for @manageLocalService.
  ///
  /// In en, this message translates to:
  /// **'Manage Local Service'**
  String get manageLocalService;

  /// No description provided for @mount40CloudDrivesLocally.
  ///
  /// In en, this message translates to:
  /// **'Mount 40+ cloud drives locally without a separate NAS (optional if you already use a remote OpenList)'**
  String get mount40CloudDrivesLocally;

  /// No description provided for @manage.
  ///
  /// In en, this message translates to:
  /// **'Manage'**
  String get manage;

  /// No description provided for @allowLanAccessMobileTv.
  ///
  /// In en, this message translates to:
  /// **'Allow LAN Access (Mobile / TV)'**
  String get allowLanAccessMobileTv;

  /// No description provided for @playerTouchGestures.
  ///
  /// In en, this message translates to:
  /// **'Player Touch Gestures'**
  String get playerTouchGestures;

  /// No description provided for @brightnessVolumeSwipesDoubleTap.
  ///
  /// In en, this message translates to:
  /// **'Brightness/volume swipes, double-tap seek & long-press speed'**
  String get brightnessVolumeSwipesDoubleTap;

  /// No description provided for @leftVerticalSwipe.
  ///
  /// In en, this message translates to:
  /// **'Left Vertical Swipe'**
  String get leftVerticalSwipe;

  /// No description provided for @rightVerticalSwipe.
  ///
  /// In en, this message translates to:
  /// **'Right Vertical Swipe'**
  String get rightVerticalSwipe;

  /// No description provided for @doubleTapSidesToSeek.
  ///
  /// In en, this message translates to:
  /// **'Double-Tap Sides to Seek'**
  String get doubleTapSidesToSeek;

  /// No description provided for @longPressSpeedBoost.
  ///
  /// In en, this message translates to:
  /// **'Long-Press Speed Boost'**
  String get longPressSpeedBoost;

  /// No description provided for @playbackVideoEngineTuning.
  ///
  /// In en, this message translates to:
  /// **'Playback & Video Engine Tuning'**
  String get playbackVideoEngineTuning;

  /// No description provided for @stepUsedBySeekButtons.
  ///
  /// In en, this message translates to:
  /// **'Step used by seek buttons, arrow keys, and side double-taps'**
  String get stepUsedBySeekButtons;

  /// No description provided for @msg5Seconds.
  ///
  /// In en, this message translates to:
  /// **'5 seconds'**
  String get msg5Seconds;

  /// No description provided for @msg10SecondsDefault.
  ///
  /// In en, this message translates to:
  /// **'10 seconds (Default)'**
  String get msg10SecondsDefault;

  /// No description provided for @msg15Seconds.
  ///
  /// In en, this message translates to:
  /// **'15 seconds'**
  String get msg15Seconds;

  /// No description provided for @msg30Seconds.
  ///
  /// In en, this message translates to:
  /// **'30 seconds'**
  String get msg30Seconds;

  /// No description provided for @msg60Seconds.
  ///
  /// In en, this message translates to:
  /// **'60 seconds'**
  String get msg60Seconds;

  /// No description provided for @customSeconds.
  ///
  /// In en, this message translates to:
  /// **'Custom seconds…'**
  String get customSeconds;

  /// No description provided for @externalPlayerDirectStream.
  ///
  /// In en, this message translates to:
  /// **'External Player (Direct Stream)'**
  String get externalPlayerDirectStream;

  /// No description provided for @autoDetectIinaPotplayerMpv.
  ///
  /// In en, this message translates to:
  /// **'Auto-detect (IINA / PotPlayer / mpv / VLC / OS default)'**
  String get autoDetectIinaPotplayerMpv;

  /// No description provided for @auto.
  ///
  /// In en, this message translates to:
  /// **'Auto'**
  String get auto;

  /// No description provided for @selectExternalMediaPlayer.
  ///
  /// In en, this message translates to:
  /// **'Select External Media Player'**
  String get selectExternalMediaPlayer;

  /// No description provided for @choose.
  ///
  /// In en, this message translates to:
  /// **'Choose…'**
  String get choose;

  /// No description provided for @subtitlesAntiGarble.
  ///
  /// In en, this message translates to:
  /// **'Subtitles & Anti-Garble'**
  String get subtitlesAntiGarble;

  /// No description provided for @system.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get system;

  /// No description provided for @systemDefault.
  ///
  /// In en, this message translates to:
  /// **'System Default'**
  String get systemDefault;

  /// No description provided for @shortcutsCountSummary.
  ///
  /// In en, this message translates to:
  /// **'{fileManagerCount} File Manager · {playerCount} Player shortcuts (click any key to rebind)'**
  String shortcutsCountSummary(int fileManagerCount, int playerCount);

  /// No description provided for @mouseGestures.
  ///
  /// In en, this message translates to:
  /// **'Mouse Gestures'**
  String get mouseGestures;

  /// No description provided for @fileManagerShortcuts.
  ///
  /// In en, this message translates to:
  /// **'File Manager Shortcuts'**
  String get fileManagerShortcuts;

  /// No description provided for @playerShortcuts.
  ///
  /// In en, this message translates to:
  /// **'Player Shortcuts'**
  String get playerShortcuts;

  /// No description provided for @privacySecurityAbout.
  ///
  /// In en, this message translates to:
  /// **'Privacy, Security & About'**
  String get privacySecurityAbout;

  /// No description provided for @crossDeviceConfigSyncImport.
  ///
  /// In en, this message translates to:
  /// **'Cross-Device Config Sync (Import / Export)'**
  String get crossDeviceConfigSyncImport;

  /// No description provided for @exportQrJsonSiteBundle.
  ///
  /// In en, this message translates to:
  /// **'Export QR/JSON site bundle (passwords off by default) or import from another device'**
  String get exportQrJsonSiteBundle;

  /// No description provided for @runSetupWizardAgain.
  ///
  /// In en, this message translates to:
  /// **'Run Setup Wizard Again'**
  String get runSetupWizardAgain;

  /// No description provided for @walkThroughThemeSiteSetup.
  ///
  /// In en, this message translates to:
  /// **'Walk through theme, site setup, and playback presets'**
  String get walkThroughThemeSiteSetup;

  /// No description provided for @browsing.
  ///
  /// In en, this message translates to:
  /// **'Browsing'**
  String get browsing;

  /// No description provided for @msg5s.
  ///
  /// In en, this message translates to:
  /// **'5s'**
  String get msg5s;

  /// No description provided for @msg10sDefault.
  ///
  /// In en, this message translates to:
  /// **'10s (Default)'**
  String get msg10sDefault;

  /// No description provided for @msg15s.
  ///
  /// In en, this message translates to:
  /// **'15s'**
  String get msg15s;

  /// No description provided for @msg30s.
  ///
  /// In en, this message translates to:
  /// **'30s'**
  String get msg30s;

  /// No description provided for @msg60s.
  ///
  /// In en, this message translates to:
  /// **'60s'**
  String get msg60s;

  /// No description provided for @custom.
  ///
  /// In en, this message translates to:
  /// **'Custom…'**
  String get custom;

  /// No description provided for @playerGestures.
  ///
  /// In en, this message translates to:
  /// **'Player Gestures'**
  String get playerGestures;

  /// No description provided for @doubleTapLeftRightThird.
  ///
  /// In en, this message translates to:
  /// **'Double-tap left/right third to seek ±{seconds}s'**
  String doubleTapLeftRightThird(int seconds);

  /// No description provided for @advancedPlaybackTuning.
  ///
  /// In en, this message translates to:
  /// **'Advanced Playback Tuning'**
  String get advancedPlaybackTuning;

  /// No description provided for @crossDeviceConfigSyncDetail.
  ///
  /// In en, this message translates to:
  /// **'Cross-Device Config Sync'**
  String get crossDeviceConfigSyncDetail;

  /// No description provided for @newTab.
  ///
  /// In en, this message translates to:
  /// **'New Tab'**
  String get newTab;

  /// No description provided for @closeTab.
  ///
  /// In en, this message translates to:
  /// **'Close Tab'**
  String get closeTab;

  /// No description provided for @refreshFolder.
  ///
  /// In en, this message translates to:
  /// **'Refresh Folder'**
  String get refreshFolder;

  /// No description provided for @focusSearch.
  ///
  /// In en, this message translates to:
  /// **'Focus Search'**
  String get focusSearch;

  /// No description provided for @goToParentFolder.
  ///
  /// In en, this message translates to:
  /// **'Go to Parent Folder'**
  String get goToParentFolder;

  /// No description provided for @newFolderButton.
  ///
  /// In en, this message translates to:
  /// **'New Folder'**
  String get newFolderButton;

  /// No description provided for @copySelection.
  ///
  /// In en, this message translates to:
  /// **'Copy Selection'**
  String get copySelection;

  /// No description provided for @cutSelection.
  ///
  /// In en, this message translates to:
  /// **'Cut Selection'**
  String get cutSelection;

  /// No description provided for @pasteHere.
  ///
  /// In en, this message translates to:
  /// **'Paste Here'**
  String get pasteHere;

  /// No description provided for @deleteSelection.
  ///
  /// In en, this message translates to:
  /// **'Delete Selection'**
  String get deleteSelection;

  /// No description provided for @selectAllInFolder.
  ///
  /// In en, this message translates to:
  /// **'Select All'**
  String get selectAllInFolder;

  /// No description provided for @toggleListGridView.
  ///
  /// In en, this message translates to:
  /// **'Toggle List / Grid View'**
  String get toggleListGridView;

  /// No description provided for @toggleSplitViewTooltip.
  ///
  /// In en, this message translates to:
  /// **'Toggle Split View'**
  String get toggleSplitViewTooltip;

  /// No description provided for @toggleTransferQueue.
  ///
  /// In en, this message translates to:
  /// **'Toggle Transfer Queue'**
  String get toggleTransferQueue;

  /// No description provided for @toggleInspectorPane.
  ///
  /// In en, this message translates to:
  /// **'Toggle Inspector Pane'**
  String get toggleInspectorPane;

  /// No description provided for @playPause.
  ///
  /// In en, this message translates to:
  /// **'Play / Pause'**
  String get playPause;

  /// No description provided for @toggleFullscreen.
  ///
  /// In en, this message translates to:
  /// **'Toggle Fullscreen'**
  String get toggleFullscreen;

  /// No description provided for @seekBackward.
  ///
  /// In en, this message translates to:
  /// **'Seek Backward'**
  String get seekBackward;

  /// No description provided for @seekForward.
  ///
  /// In en, this message translates to:
  /// **'Seek Forward'**
  String get seekForward;

  /// No description provided for @volumeUp.
  ///
  /// In en, this message translates to:
  /// **'Volume Up'**
  String get volumeUp;

  /// No description provided for @volumeDown.
  ///
  /// In en, this message translates to:
  /// **'Volume Down'**
  String get volumeDown;

  /// No description provided for @muteUnmute.
  ///
  /// In en, this message translates to:
  /// **'Mute / Unmute'**
  String get muteUnmute;

  /// No description provided for @previousEpisodeShortcut.
  ///
  /// In en, this message translates to:
  /// **'Previous Episode'**
  String get previousEpisodeShortcut;

  /// No description provided for @nextEpisodeShortcut.
  ///
  /// In en, this message translates to:
  /// **'Next Episode'**
  String get nextEpisodeShortcut;

  /// No description provided for @decreaseSpeed.
  ///
  /// In en, this message translates to:
  /// **'Decrease Speed'**
  String get decreaseSpeed;

  /// No description provided for @increaseSpeed.
  ///
  /// In en, this message translates to:
  /// **'Increase Speed'**
  String get increaseSpeed;

  /// No description provided for @resetSpeed10x.
  ///
  /// In en, this message translates to:
  /// **'Reset Speed (1.0x)'**
  String get resetSpeed10x;

  /// No description provided for @cycleSubtitleTrack.
  ///
  /// In en, this message translates to:
  /// **'Cycle Subtitle Track'**
  String get cycleSubtitleTrack;

  /// No description provided for @cycleAspectRatio.
  ///
  /// In en, this message translates to:
  /// **'Cycle Aspect Ratio'**
  String get cycleAspectRatio;

  /// No description provided for @screenBrightness.
  ///
  /// In en, this message translates to:
  /// **'Screen Brightness'**
  String get screenBrightness;

  /// No description provided for @mediaVolume.
  ///
  /// In en, this message translates to:
  /// **'Media Volume'**
  String get mediaVolume;

  /// No description provided for @disabled.
  ///
  /// In en, this message translates to:
  /// **'Disabled'**
  String get disabled;

  /// No description provided for @customSeekStepSeconds.
  ///
  /// In en, this message translates to:
  /// **'Custom Seek Step (Seconds)'**
  String get customSeekStepSeconds;

  /// No description provided for @secondsRangeHint.
  ///
  /// In en, this message translates to:
  /// **'Seconds (1–300)'**
  String get secondsRangeHint;

  /// No description provided for @autoShort.
  ///
  /// In en, this message translates to:
  /// **'Auto'**
  String get autoShort;

  /// No description provided for @noteIsAlsoAssignedTo.
  ///
  /// In en, this message translates to:
  /// **'Note: \"{shortcut}\" is also assigned to \"{action}\"'**
  String noteIsAlsoAssignedTo(String shortcut, String action);

  /// No description provided for @chooseAppCacheDirectory.
  ///
  /// In en, this message translates to:
  /// **'Choose App Cache Directory'**
  String get chooseAppCacheDirectory;

  /// No description provided for @setAppCacheDirectory.
  ///
  /// In en, this message translates to:
  /// **'Set App Cache Directory'**
  String get setAppCacheDirectory;

  /// No description provided for @localFolderPath.
  ///
  /// In en, this message translates to:
  /// **'Local folder path'**
  String get localFolderPath;

  /// No description provided for @change.
  ///
  /// In en, this message translates to:
  /// **'Change'**
  String get change;

  /// No description provided for @resetToDefault.
  ///
  /// In en, this message translates to:
  /// **'Reset to default'**
  String get resetToDefault;

  /// No description provided for @manageCache.
  ///
  /// In en, this message translates to:
  /// **'Manage Cache'**
  String get manageCache;

  /// No description provided for @appCacheDirectory.
  ///
  /// In en, this message translates to:
  /// **'App Cache Directory'**
  String get appCacheDirectory;

  /// No description provided for @unifiedCacheForExternalApp.
  ///
  /// In en, this message translates to:
  /// **'Unified cache for external-app staging, thumbnails & preview temp files: {path}'**
  String unifiedCacheForExternalApp(String path);

  /// No description provided for @stagedFiles.
  ///
  /// In en, this message translates to:
  /// **'{count} staged files'**
  String stagedFiles(int count);

  /// No description provided for @dirCaches.
  ///
  /// In en, this message translates to:
  /// **'{count} dir caches'**
  String dirCaches(int count);

  /// No description provided for @artworkCache.
  ///
  /// In en, this message translates to:
  /// **'artwork cache'**
  String get artworkCache;

  /// No description provided for @archiveIndexes.
  ///
  /// In en, this message translates to:
  /// **'{count} archive indexes'**
  String archiveIndexes(int count);

  /// No description provided for @cleared.
  ///
  /// In en, this message translates to:
  /// **'Cleared: {summary}'**
  String cleared(String summary);

  /// No description provided for @manageAppCache.
  ///
  /// In en, this message translates to:
  /// **'Manage App Cache'**
  String get manageAppCache;

  /// No description provided for @chooseCacheTypesToClear.
  ///
  /// In en, this message translates to:
  /// **'Choose cache types to clear. Sites, favorites, history & transfers stay safe.'**
  String get chooseCacheTypesToClear;

  /// No description provided for @externalOpenPreviewStaging.
  ///
  /// In en, this message translates to:
  /// **'External-Open & Preview Staging'**
  String get externalOpenPreviewStaging;

  /// No description provided for @filesSummaryCount.
  ///
  /// In en, this message translates to:
  /// **'{count} files · {size}'**
  String filesSummaryCount(int count, String size);

  /// No description provided for @directoryListingCache.
  ///
  /// In en, this message translates to:
  /// **'Directory Listing Cache'**
  String get directoryListingCache;

  /// No description provided for @cachedDirs.
  ///
  /// In en, this message translates to:
  /// **'{count} cached dirs · {entries}'**
  String cachedDirs(int count, String entries);

  /// No description provided for @imageCoverThumbnailCache.
  ///
  /// In en, this message translates to:
  /// **'Image & Cover Thumbnail Cache'**
  String get imageCoverThumbnailCache;

  /// No description provided for @ramImgsCoversDisk.
  ///
  /// In en, this message translates to:
  /// **'RAM {imageCount} imgs ({imageSize}) · {coverCount} covers · Disk {diskSize}'**
  String ramImgsCoversDisk(
    int imageCount,
    String imageSize,
    int coverCount,
    String diskSize,
  );

  /// No description provided for @archiveIndexCache.
  ///
  /// In en, this message translates to:
  /// **'Archive & Index Cache'**
  String get archiveIndexCache;

  /// No description provided for @parsedArchiveCentralDirectories.
  ///
  /// In en, this message translates to:
  /// **'{count} parsed archive central directories'**
  String parsedArchiveCentralDirectories(int count);

  /// No description provided for @clearAll.
  ///
  /// In en, this message translates to:
  /// **'Clear All'**
  String get clearAll;

  /// No description provided for @clearing.
  ///
  /// In en, this message translates to:
  /// **'Clearing…'**
  String get clearing;

  /// No description provided for @clearSelected.
  ///
  /// In en, this message translates to:
  /// **'Clear Selected'**
  String get clearSelected;

  /// No description provided for @playback.
  ///
  /// In en, this message translates to:
  /// **'Playback'**
  String get playback;

  /// No description provided for @subtitlesAudio.
  ///
  /// In en, this message translates to:
  /// **'Subtitles & Audio'**
  String get subtitlesAudio;

  /// No description provided for @browsingLook.
  ///
  /// In en, this message translates to:
  /// **'Browsing & Look'**
  String get browsingLook;

  /// No description provided for @switchToSoftwareDecodeIf.
  ///
  /// In en, this message translates to:
  /// **'Switch to software decode if a video exhibits artifacts'**
  String get switchToSoftwareDecodeIf;

  /// No description provided for @pressOkToCycle5s.
  ///
  /// In en, this message translates to:
  /// **'Press OK to cycle: 5s / 10s / 15s / 30s / 60s'**
  String get pressOkToCycle5s;

  /// No description provided for @l10nOn.
  ///
  /// In en, this message translates to:
  /// **'On'**
  String get l10nOn;

  /// No description provided for @off.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get off;

  /// No description provided for @mediaOnlyFilterVideoAudio.
  ///
  /// In en, this message translates to:
  /// **'Media-Only Filter (Video / Audio / Photo)'**
  String get mediaOnlyFilterVideoAudio;

  /// No description provided for @hidesNfoAssSrtAnd.
  ///
  /// In en, this message translates to:
  /// **'Hides .nfo / .ass / .srt and cover sidecar clutter on TV'**
  String get hidesNfoAssSrtAnd;

  /// No description provided for @showAll.
  ///
  /// In en, this message translates to:
  /// **'Show All'**
  String get showAll;

  /// No description provided for @pressOkToCycleSystem.
  ///
  /// In en, this message translates to:
  /// **'Press OK to cycle System / Simplified Chinese / English'**
  String get pressOkToCycleSystem;

  /// No description provided for @selectivelyClearDirectoryArtworkStaging.
  ///
  /// In en, this message translates to:
  /// **'Selectively clear directory, artwork, staging & archive caches'**
  String get selectivelyClearDirectoryArtworkStaging;

  /// No description provided for @manageCacheAction.
  ///
  /// In en, this message translates to:
  /// **'Manage'**
  String get manageCacheAction;

  /// No description provided for @generateSyncQrOrImport.
  ///
  /// In en, this message translates to:
  /// **'Generate sync QR or import site config bundle'**
  String get generateSyncQrOrImport;

  /// No description provided for @l10nSync.
  ///
  /// In en, this message translates to:
  /// **'Sync'**
  String get l10nSync;

  /// No description provided for @reOpenTheWelcomeGuide.
  ///
  /// In en, this message translates to:
  /// **'Re-open the welcome guide & phone QR pairing flow'**
  String get reOpenTheWelcomeGuide;

  /// No description provided for @launch.
  ///
  /// In en, this message translates to:
  /// **'Launch'**
  String get launch;

  /// No description provided for @enterAtLeastOneDownload.
  ///
  /// In en, this message translates to:
  /// **'Enter at least one download URL (one per line).'**
  String get enterAtLeastOneDownload;

  /// No description provided for @noOfflineDownloadToolsAre.
  ///
  /// In en, this message translates to:
  /// **'No offline download tools are enabled on this OpenList server.'**
  String get noOfflineDownloadToolsAre;

  /// No description provided for @submittedCloudOfflineTaskS.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Submitted 1 cloud offline task via {tool}} other{Submitted {count} cloud offline tasks via {tool}}}'**
  String submittedCloudOfflineTaskS(int count, String tool);

  /// No description provided for @addOpenListOfflineDownload.
  ///
  /// In en, this message translates to:
  /// **'Add Cloud Offline Download'**
  String get addOpenListOfflineDownload;

  /// No description provided for @downloadUrlsOnePerLine.
  ///
  /// In en, this message translates to:
  /// **'Download URLs (one per line: HTTP / Magnet / ED2K)'**
  String get downloadUrlsOnePerLine;

  /// No description provided for @targetCloudDirectory.
  ///
  /// In en, this message translates to:
  /// **'Target Cloud Directory'**
  String get targetCloudDirectory;

  /// No description provided for @tool.
  ///
  /// In en, this message translates to:
  /// **'Tool'**
  String get tool;

  /// No description provided for @none.
  ///
  /// In en, this message translates to:
  /// **'None'**
  String get none;

  /// No description provided for @deletePolicy.
  ///
  /// In en, this message translates to:
  /// **'Delete Policy'**
  String get deletePolicy;

  /// No description provided for @deleteOnSucceed.
  ///
  /// In en, this message translates to:
  /// **'Delete on succeed'**
  String get deleteOnSucceed;

  /// No description provided for @deleteOnFail.
  ///
  /// In en, this message translates to:
  /// **'Delete on fail'**
  String get deleteOnFail;

  /// No description provided for @neverDelete.
  ///
  /// In en, this message translates to:
  /// **'Never delete'**
  String get neverDelete;

  /// No description provided for @alwaysDelete.
  ///
  /// In en, this message translates to:
  /// **'Always delete'**
  String get alwaysDelete;

  /// No description provided for @submitTask.
  ///
  /// In en, this message translates to:
  /// **'Submit Task'**
  String get submitTask;

  /// No description provided for @pending.
  ///
  /// In en, this message translates to:
  /// **'Pending'**
  String get pending;

  /// No description provided for @transferStatusRunning.
  ///
  /// In en, this message translates to:
  /// **'Running'**
  String get transferStatusRunning;

  /// No description provided for @completed.
  ///
  /// In en, this message translates to:
  /// **'Completed'**
  String get completed;

  /// No description provided for @failed.
  ///
  /// In en, this message translates to:
  /// **'Failed'**
  String get failed;

  /// No description provided for @cancelled.
  ///
  /// In en, this message translates to:
  /// **'Cancelled'**
  String get cancelled;

  /// No description provided for @sLeft.
  ///
  /// In en, this message translates to:
  /// **'{seconds}s left'**
  String sLeft(int seconds);

  /// No description provided for @mSLeft.
  ///
  /// In en, this message translates to:
  /// **'{minutes}m {seconds}s left'**
  String mSLeft(int minutes, int seconds);

  /// No description provided for @hMLeft.
  ///
  /// In en, this message translates to:
  /// **'{hours}h {minutes}m left'**
  String hMLeft(int hours, int minutes);

  /// No description provided for @localTransfersTab.
  ///
  /// In en, this message translates to:
  /// **'Local'**
  String get localTransfersTab;

  /// No description provided for @offline.
  ///
  /// In en, this message translates to:
  /// **'Offline'**
  String get offline;

  /// No description provided for @cloudOffline.
  ///
  /// In en, this message translates to:
  /// **'Cloud Offline'**
  String get cloudOffline;

  /// No description provided for @noTransfersYet.
  ///
  /// In en, this message translates to:
  /// **'No transfers yet'**
  String get noTransfersYet;

  /// No description provided for @downloadsUploadsAndCrossSite.
  ///
  /// In en, this message translates to:
  /// **'Downloads, uploads, and cross-site copies will appear here'**
  String get downloadsUploadsAndCrossSite;

  /// No description provided for @noOfflineDownloadToolsConfigured.
  ///
  /// In en, this message translates to:
  /// **'No offline download tools configured'**
  String get noOfflineDownloadToolsConfigured;

  /// No description provided for @accountLacksOfflineDownloadPermission.
  ///
  /// In en, this message translates to:
  /// **'Account lacks offline download permission'**
  String get accountLacksOfflineDownloadPermission;

  /// No description provided for @noCloudOfflineTasksYet.
  ///
  /// In en, this message translates to:
  /// **'No cloud offline tasks yet'**
  String get noCloudOfflineTasksYet;

  /// No description provided for @newOfflineTask.
  ///
  /// In en, this message translates to:
  /// **'New Offline Task'**
  String get newOfflineTask;

  /// No description provided for @canceled.
  ///
  /// In en, this message translates to:
  /// **'Canceled'**
  String get canceled;

  /// No description provided for @offlineStatusDownloading.
  ///
  /// In en, this message translates to:
  /// **'Running'**
  String get offlineStatusDownloading;

  /// No description provided for @retrying.
  ///
  /// In en, this message translates to:
  /// **'Retrying'**
  String get retrying;

  /// No description provided for @remove.
  ///
  /// In en, this message translates to:
  /// **'Remove'**
  String get remove;

  /// No description provided for @couldNotOpen.
  ///
  /// In en, this message translates to:
  /// **'Could not open: {name}'**
  String couldNotOpen(String name);

  /// No description provided for @location.
  ///
  /// In en, this message translates to:
  /// **'Location: {path}'**
  String location(String path);

  /// No description provided for @pause.
  ///
  /// In en, this message translates to:
  /// **'Pause'**
  String get pause;

  /// No description provided for @playAction.
  ///
  /// In en, this message translates to:
  /// **'Play'**
  String get playAction;

  /// No description provided for @resume.
  ///
  /// In en, this message translates to:
  /// **'Resume'**
  String get resume;

  /// No description provided for @moreActions.
  ///
  /// In en, this message translates to:
  /// **'More actions'**
  String get moreActions;

  /// No description provided for @openWithSystemApp.
  ///
  /// In en, this message translates to:
  /// **'Open with System App'**
  String get openWithSystemApp;

  /// No description provided for @showInFolder.
  ///
  /// In en, this message translates to:
  /// **'Show in Folder'**
  String get showInFolder;

  /// No description provided for @removeRecord.
  ///
  /// In en, this message translates to:
  /// **'Remove Record'**
  String get removeRecord;

  /// No description provided for @appearance.
  ///
  /// In en, this message translates to:
  /// **'Appearance'**
  String get appearance;

  /// No description provided for @connectServer.
  ///
  /// In en, this message translates to:
  /// **'Connect Server'**
  String get connectServer;

  /// No description provided for @ready.
  ///
  /// In en, this message translates to:
  /// **'Ready'**
  String get ready;

  /// No description provided for @highPerformanceOpenlistWebdavMedia.
  ///
  /// In en, this message translates to:
  /// **'High-performance OpenList & WebDAV media client'**
  String get highPerformanceOpenlistWebdavMedia;

  /// No description provided for @skipForNow.
  ///
  /// In en, this message translates to:
  /// **'Skip for now'**
  String get skipForNow;

  /// No description provided for @skip.
  ///
  /// In en, this message translates to:
  /// **'Skip'**
  String get skip;

  /// No description provided for @setUpYourAppearanceLanguage.
  ///
  /// In en, this message translates to:
  /// **'Set up your appearance, language, and first OpenList / WebDAV site in under a minute.'**
  String get setUpYourAppearanceLanguage;

  /// No description provided for @nextConnectServer.
  ///
  /// In en, this message translates to:
  /// **'Next: Connect Server'**
  String get nextConnectServer;

  /// No description provided for @wizardStepBack.
  ///
  /// In en, this message translates to:
  /// **'Back'**
  String get wizardStepBack;

  /// No description provided for @connectYourFirstSite.
  ///
  /// In en, this message translates to:
  /// **'Connect Your First Site'**
  String get connectYourFirstSite;

  /// No description provided for @later.
  ///
  /// In en, this message translates to:
  /// **'Later'**
  String get later;

  /// No description provided for @connectContinue.
  ///
  /// In en, this message translates to:
  /// **'Connect & Continue'**
  String get connectContinue;

  /// No description provided for @youReAllSet.
  ///
  /// In en, this message translates to:
  /// **'You’re All Set!'**
  String get youReAllSet;

  /// No description provided for @connectedPasswordStoredInOs.
  ///
  /// In en, this message translates to:
  /// **'Connected: {name} (password stored in OS Keychain)'**
  String connectedPasswordStoredInOs(String name);

  /// No description provided for @connectedPasswordInSessionMemory.
  ///
  /// In en, this message translates to:
  /// **'Connected: {name} (protected in session memory; OS keyring unavailable)'**
  String connectedPasswordInSessionMemory(String name);

  /// No description provided for @youCanAddOpenlistOr.
  ///
  /// In en, this message translates to:
  /// **'You can add OpenList or WebDAV servers anytime.'**
  String get youCanAddOpenlistOr;

  /// No description provided for @balanced.
  ///
  /// In en, this message translates to:
  /// **'Balanced'**
  String get balanced;

  /// No description provided for @high.
  ///
  /// In en, this message translates to:
  /// **'High'**
  String get high;

  /// No description provided for @desktopQuickShortcuts.
  ///
  /// In en, this message translates to:
  /// **'Desktop Quick Shortcuts'**
  String get desktopQuickShortcuts;

  /// No description provided for @ctrlTNewTabCtrl.
  ///
  /// In en, this message translates to:
  /// **'Ctrl+T New Tab  ·  Ctrl+F Quick Filter  ·  Space Play/Pause  ·  F Fullscreen'**
  String get ctrlTNewTabCtrl;

  /// No description provided for @startUsingOrbis.
  ///
  /// In en, this message translates to:
  /// **'Start Using Orbis'**
  String get startUsingOrbis;

  /// No description provided for @setupWizardStepProgress.
  ///
  /// In en, this message translates to:
  /// **'Setup Wizard · Step {step} of 3'**
  String setupWizardStepProgress(int step);

  /// No description provided for @skipWizard.
  ///
  /// In en, this message translates to:
  /// **'Skip'**
  String get skipWizard;

  /// No description provided for @welcomeToOrbisTv.
  ///
  /// In en, this message translates to:
  /// **'Welcome to Orbis TV'**
  String get welcomeToOrbisTv;

  /// No description provided for @streamDirectlyFromOpenlistWebdav.
  ///
  /// In en, this message translates to:
  /// **'Stream directly from OpenList & WebDAV with hardware Media3 4K HDR decoding and instant phone QR pairing.'**
  String get streamDirectlyFromOpenlistWebdav;

  /// No description provided for @nextPairWithPhone.
  ///
  /// In en, this message translates to:
  /// **'Next: Pair with Phone  →'**
  String get nextPairWithPhone;

  /// No description provided for @pressOkToCycle.
  ///
  /// In en, this message translates to:
  /// **'Press OK to cycle'**
  String get pressOkToCycle;

  /// No description provided for @scanWithPhoneToPush.
  ///
  /// In en, this message translates to:
  /// **'Scan with Phone to Push Server Config'**
  String get scanWithPhoneToPush;

  /// No description provided for @tvOnboardingPairingSteps.
  ///
  /// In en, this message translates to:
  /// **'1. Connect phone to the same Wi-Fi\n2. Scan QR or open the URL below\n3. Enter the PIN & submit — TV advances automatically!'**
  String get tvOnboardingPairingSteps;

  /// No description provided for @enterManually.
  ///
  /// In en, this message translates to:
  /// **'Enter Manually'**
  String get enterManually;

  /// No description provided for @pairLater.
  ///
  /// In en, this message translates to:
  /// **'Pair Later'**
  String get pairLater;

  /// No description provided for @connectedTo.
  ///
  /// In en, this message translates to:
  /// **'Connected to \"{name}\"'**
  String connectedTo(String name);

  /// No description provided for @orbisTvIsReady.
  ///
  /// In en, this message translates to:
  /// **'Orbis TV Is Ready'**
  String get orbisTvIsReady;

  /// No description provided for @dPadToBrowseOk.
  ///
  /// In en, this message translates to:
  /// **'D-pad to browse · OK to play with hardware decode · BACK to go up (double-back to exit)'**
  String get dPadToBrowseOk;

  /// No description provided for @launchMediaLibrary.
  ///
  /// In en, this message translates to:
  /// **'Launch Media Library'**
  String get launchMediaLibrary;

  /// No description provided for @localOpenlist.
  ///
  /// In en, this message translates to:
  /// **'Local OpenList'**
  String get localOpenlist;

  /// No description provided for @permissionDeniedThisAccountDoes.
  ///
  /// In en, this message translates to:
  /// **'Permission denied — you do not have access to this folder or operation.'**
  String get permissionDeniedThisAccountDoes;

  /// No description provided for @anItemWithTheSame.
  ///
  /// In en, this message translates to:
  /// **'An item with the same name already exists at the destination.'**
  String get anItemWithTheSame;

  /// No description provided for @authenticationFailedOrSessionExpired.
  ///
  /// In en, this message translates to:
  /// **'Authentication failed or session expired. Check your site credentials.'**
  String get authenticationFailedOrSessionExpired;

  /// No description provided for @thisFolderIsPasswordProtected.
  ///
  /// In en, this message translates to:
  /// **'This folder is password-protected.'**
  String get thisFolderIsPasswordProtected;

  /// No description provided for @itemNotFoundItMay.
  ///
  /// In en, this message translates to:
  /// **'Item not found — it may have been moved or deleted.'**
  String get itemNotFoundItMay;

  /// No description provided for @rateLimitedByServerHttp.
  ///
  /// In en, this message translates to:
  /// **'Rate limited by server (HTTP 429). Please retry shortly.'**
  String get rateLimitedByServerHttp;

  /// No description provided for @thisOperationIsNotSupported.
  ///
  /// In en, this message translates to:
  /// **'This operation is not supported by the active storage backend.'**
  String get thisOperationIsNotSupported;

  /// No description provided for @uploadRejectedFileExceedsServer.
  ///
  /// In en, this message translates to:
  /// **'Upload rejected: file exceeds server or proxy size limit (HTTP 413).'**
  String get uploadRejectedFileExceedsServer;

  /// No description provided for @uploadTimedOutAtReverse.
  ///
  /// In en, this message translates to:
  /// **'Upload timed out at reverse proxy (HTTP 524).'**
  String get uploadTimedOutAtReverse;

  /// No description provided for @webdavServerReturnedHttp500.
  ///
  /// In en, this message translates to:
  /// **'WebDAV server returned HTTP 500. If this backend is OpenList, switch to the native OpenList protocol.'**
  String get webdavServerReturnedHttp500;

  /// No description provided for @networkConnectionFailedOrTimed.
  ///
  /// In en, this message translates to:
  /// **'Network connection failed or timed out. Check your server URL and connectivity.'**
  String get networkConnectionFailedOrTimed;

  /// No description provided for @operationFailedPleaseRetry.
  ///
  /// In en, this message translates to:
  /// **'Operation failed. Please retry.'**
  String get operationFailedPleaseRetry;

  /// No description provided for @couldNotOpenWithA.
  ///
  /// In en, this message translates to:
  /// **'Could not open {name} with a native app'**
  String couldNotOpenWithA(String name);

  /// No description provided for @launchingExternalPlayerWithDirect.
  ///
  /// In en, this message translates to:
  /// **'Launching external player with direct link (+{count} companion tracks)…'**
  String launchingExternalPlayerWithDirect(int count);

  /// No description provided for @passingDirectStreamLinkTo.
  ///
  /// In en, this message translates to:
  /// **'Passing direct stream link to external player…'**
  String get passingDirectStreamLinkTo;

  /// No description provided for @couldNotLaunchAnExternal.
  ///
  /// In en, this message translates to:
  /// **'Could not launch an external player automatically. Copy the direct link or pick an option below.'**
  String get couldNotLaunchAnExternal;

  /// No description provided for @thisStreamRequiresAuthenticationRaw.
  ///
  /// In en, this message translates to:
  /// **'This {protocol} stream requires authentication; raw URLs typically return 401 in external players.'**
  String thisStreamRequiresAuthenticationRaw(String protocol);

  /// No description provided for @thisStreamRequiresCustomHttp.
  ///
  /// In en, this message translates to:
  /// **'This stream requires custom HTTP headers and may return 403 if opened directly.'**
  String get thisStreamRequiresCustomHttp;

  /// No description provided for @largeFileExternalOpen.
  ///
  /// In en, this message translates to:
  /// **'Large File External Open'**
  String get largeFileExternalOpen;

  /// No description provided for @isNonStreamingFilesMust.
  ///
  /// In en, this message translates to:
  /// **'\"{name}\" is {size}. Non-streaming files must be downloaded into local cache before opening in a native app. Continue?'**
  String isNonStreamingFilesMust(String name, String size);

  /// No description provided for @copyLink.
  ///
  /// In en, this message translates to:
  /// **'Copy Link'**
  String get copyLink;

  /// No description provided for @downloadOpen.
  ///
  /// In en, this message translates to:
  /// **'Download & Open'**
  String get downloadOpen;

  /// No description provided for @openInExternalPlayer.
  ///
  /// In en, this message translates to:
  /// **'Open in External Player'**
  String get openInExternalPlayer;

  /// No description provided for @onDesktopYouCanStream.
  ///
  /// In en, this message translates to:
  /// **'On Desktop you can stream via Orbis local keep-alive proxy (instant playback without downloading; keep Orbis open while watching).'**
  String get onDesktopYouCanStream;

  /// No description provided for @copyDirectUrl.
  ///
  /// In en, this message translates to:
  /// **'Copy Direct URL'**
  String get copyDirectUrl;

  /// No description provided for @streamViaLocalProxy.
  ///
  /// In en, this message translates to:
  /// **'Stream via Local Proxy'**
  String get streamViaLocalProxy;

  /// No description provided for @tryDirectAnyway.
  ///
  /// In en, this message translates to:
  /// **'Try Direct Anyway'**
  String get tryDirectAnyway;

  /// No description provided for @downloadAndOpenWithSize.
  ///
  /// In en, this message translates to:
  /// **'Download & Open{sizeSuffix}'**
  String downloadAndOpenWithSize(String sizeSuffix);

  /// No description provided for @couldNotLaunchExternalPlayer.
  ///
  /// In en, this message translates to:
  /// **'Could not launch external player'**
  String get couldNotLaunchExternalPlayer;

  /// No description provided for @couldNotLaunchExternalPlayerShort.
  ///
  /// In en, this message translates to:
  /// **'Could not launch external player'**
  String get couldNotLaunchExternalPlayerShort;

  /// No description provided for @cachingSeeTransfersWillOpen.
  ///
  /// In en, this message translates to:
  /// **'Caching {name} (see Transfers), will open when ready…'**
  String cachingSeeTransfersWillOpen(String name);

  /// No description provided for @couldNotOpenInA.
  ///
  /// In en, this message translates to:
  /// **'Could not open {name} in a native app'**
  String couldNotOpenInA(String name);

  /// No description provided for @seekBackwardSeconds.
  ///
  /// In en, this message translates to:
  /// **'Seek backward {seconds} seconds'**
  String seekBackwardSeconds(Object seconds);

  /// No description provided for @seekForwardSeconds.
  ///
  /// In en, this message translates to:
  /// **'Seek forward {seconds} seconds'**
  String seekForwardSeconds(Object seconds);

  /// No description provided for @resetZoomAction.
  ///
  /// In en, this message translates to:
  /// **'Reset zoom'**
  String get resetZoomAction;

  /// No description provided for @zoomInAction.
  ///
  /// In en, this message translates to:
  /// **'Zoom in'**
  String get zoomInAction;

  /// No description provided for @zoomOutAction.
  ///
  /// In en, this message translates to:
  /// **'Zoom out'**
  String get zoomOutAction;

  /// No description provided for @downloadImageAction.
  ///
  /// In en, this message translates to:
  /// **'Download image'**
  String get downloadImageAction;

  /// No description provided for @shareImageAction.
  ///
  /// In en, this message translates to:
  /// **'Open / Share externally'**
  String get shareImageAction;

  /// No description provided for @media3HwdecAuto.
  ///
  /// In en, this message translates to:
  /// **'Auto Hardware (Recommended)'**
  String get media3HwdecAuto;

  /// No description provided for @media3HwdecSw.
  ///
  /// In en, this message translates to:
  /// **'Software (FFmpeg)'**
  String get media3HwdecSw;

  /// No description provided for @media3HdrAuto.
  ///
  /// In en, this message translates to:
  /// **'Auto (Native HDR / HW Map)'**
  String get media3HdrAuto;

  /// No description provided for @media3HdrForce.
  ///
  /// In en, this message translates to:
  /// **'Force SDR / GL Tone-Map'**
  String get media3HdrForce;

  /// No description provided for @media3HdrSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Auto uses native HDR, Android 12+ HW SDR, or TV VOP; use Force GL for washed-out Android 10–11 SDR displays'**
  String get media3HdrSubtitle;

  /// No description provided for @media3EngineSummary.
  ///
  /// In en, this message translates to:
  /// **'Android uses the unified Media3 + NextLib engine: native 4K HDR hardware decode, TrueHD/DTS audio, libass styled ASS subtitles & live offset.'**
  String get media3EngineSummary;

  /// No description provided for @androidSubtitlesAutoHint.
  ///
  /// In en, this message translates to:
  /// **'Auto UTF-8 / GBK / Big5 / Shift-JIS transcoding & native libass .ass subtitle rendering'**
  String get androidSubtitlesAutoHint;

  /// No description provided for @pressOkToCycleSubtitlePos.
  ///
  /// In en, this message translates to:
  /// **'Press OK to cycle vertical position (85% / 90% / 95% / 100%)'**
  String get pressOkToCycleSubtitlePos;

  /// No description provided for @externalPlayerSyncProgressTitle.
  ///
  /// In en, this message translates to:
  /// **'External Player Progress Sync'**
  String get externalPlayerSyncProgressTitle;

  /// No description provided for @externalPlayerSyncProgressSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Auto-sync resume position when returning from MX / Nova / mpv / VLC'**
  String get externalPlayerSyncProgressSubtitle;

  /// No description provided for @syncedExternalProgress.
  ///
  /// In en, this message translates to:
  /// **'Synced external progress {time}'**
  String syncedExternalProgress(Object time);

  /// No description provided for @syncedExternalCompleted.
  ///
  /// In en, this message translates to:
  /// **'Marked completed from external player'**
  String get syncedExternalCompleted;

  /// No description provided for @playbackErrorFormatTitle.
  ///
  /// In en, this message translates to:
  /// **'Format or codec not supported by built-in player'**
  String get playbackErrorFormatTitle;

  /// No description provided for @playbackErrorFormatHint.
  ///
  /// In en, this message translates to:
  /// **'Open in an external player (Kodi / Nova / MX / mpv / VLC) for full codec support.'**
  String get playbackErrorFormatHint;

  /// No description provided for @playbackErrorNetworkTitle.
  ///
  /// In en, this message translates to:
  /// **'Playback interrupted or network error'**
  String get playbackErrorNetworkTitle;

  /// No description provided for @playbackErrorNetworkHint.
  ///
  /// In en, this message translates to:
  /// **'Check network or server connectivity and retry, or try an external player.'**
  String get playbackErrorNetworkHint;

  /// No description provided for @anomalyVideoUnsupported.
  ///
  /// In en, this message translates to:
  /// **'Video codec unsupported by built-in decoder (screen may stay black)'**
  String get anomalyVideoUnsupported;

  /// No description provided for @anomalyVideoUnsupportedCodec.
  ///
  /// In en, this message translates to:
  /// **'Video codec ({codec}) is not supported by built-in decoder'**
  String anomalyVideoUnsupportedCodec(Object codec);

  /// No description provided for @anomalyAudioUnsupported.
  ///
  /// In en, this message translates to:
  /// **'Audio codec unsupported by built-in decoder (playback may be muted)'**
  String get anomalyAudioUnsupported;

  /// No description provided for @anomalyAudioUnsupportedCodec.
  ///
  /// In en, this message translates to:
  /// **'Audio codec ({codec}) is not supported by built-in decoder'**
  String anomalyAudioUnsupportedCodec(Object codec);

  /// No description provided for @anomalyVideoNoFirstFrame.
  ///
  /// In en, this message translates to:
  /// **'Playback is running without video frames (possible decode stall)'**
  String get anomalyVideoNoFirstFrame;

  /// No description provided for @anomalyGenericHint.
  ///
  /// In en, this message translates to:
  /// **'Playback anomaly detected — try an external player'**
  String get anomalyGenericHint;

  /// No description provided for @dismissAction.
  ///
  /// In en, this message translates to:
  /// **'Dismiss'**
  String get dismissAction;

  /// No description provided for @uploadFolder.
  ///
  /// In en, this message translates to:
  /// **'Upload Folder'**
  String get uploadFolder;

  /// No description provided for @selectFolderToUpload.
  ///
  /// In en, this message translates to:
  /// **'Select folder to upload'**
  String get selectFolderToUpload;

  /// No description provided for @queuedFolderForUpload.
  ///
  /// In en, this message translates to:
  /// **'Queued folder \"{name}\" for upload'**
  String queuedFolderForUpload(Object name);

  /// No description provided for @sortOrderTooltip.
  ///
  /// In en, this message translates to:
  /// **'Sort order'**
  String get sortOrderTooltip;

  /// No description provided for @media3BufferSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Android Media3 caps in-memory video buffer at 48 MB to prevent OOM on 32-bit TVs'**
  String get media3BufferSubtitle;

  /// No description provided for @subtitleAppearanceTitle.
  ///
  /// In en, this message translates to:
  /// **'Subtitle Appearance'**
  String get subtitleAppearanceTitle;

  /// No description provided for @subtitleTextOnlyNote.
  ///
  /// In en, this message translates to:
  /// **'Scale & vertical position apply to SRT/VTT text subtitles; libass & Blu-ray PGS keep native styling'**
  String get subtitleTextOnlyNote;

  /// No description provided for @appCacheTitle.
  ///
  /// In en, this message translates to:
  /// **'App Cache'**
  String get appCacheTitle;

  /// No description provided for @appCacheMobileSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Inspect and selectively clear directory cache, artwork, archive indexes & temp files'**
  String get appCacheMobileSubtitle;

  /// No description provided for @uploadInsufficientSpace.
  ///
  /// In en, this message translates to:
  /// **'Not enough free storage space to stage the selected file for upload'**
  String get uploadInsufficientSpace;

  /// No description provided for @conflictDialogTitle.
  ///
  /// In en, this message translates to:
  /// **'Name Conflict ({current} / {total})'**
  String conflictDialogTitle(Object current, Object total);

  /// No description provided for @conflictExistsSubtitle.
  ///
  /// In en, this message translates to:
  /// **'\"{name}\" already exists in the destination'**
  String conflictExistsSubtitle(Object name);

  /// No description provided for @conflictSourceLabel.
  ///
  /// In en, this message translates to:
  /// **'Source'**
  String get conflictSourceLabel;

  /// No description provided for @conflictExistingLabel.
  ///
  /// In en, this message translates to:
  /// **'Existing'**
  String get conflictExistingLabel;

  /// No description provided for @conflictFolderOverwriteWarn.
  ///
  /// In en, this message translates to:
  /// **'Replacing will overwrite the existing destination folder and all of its contents'**
  String get conflictFolderOverwriteWarn;

  /// No description provided for @conflictSameLocationHint.
  ///
  /// In en, this message translates to:
  /// **'Source and destination are the same folder; overwrite is disabled to prevent data loss'**
  String get conflictSameLocationHint;

  /// No description provided for @conflictKeepBothPreview.
  ///
  /// In en, this message translates to:
  /// **'Keep both will save as: {name}'**
  String conflictKeepBothPreview(Object name);

  /// No description provided for @conflictApplyToRemaining.
  ///
  /// In en, this message translates to:
  /// **'Apply this choice to all {count} remaining conflicts'**
  String conflictApplyToRemaining(Object count);

  /// No description provided for @conflictKeepBoth.
  ///
  /// In en, this message translates to:
  /// **'Keep both'**
  String get conflictKeepBoth;

  /// No description provided for @conflictOverwrite.
  ///
  /// In en, this message translates to:
  /// **'Overwrite'**
  String get conflictOverwrite;

  /// No description provided for @conflictReplaceFolder.
  ///
  /// In en, this message translates to:
  /// **'Replace folder'**
  String get conflictReplaceFolder;

  /// No description provided for @conflictAllSkipped.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Skipped 1 conflicting item} other{Skipped all {count} conflicting items}}'**
  String conflictAllSkipped(int count);

  /// No description provided for @moveRight.
  ///
  /// In en, this message translates to:
  /// **'Move Right'**
  String get moveRight;

  /// No description provided for @copyToLeftPane.
  ///
  /// In en, this message translates to:
  /// **'Copy to left pane'**
  String get copyToLeftPane;

  /// No description provided for @moveToLeftPane.
  ///
  /// In en, this message translates to:
  /// **'Move to left pane'**
  String get moveToLeftPane;

  /// No description provided for @copyToRightPane.
  ///
  /// In en, this message translates to:
  /// **'Copy to right pane'**
  String get copyToRightPane;

  /// No description provided for @moveToRightPane.
  ///
  /// In en, this message translates to:
  /// **'Move to right pane'**
  String get moveToRightPane;

  /// No description provided for @twoFactorRequiredTitle.
  ///
  /// In en, this message translates to:
  /// **'Two-Factor Authentication (2FA)'**
  String get twoFactorRequiredTitle;

  /// No description provided for @twoFactorRequiredError.
  ///
  /// In en, this message translates to:
  /// **'Two-factor authentication required. Enter the 6-digit code from your authenticator app.'**
  String get twoFactorRequiredError;

  /// No description provided for @twoFactorCodeLabel.
  ///
  /// In en, this message translates to:
  /// **'2FA Verification Code'**
  String get twoFactorCodeLabel;

  /// No description provided for @twoFactorCodeHint.
  ///
  /// In en, this message translates to:
  /// **'6-digit code'**
  String get twoFactorCodeHint;

  /// No description provided for @twoFactorEnterCodePrompt.
  ///
  /// In en, this message translates to:
  /// **'\"{site}\" requires two-factor verification or its session expired. Enter the 6-digit code from your authenticator app:'**
  String twoFactorEnterCodePrompt(Object site);

  /// No description provided for @twoFactorInvalidCode.
  ///
  /// In en, this message translates to:
  /// **'Invalid or expired verification code. Please try again.'**
  String get twoFactorInvalidCode;

  /// No description provided for @twoFactorVerify.
  ///
  /// In en, this message translates to:
  /// **'Verify & Sign In'**
  String get twoFactorVerify;

  /// No description provided for @twoFactorVerifying.
  ///
  /// In en, this message translates to:
  /// **'Verifying…'**
  String get twoFactorVerifying;

  /// No description provided for @twoFactorTotpSecretLabel.
  ///
  /// In en, this message translates to:
  /// **'Auto-2FA Secret (TOTP, Optional)'**
  String get twoFactorTotpSecretLabel;

  /// No description provided for @twoFactorTotpSecretHint.
  ///
  /// In en, this message translates to:
  /// **'Base32 key or otpauth:// URI; leave empty to enter 6-digit codes manually'**
  String get twoFactorTotpSecretHint;

  /// No description provided for @twoFactorFormPrompt.
  ///
  /// In en, this message translates to:
  /// **'This account requires 2FA. Enter the 6-digit code from your authenticator app to test or save.'**
  String get twoFactorFormPrompt;

  /// No description provided for @reorderSites.
  ///
  /// In en, this message translates to:
  /// **'Reorder'**
  String get reorderSites;

  /// No description provided for @doneReordering.
  ///
  /// In en, this message translates to:
  /// **'Done'**
  String get doneReordering;

  /// No description provided for @dragToReorderSites.
  ///
  /// In en, this message translates to:
  /// **'Drag handles on the right to reorder sites'**
  String get dragToReorderSites;

  /// No description provided for @setAsStartupLocation.
  ///
  /// In en, this message translates to:
  /// **'Set as startup location'**
  String get setAsStartupLocation;

  /// No description provided for @startupLocationBadge.
  ///
  /// In en, this message translates to:
  /// **'Startup'**
  String get startupLocationBadge;

  /// No description provided for @startupLocationUpdated.
  ///
  /// In en, this message translates to:
  /// **'Set \"{name}\" as startup location'**
  String startupLocationUpdated(Object name);

  /// No description provided for @externalVolume.
  ///
  /// In en, this message translates to:
  /// **'External Volume'**
  String get externalVolume;

  /// No description provided for @permissionRequiredBadge.
  ///
  /// In en, this message translates to:
  /// **'Permission'**
  String get permissionRequiredBadge;

  /// No description provided for @emptySitesHomeSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Connect an OpenList or WebDAV site to manage cloud and local files in one place.'**
  String get emptySitesHomeSubtitle;

  /// No description provided for @moveUp.
  ///
  /// In en, this message translates to:
  /// **'Move up'**
  String get moveUp;

  /// No description provided for @moveDown.
  ///
  /// In en, this message translates to:
  /// **'Move down'**
  String get moveDown;

  /// No description provided for @startupLocationTitle.
  ///
  /// In en, this message translates to:
  /// **'Startup Location'**
  String get startupLocationTitle;

  /// No description provided for @startupModeHome.
  ///
  /// In en, this message translates to:
  /// **'Files Home (Recommended)'**
  String get startupModeHome;

  /// No description provided for @startupModeHomeDesc.
  ///
  /// In en, this message translates to:
  /// **'Show Local Storage and Sites overview on every launch'**
  String get startupModeHomeDesc;

  /// No description provided for @startupModeLastVisited.
  ///
  /// In en, this message translates to:
  /// **'Last Visited Location'**
  String get startupModeLastVisited;

  /// No description provided for @startupModeLastVisitedDesc.
  ///
  /// In en, this message translates to:
  /// **'Resume the last browsed storage and folder'**
  String get startupModeLastVisitedDesc;

  /// No description provided for @startupModeSpecific.
  ///
  /// In en, this message translates to:
  /// **'Specific Location'**
  String get startupModeSpecific;

  /// No description provided for @startupModeSpecificDesc.
  ///
  /// In en, this message translates to:
  /// **'Open a chosen local folder or remote site on launch'**
  String get startupModeSpecificDesc;

  /// No description provided for @startupTargetLabel.
  ///
  /// In en, this message translates to:
  /// **'Selected Startup Location'**
  String get startupTargetLabel;

  /// No description provided for @chooseStartupLocation.
  ///
  /// In en, this message translates to:
  /// **'Choose Startup Location'**
  String get chooseStartupLocation;

  /// No description provided for @startupTargetNotSet.
  ///
  /// In en, this message translates to:
  /// **'Not set — tap to choose'**
  String get startupTargetNotSet;

  /// No description provided for @storageUsageSummary.
  ///
  /// In en, this message translates to:
  /// **'{used} used / {total} total · {free} free'**
  String storageUsageSummary(Object used, Object total, Object free);

  /// No description provided for @storageUsageAggregated.
  ///
  /// In en, this message translates to:
  /// **'{used} used / {total} total ({count} mounts)'**
  String storageUsageAggregated(Object used, Object total, Object count);

  /// No description provided for @tvManageSitesSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Use Left/Right to switch, edit, or delete a site'**
  String get tvManageSitesSubtitle;

  /// No description provided for @tvAddSiteManually.
  ///
  /// In en, this message translates to:
  /// **'Add Manually'**
  String get tvAddSiteManually;

  /// No description provided for @tvConfirmDeleteSiteTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete Site'**
  String get tvConfirmDeleteSiteTitle;

  /// No description provided for @tvConfirmDeleteSiteBody.
  ///
  /// In en, this message translates to:
  /// **'Delete \"{name}\"? Saved credentials, 2FA sessions, and local directory caches for this site will also be cleared.'**
  String tvConfirmDeleteSiteBody(Object name);

  /// No description provided for @tvPinFocusedItem.
  ///
  /// In en, this message translates to:
  /// **'Favorite \"{name}\"'**
  String tvPinFocusedItem(Object name);

  /// No description provided for @tvUnpinFocusedItem.
  ///
  /// In en, this message translates to:
  /// **'Unfavorite \"{name}\"'**
  String tvUnpinFocusedItem(Object name);

  /// No description provided for @tvPinCurrentFolder.
  ///
  /// In en, this message translates to:
  /// **'Favorite current folder \"{name}\"'**
  String tvPinCurrentFolder(Object name);

  /// No description provided for @tvUnpinCurrentFolder.
  ///
  /// In en, this message translates to:
  /// **'Unfavorite current folder \"{name}\"'**
  String tvUnpinCurrentFolder(Object name);

  /// No description provided for @tvRefreshFolderAndCovers.
  ///
  /// In en, this message translates to:
  /// **'Refresh Folder & Covers'**
  String get tvRefreshFolderAndCovers;

  /// No description provided for @tvAddedToFavorites.
  ///
  /// In en, this message translates to:
  /// **'Added to Favorites: {name}'**
  String tvAddedToFavorites(Object name);

  /// No description provided for @tvRemovedFromFavorites.
  ///
  /// In en, this message translates to:
  /// **'Removed from Favorites: {name}'**
  String tvRemovedFromFavorites(Object name);

  /// No description provided for @tvFavoritesEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'Hold OK (or press Menu) on any poster card, or favorite the current folder above.'**
  String get tvFavoritesEmptyHint;

  /// No description provided for @tvContinueAndFavorites.
  ///
  /// In en, this message translates to:
  /// **'Continue Watching · Favorites'**
  String get tvContinueAndFavorites;

  /// No description provided for @tvFormHintLegend.
  ///
  /// In en, this message translates to:
  /// **'D-pad to move · OK to edit · Back to exit edit'**
  String get tvFormHintLegend;

  /// No description provided for @tvPressOkToEdit.
  ///
  /// In en, this message translates to:
  /// **'OK to edit'**
  String get tvPressOkToEdit;

  /// No description provided for @tvPressBackWhenDone.
  ///
  /// In en, this message translates to:
  /// **'Back when done'**
  String get tvPressBackWhenDone;

  /// No description provided for @invalidServerUrl.
  ///
  /// In en, this message translates to:
  /// **'Please enter a valid http:// or https:// server address.'**
  String get invalidServerUrl;

  /// No description provided for @localFilePathLabel.
  ///
  /// In en, this message translates to:
  /// **'Local device file path'**
  String get localFilePathLabel;

  /// No description provided for @siteRemovedBadge.
  ///
  /// In en, this message translates to:
  /// **'Site removed'**
  String get siteRemovedBadge;

  /// No description provided for @siteRemovedCannotOpen.
  ///
  /// In en, this message translates to:
  /// **'This site has been removed and can no longer be opened.'**
  String get siteRemovedCannotOpen;

  /// No description provided for @pdfPasswordPromptTitle.
  ///
  /// In en, this message translates to:
  /// **'Encrypted PDF'**
  String get pdfPasswordPromptTitle;

  /// No description provided for @pdfPasswordPromptHint.
  ///
  /// In en, this message translates to:
  /// **'Enter PDF password'**
  String get pdfPasswordPromptHint;

  /// No description provided for @archiveBinaryEntryNotice.
  ///
  /// In en, this message translates to:
  /// **'Binary file ({size}) cannot be previewed as plain text.'**
  String archiveBinaryEntryNotice(Object size);

  /// No description provided for @tapToShowControls.
  ///
  /// In en, this message translates to:
  /// **'Show playback controls'**
  String get tapToShowControls;

  /// No description provided for @qrCodeSemanticLabel.
  ///
  /// In en, this message translates to:
  /// **'Configuration QR code'**
  String get qrCodeSemanticLabel;

  /// No description provided for @sortAscending.
  ///
  /// In en, this message translates to:
  /// **'Ascending'**
  String get sortAscending;

  /// No description provided for @sortDescending.
  ///
  /// In en, this message translates to:
  /// **'Descending'**
  String get sortDescending;

  /// No description provided for @verifyTwoFactorAction.
  ///
  /// In en, this message translates to:
  /// **'Verify 2FA'**
  String get verifyTwoFactorAction;

  /// No description provided for @noSavedAdminPasswordHint.
  ///
  /// In en, this message translates to:
  /// **'No saved admin password available to embed.'**
  String get noSavedAdminPasswordHint;

  /// No description provided for @tvUnsupportedLocalSiteNotice.
  ///
  /// In en, this message translates to:
  /// **'Local storage favorites from another device cannot be opened on TV.'**
  String get tvUnsupportedLocalSiteNotice;

  /// No description provided for @editAction.
  ///
  /// In en, this message translates to:
  /// **'Edit'**
  String get editAction;

  /// No description provided for @noOpenListSiteYet.
  ///
  /// In en, this message translates to:
  /// **'No OpenList site yet'**
  String get noOpenListSiteYet;

  /// No description provided for @noOpenListSiteOfflineHint.
  ///
  /// In en, this message translates to:
  /// **'Add an OpenList site to view and manage cloud offline download tasks here.'**
  String get noOpenListSiteOfflineHint;

  /// No description provided for @noServerSelectedError.
  ///
  /// In en, this message translates to:
  /// **'No server selected'**
  String get noServerSelectedError;

  /// No description provided for @failedToLoadImage.
  ///
  /// In en, this message translates to:
  /// **'Failed to load image: {error}'**
  String failedToLoadImage(Object error);

  /// No description provided for @failedToLoadSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Failed to load subtitle'**
  String get failedToLoadSubtitle;

  /// No description provided for @formatPdfDocument.
  ///
  /// In en, this message translates to:
  /// **'PDF Document'**
  String get formatPdfDocument;

  /// No description provided for @formatEpubEbook.
  ///
  /// In en, this message translates to:
  /// **'EPUB eBook'**
  String get formatEpubEbook;

  /// No description provided for @formatArchiveNonZip.
  ///
  /// In en, this message translates to:
  /// **'Archive (Non-ZIP)'**
  String get formatArchiveNonZip;

  /// No description provided for @formatBinaryFile.
  ///
  /// In en, this message translates to:
  /// **'Binary / File'**
  String get formatBinaryFile;

  /// No description provided for @subtitleCodepageAuto.
  ///
  /// In en, this message translates to:
  /// **'Auto (UTF-8 / GBK / Big5)'**
  String get subtitleCodepageAuto;

  /// No description provided for @noPlayerAvailable.
  ///
  /// In en, this message translates to:
  /// **'No player available'**
  String get noPlayerAvailable;

  /// No description provided for @hardwareDecodingOn.
  ///
  /// In en, this message translates to:
  /// **'Hardware decoding ON'**
  String get hardwareDecodingOn;

  /// No description provided for @softwareDecodingOn.
  ///
  /// In en, this message translates to:
  /// **'Software decoding ON'**
  String get softwareDecodingOn;

  /// No description provided for @externalSubtitle.
  ///
  /// In en, this message translates to:
  /// **'External subtitle'**
  String get externalSubtitle;

  /// No description provided for @trackLabel.
  ///
  /// In en, this message translates to:
  /// **'Track {id}'**
  String trackLabel(Object id);

  /// No description provided for @anomalyDecoderFallback.
  ///
  /// In en, this message translates to:
  /// **'Switched to a compatible audio track'**
  String get anomalyDecoderFallback;

  /// No description provided for @anomalyDecoderFallbackCodec.
  ///
  /// In en, this message translates to:
  /// **'Audio codec ({codec}) unsupported — switched to a compatible track'**
  String anomalyDecoderFallbackCodec(Object codec);

  /// No description provided for @anomalyDecoderFallbackTrack.
  ///
  /// In en, this message translates to:
  /// **'Audio codec ({codec}) unsupported — switched to {track}'**
  String anomalyDecoderFallbackTrack(Object codec, Object track);

  /// No description provided for @anomalyDecoderFallbackTrackMedia3.
  ///
  /// In en, this message translates to:
  /// **'Audio codec ({codec}) unsupported — switched to {track} (switch to Media3 for native decoding)'**
  String anomalyDecoderFallbackTrackMedia3(Object codec, Object track);

  /// No description provided for @dragMoveItemsTo.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Move 1 item to {target}} other{Move {count} items to {target}}}'**
  String dragMoveItemsTo(int count, String target);

  /// No description provided for @dragCopyItemsTo.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Copy 1 item to {target}} other{Copy {count} items to {target}}}'**
  String dragCopyItemsTo(int count, String target);

  /// No description provided for @dragMoveSingleTo.
  ///
  /// In en, this message translates to:
  /// **'Move to {target}'**
  String dragMoveSingleTo(Object target);

  /// No description provided for @dragCopySingleTo.
  ///
  /// In en, this message translates to:
  /// **'Copy to {target}'**
  String dragCopySingleTo(Object target);

  /// No description provided for @dragMoveLabel.
  ///
  /// In en, this message translates to:
  /// **'Move'**
  String get dragMoveLabel;

  /// No description provided for @dragCannotDropHere.
  ///
  /// In en, this message translates to:
  /// **'Cannot drop here'**
  String get dragCannotDropHere;

  /// No description provided for @siteActionsTooltip.
  ///
  /// In en, this message translates to:
  /// **'Site actions'**
  String get siteActionsTooltip;

  /// No description provided for @downloadDirectoryTitle.
  ///
  /// In en, this message translates to:
  /// **'Default Download Directory'**
  String get downloadDirectoryTitle;

  /// No description provided for @downloadDirectorySubtitleAsk.
  ///
  /// In en, this message translates to:
  /// **'Ask where to save every time'**
  String get downloadDirectorySubtitleAsk;

  /// No description provided for @downloadDirectorySubtitleAuto.
  ///
  /// In en, this message translates to:
  /// **'Save directly to {dir}'**
  String downloadDirectorySubtitleAuto(Object dir);

  /// No description provided for @downloadModeAskEveryTime.
  ///
  /// In en, this message translates to:
  /// **'Ask every time'**
  String get downloadModeAskEveryTime;

  /// No description provided for @downloadModeDirectSave.
  ///
  /// In en, this message translates to:
  /// **'Save to default directory'**
  String get downloadModeDirectSave;

  /// No description provided for @downloadDirChange.
  ///
  /// In en, this message translates to:
  /// **'Change Folder'**
  String get downloadDirChange;

  /// No description provided for @downloadDirResetDefault.
  ///
  /// In en, this message translates to:
  /// **'Reset to Default'**
  String get downloadDirResetDefault;

  /// No description provided for @downloadDirPlatformDefault.
  ///
  /// In en, this message translates to:
  /// **'Platform Default ({dir})'**
  String downloadDirPlatformDefault(Object dir);

  /// No description provided for @downloadDirFallbackNotice.
  ///
  /// In en, this message translates to:
  /// **'Configured download folder \"{configured}\" is unavailable or read-only; saved to \"{fallback}\" instead.'**
  String downloadDirFallbackNotice(Object configured, Object fallback);

  /// No description provided for @downloadDirNeedAllFilesNotice.
  ///
  /// In en, this message translates to:
  /// **'Grant All-Files Access permission to choose a custom folder outside app storage.'**
  String get downloadDirNeedAllFilesNotice;

  /// No description provided for @chooseDefaultDownloadFolder.
  ///
  /// In en, this message translates to:
  /// **'Choose Default Download Folder'**
  String get chooseDefaultDownloadFolder;

  /// No description provided for @useThisFolder.
  ///
  /// In en, this message translates to:
  /// **'Use This Folder'**
  String get useThisFolder;

  /// No description provided for @defaultExternalVideoPlayer.
  ///
  /// In en, this message translates to:
  /// **'Default External Video Player'**
  String get defaultExternalVideoPlayer;

  /// No description provided for @defaultExternalAudioPlayer.
  ///
  /// In en, this message translates to:
  /// **'Default External Audio Player'**
  String get defaultExternalAudioPlayer;

  /// No description provided for @externalPlayerAskEveryTime.
  ///
  /// In en, this message translates to:
  /// **'Ask every time (System chooser)'**
  String get externalPlayerAskEveryTime;

  /// No description provided for @externalPlayerNoAppsFound.
  ///
  /// In en, this message translates to:
  /// **'No compatible external players detected on this device.'**
  String get externalPlayerNoAppsFound;

  /// No description provided for @externalPlayerUnavailableFallback.
  ///
  /// In en, this message translates to:
  /// **'Previous default player \"{name}\" is no longer available — switched back to system chooser.'**
  String externalPlayerUnavailableFallback(Object name);

  /// No description provided for @externalPlayerChooseVideo.
  ///
  /// In en, this message translates to:
  /// **'Choose Default Video Player'**
  String get externalPlayerChooseVideo;

  /// No description provided for @externalPlayerChooseAudio.
  ///
  /// In en, this message translates to:
  /// **'Choose Default Audio Player'**
  String get externalPlayerChooseAudio;

  /// No description provided for @externalPlayerDetectedApps.
  ///
  /// In en, this message translates to:
  /// **'Installed Compatible Players'**
  String get externalPlayerDetectedApps;

  /// No description provided for @markdownSourceView.
  ///
  /// In en, this message translates to:
  /// **'Source view'**
  String get markdownSourceView;

  /// No description provided for @markdownRenderedView.
  ///
  /// In en, this message translates to:
  /// **'Rendered view'**
  String get markdownRenderedView;

  /// No description provided for @markdownCopyCode.
  ///
  /// In en, this message translates to:
  /// **'Copy code'**
  String get markdownCopyCode;

  /// No description provided for @markdownCodeCopied.
  ///
  /// In en, this message translates to:
  /// **'Code copied'**
  String get markdownCodeCopied;

  /// No description provided for @markdownRemoteImagesBanner.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Contains 1 remote image} other{Contains {count} remote images}}'**
  String markdownRemoteImagesBanner(int count);

  /// No description provided for @markdownLoadRemoteImages.
  ///
  /// In en, this message translates to:
  /// **'Load images'**
  String get markdownLoadRemoteImages;

  /// No description provided for @markdownLinkCopied.
  ///
  /// In en, this message translates to:
  /// **'Link copied to clipboard'**
  String get markdownLinkCopied;

  /// No description provided for @markdownUnsafeLinkBlocked.
  ///
  /// In en, this message translates to:
  /// **'Blocked unsafe link'**
  String get markdownUnsafeLinkBlocked;

  /// No description provided for @dragCancelHint.
  ///
  /// In en, this message translates to:
  /// **'Esc or right-click to cancel'**
  String get dragCancelHint;

  /// No description provided for @dragHoldCtrlWithCancelHint.
  ///
  /// In en, this message translates to:
  /// **'Hold Ctrl to copy · Esc / right-click to cancel'**
  String get dragHoldCtrlWithCancelHint;

  /// No description provided for @dragHoldOptionWithCancelHint.
  ///
  /// In en, this message translates to:
  /// **'Hold Option to copy · Esc / right-click to cancel'**
  String get dragHoldOptionWithCancelHint;

  /// No description provided for @dragRejectedSelfOrDescendant.
  ///
  /// In en, this message translates to:
  /// **'Cannot move into itself'**
  String get dragRejectedSelfOrDescendant;

  /// No description provided for @dragRejectedLocalEngineOffline.
  ///
  /// In en, this message translates to:
  /// **'Local engine stopped'**
  String get dragRejectedLocalEngineOffline;

  /// No description provided for @shortcutUndo.
  ///
  /// In en, this message translates to:
  /// **'Undo file action'**
  String get shortcutUndo;

  /// No description provided for @shortcutRedo.
  ///
  /// In en, this message translates to:
  /// **'Redo file action'**
  String get shortcutRedo;

  /// No description provided for @dragToResizeSplitPanes.
  ///
  /// In en, this message translates to:
  /// **'Drag to resize panes (double-click to reset)'**
  String get dragToResizeSplitPanes;

  /// No description provided for @undoAction.
  ///
  /// In en, this message translates to:
  /// **'Undo'**
  String get undoAction;

  /// No description provided for @redoAction.
  ///
  /// In en, this message translates to:
  /// **'Redo'**
  String get redoAction;

  /// No description provided for @undoSucceededMove.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Undid move of 1 item} other{Undid move of {count} items}}'**
  String undoSucceededMove(int count);

  /// No description provided for @redoSucceededMove.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Redid move of 1 item} other{Redid move of {count} items}}'**
  String redoSucceededMove(int count);

  /// No description provided for @undoSucceededCopy.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Undid copy of 1 file} other{Undid copy of {count} files}}'**
  String undoSucceededCopy(int count);

  /// No description provided for @redoSucceededCopy.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Redid copy of 1 file} other{Redid copy of {count} files}}'**
  String redoSucceededCopy(int count);

  /// No description provided for @undoSucceededRename.
  ///
  /// In en, this message translates to:
  /// **'Restored name to \"{name}\"'**
  String undoSucceededRename(Object name);

  /// No description provided for @redoSucceededRename.
  ///
  /// In en, this message translates to:
  /// **'Renamed to \"{name}\" again'**
  String redoSucceededRename(Object name);

  /// No description provided for @undoSucceededCreateFolder.
  ///
  /// In en, this message translates to:
  /// **'Removed new folder \"{name}\"'**
  String undoSucceededCreateFolder(Object name);

  /// No description provided for @redoSucceededCreateFolder.
  ///
  /// In en, this message translates to:
  /// **'Recreated folder \"{name}\"'**
  String redoSucceededCreateFolder(Object name);

  /// No description provided for @createdFolderToast.
  ///
  /// In en, this message translates to:
  /// **'Created folder \"{name}\"'**
  String createdFolderToast(Object name);

  /// No description provided for @renamedItemToast.
  ///
  /// In en, this message translates to:
  /// **'Renamed to \"{name}\"'**
  String renamedItemToast(Object name);

  /// No description provided for @undoFailedSourceMissing.
  ///
  /// In en, this message translates to:
  /// **'Cannot undo: item no longer exists'**
  String get undoFailedSourceMissing;

  /// No description provided for @redoFailedSourceMissing.
  ///
  /// In en, this message translates to:
  /// **'Cannot redo: source item no longer exists'**
  String get redoFailedSourceMissing;

  /// No description provided for @undoFailedConflict.
  ///
  /// In en, this message translates to:
  /// **'Cannot undo: target name already exists'**
  String get undoFailedConflict;

  /// No description provided for @redoFailedConflict.
  ///
  /// In en, this message translates to:
  /// **'Cannot redo: target name already exists'**
  String get redoFailedConflict;

  /// No description provided for @undoFailedFolderNotEmpty.
  ///
  /// In en, this message translates to:
  /// **'Cannot undo: folder \"{name}\" is no longer empty'**
  String undoFailedFolderNotEmpty(Object name);

  /// No description provided for @undoFailedModifiedExternally.
  ///
  /// In en, this message translates to:
  /// **'Cannot undo copy: file was modified externally'**
  String get undoFailedModifiedExternally;

  /// No description provided for @undoFailedPermissionDenied.
  ///
  /// In en, this message translates to:
  /// **'Cannot undo: destination is read-only or permission denied'**
  String get undoFailedPermissionDenied;

  /// No description provided for @undoFailedGeneric.
  ///
  /// In en, this message translates to:
  /// **'Undo failed: {error}'**
  String undoFailedGeneric(Object error);

  /// No description provided for @redoFailedGeneric.
  ///
  /// In en, this message translates to:
  /// **'Redo failed: {error}'**
  String redoFailedGeneric(Object error);

  /// No description provided for @trayShowOrbis.
  ///
  /// In en, this message translates to:
  /// **'Open Orbis'**
  String get trayShowOrbis;

  /// No description provided for @trayQuitOrbis.
  ///
  /// In en, this message translates to:
  /// **'Quit Orbis'**
  String get trayQuitOrbis;

  /// No description provided for @transferNotificationMultiTitle.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Orbis · 1 active transfer} other{Orbis · {count} active transfers}}'**
  String transferNotificationMultiTitle(int count);

  /// No description provided for @transferNotificationProgress.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 transfer in progress · {percent}%} other{{count} transfers in progress · {percent}%}}'**
  String transferNotificationProgress(int count, int percent);

  /// No description provided for @transferNotificationRunning.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 transfer in progress…} other{{count} transfers in progress…}}'**
  String transferNotificationRunning(int count);

  /// No description provided for @operationCancelled.
  ///
  /// In en, this message translates to:
  /// **'Operation cancelled.'**
  String get operationCancelled;

  /// No description provided for @upstreamServerError.
  ///
  /// In en, this message translates to:
  /// **'Server returned HTTP {status}: {detail}'**
  String upstreamServerError(int status, String detail);

  /// No description provided for @rateLimitedRetryAfter.
  ///
  /// In en, this message translates to:
  /// **'Rate limited by server (HTTP 429). Retry after {seconds}s.'**
  String rateLimitedRetryAfter(int seconds);

  /// No description provided for @databaseError.
  ///
  /// In en, this message translates to:
  /// **'Local database error. Please retry or restart Orbis.'**
  String get databaseError;

  /// No description provided for @ioError.
  ///
  /// In en, this message translates to:
  /// **'Local file I/O error: {detail}'**
  String ioError(String detail);

  /// No description provided for @credentialVaultHardware.
  ///
  /// In en, this message translates to:
  /// **'OS Keychain (Hardware-backed)'**
  String get credentialVaultHardware;

  /// No description provided for @credentialVaultSession.
  ///
  /// In en, this message translates to:
  /// **'Session Memory Vault (Keychain fallback)'**
  String get credentialVaultSession;

  /// No description provided for @localRootHome.
  ///
  /// In en, this message translates to:
  /// **'Home Folder'**
  String get localRootHome;

  /// No description provided for @localRootDesktop.
  ///
  /// In en, this message translates to:
  /// **'Desktop'**
  String get localRootDesktop;

  /// No description provided for @localRootDownloads.
  ///
  /// In en, this message translates to:
  /// **'Downloads'**
  String get localRootDownloads;

  /// No description provided for @localRootDocuments.
  ///
  /// In en, this message translates to:
  /// **'Documents'**
  String get localRootDocuments;

  /// No description provided for @localRootInternalStorage.
  ///
  /// In en, this message translates to:
  /// **'Internal Storage'**
  String get localRootInternalStorage;

  /// No description provided for @localRootDcim.
  ///
  /// In en, this message translates to:
  /// **'DCIM'**
  String get localRootDcim;

  /// No description provided for @localRootMovies.
  ///
  /// In en, this message translates to:
  /// **'Movies'**
  String get localRootMovies;

  /// No description provided for @localRootFilesystem.
  ///
  /// In en, this message translates to:
  /// **'/'**
  String get localRootFilesystem;

  /// No description provided for @fileTypeVideo.
  ///
  /// In en, this message translates to:
  /// **'Video'**
  String get fileTypeVideo;

  /// No description provided for @fileTypeAudio.
  ///
  /// In en, this message translates to:
  /// **'Audio'**
  String get fileTypeAudio;

  /// No description provided for @fileTypeImage.
  ///
  /// In en, this message translates to:
  /// **'Image'**
  String get fileTypeImage;

  /// No description provided for @fileTypeEpub.
  ///
  /// In en, this message translates to:
  /// **'EPUB eBook'**
  String get fileTypeEpub;

  /// No description provided for @fileTypeArchive.
  ///
  /// In en, this message translates to:
  /// **'Archive'**
  String get fileTypeArchive;

  /// No description provided for @fileTypeText.
  ///
  /// In en, this message translates to:
  /// **'Text'**
  String get fileTypeText;

  /// No description provided for @fileTypeOther.
  ///
  /// In en, this message translates to:
  /// **'File'**
  String get fileTypeOther;

  /// No description provided for @capServerSearch.
  ///
  /// In en, this message translates to:
  /// **'Server search'**
  String get capServerSearch;

  /// No description provided for @capThumbnails.
  ///
  /// In en, this message translates to:
  /// **'Thumbnails'**
  String get capThumbnails;

  /// No description provided for @capPagination.
  ///
  /// In en, this message translates to:
  /// **'Pagination'**
  String get capPagination;

  /// No description provided for @connectionReadyWebDav.
  ///
  /// In en, this message translates to:
  /// **'Standard WebDAV ready'**
  String get connectionReadyWebDav;

  /// No description provided for @connectionSupportsFeatures.
  ///
  /// In en, this message translates to:
  /// **'Supports {features}'**
  String connectionSupportsFeatures(String features);

  /// No description provided for @connectionSuccessSummary.
  ///
  /// In en, this message translates to:
  /// **'Connected ({ms} ms) · {summary}'**
  String connectionSuccessSummary(int ms, String summary);

  /// No description provided for @moveToTrash.
  ///
  /// In en, this message translates to:
  /// **'Move to Trash'**
  String get moveToTrash;

  /// No description provided for @deletePermanently.
  ///
  /// In en, this message translates to:
  /// **'Delete Permanently'**
  String get deletePermanently;

  /// No description provided for @movedItemsToTrash.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Moved 1 item to Trash} other{Moved {count} items to Trash}}'**
  String movedItemsToTrash(int count);

  /// No description provided for @trashUnavailableTitle.
  ///
  /// In en, this message translates to:
  /// **'Trash Unavailable'**
  String get trashUnavailableTitle;

  /// No description provided for @trashUnavailableBody.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{This volume does not support moving items to Trash. Permanently delete 1 selected item instead? This cannot be undone.} other{This volume does not support moving items to Trash. Permanently delete {count} selected items instead? This cannot be undone.}}'**
  String trashUnavailableBody(int count);

  /// No description provided for @trashFailedMessage.
  ///
  /// In en, this message translates to:
  /// **'Could not move items to Trash: {detail}'**
  String trashFailedMessage(String detail);

  /// No description provided for @dropExternalHereToUpload.
  ///
  /// In en, this message translates to:
  /// **'Drop files or folders to upload to {target}'**
  String dropExternalHereToUpload(String target);

  /// No description provided for @dropExternalHereToCopy.
  ///
  /// In en, this message translates to:
  /// **'Drop files or folders to copy to {target}'**
  String dropExternalHereToCopy(String target);

  /// No description provided for @dropExternalUnsupported.
  ///
  /// In en, this message translates to:
  /// **'Only local files and folders can be dropped into Orbis'**
  String get dropExternalUnsupported;

  /// No description provided for @dropExternalSkippedUnsupported.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Skipped 1 unsupported item} other{Skipped {count} unsupported items}}'**
  String dropExternalSkippedUnsupported(int count);

  /// No description provided for @dropExternalReadOnly.
  ///
  /// In en, this message translates to:
  /// **'Cannot drop files into this read-only location'**
  String get dropExternalReadOnly;

  /// No description provided for @inboundShareInsufficientStorage.
  ///
  /// In en, this message translates to:
  /// **'Not enough free storage space to receive shared files'**
  String get inboundShareInsufficientStorage;

  /// No description provided for @inboundShareTextNotSupported.
  ///
  /// In en, this message translates to:
  /// **'Orbis can only upload shared files, not plain text'**
  String get inboundShareTextNotSupported;

  /// No description provided for @inboundShareLocalCopied.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Saved 1 shared item to {target}} other{Saved {count} shared items to {target}}}'**
  String inboundShareLocalCopied(int count, String target);

  /// No description provided for @checkForUpdates.
  ///
  /// In en, this message translates to:
  /// **'Check for Updates'**
  String get checkForUpdates;

  /// No description provided for @checkForUpdatesSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Manually check GitHub Releases (no background telemetry)'**
  String get checkForUpdatesSubtitle;

  /// No description provided for @checkingForUpdates.
  ///
  /// In en, this message translates to:
  /// **'Checking for updates…'**
  String get checkingForUpdates;

  /// No description provided for @updateUpToDate.
  ///
  /// In en, this message translates to:
  /// **'Orbis {version} is up to date'**
  String updateUpToDate(String version);

  /// No description provided for @updateAvailableTitle.
  ///
  /// In en, this message translates to:
  /// **'Update Available'**
  String get updateAvailableTitle;

  /// No description provided for @updateAvailableBody.
  ///
  /// In en, this message translates to:
  /// **'Orbis {latest} is available (current: {current}). Open GitHub Releases to view release notes?'**
  String updateAvailableBody(String latest, String current);

  /// No description provided for @openReleasePage.
  ///
  /// In en, this message translates to:
  /// **'Open Release Page'**
  String get openReleasePage;

  /// No description provided for @updateCheckFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not check for updates: {detail}'**
  String updateCheckFailed(String detail);

  /// No description provided for @startWithLocalFiles.
  ///
  /// In en, this message translates to:
  /// **'Start with Local Files'**
  String get startWithLocalFiles;

  /// No description provided for @fileReadPermissionDenied.
  ///
  /// In en, this message translates to:
  /// **'No permission to read this file.'**
  String get fileReadPermissionDenied;

  /// No description provided for @fileLockedOrInUse.
  ///
  /// In en, this message translates to:
  /// **'This file is locked or in use by another program.'**
  String get fileLockedOrInUse;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'zh'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'zh':
      return AppLocalizationsZh();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
