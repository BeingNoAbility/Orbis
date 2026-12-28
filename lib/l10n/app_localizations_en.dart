// ignore_for_file: deprecated_member_use

// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get files => 'Files';

  @override
  String get libraryLabel => 'Library';

  @override
  String get transfers => 'Transfers';

  @override
  String get settings => 'Settings';

  @override
  String get home => 'Home';

  @override
  String get root => 'Root';

  @override
  String get ok => 'OK';

  @override
  String get cancel => 'Cancel';

  @override
  String get save => 'Save';

  @override
  String get delete => 'Delete';

  @override
  String get rename => 'Rename';

  @override
  String get open => 'Open';

  @override
  String get preview => 'Preview';

  @override
  String get download => 'Download';

  @override
  String get inspect => 'Inspect';

  @override
  String get refresh => 'Refresh';

  @override
  String get back => 'Back';

  @override
  String get folder => 'Folder';

  @override
  String get emptyFolder => 'This folder is empty';

  @override
  String get quickAccess => 'Quick Access';

  @override
  String get addSite => 'Add site';

  @override
  String get editSite => 'Edit site';

  @override
  String get deleteSite => 'Delete site';

  @override
  String get sitesTooltip => 'Sites';

  @override
  String get displayName => 'Display name';

  @override
  String get baseUrl => 'Base URL';

  @override
  String get username => 'Username (leave empty if anonymous)';

  @override
  String get password => 'Password';

  @override
  String get allowInsecureTls => 'Allow self-signed TLS';

  @override
  String get testConnection => 'Test connection';

  @override
  String get backToParent => 'Back to parent';

  @override
  String get searchThisFolder => 'Search this folder';

  @override
  String get switchToGrid => 'Switch to thumbnail grid';

  @override
  String get switchToList => 'Switch to details list';

  @override
  String get inspectorPane => 'Inspector pane';

  @override
  String get uploadFile => 'Upload file';

  @override
  String get newFolder => 'New folder';

  @override
  String get newTabTooltip => 'New tab';

  @override
  String get openExternalApp => 'Open in External App';

  @override
  String get copyProxyLink => 'Copy Stream Link';

  @override
  String get pinToQuickAccess => 'Pin to Quick Access';

  @override
  String get unpinFromSidebar => 'Unpin from sidebar';

  @override
  String get selectAll => 'Select all';

  @override
  String get toggleGridPreview => 'Grid image preview';

  @override
  String get confirmDeleteTitle => 'Confirm Delete';

  @override
  String get sortName => 'Name (Natural)';

  @override
  String get sortSize => 'Size';

  @override
  String get sortModified => 'Modified';

  @override
  String get colName => 'Name';

  @override
  String get colSize => 'Size';

  @override
  String get colModified => 'Modified';

  @override
  String get appearanceSection => 'Appearance & Display';

  @override
  String get themeModeLabel => 'Theme Mode';

  @override
  String get themeSystem => 'System';

  @override
  String get themeLight => 'Light';

  @override
  String get themeDark => 'Dark';

  @override
  String get languageLabel => 'Language';

  @override
  String get fontSizeLabel => 'UI Font Size';

  @override
  String get fontSizeSubtitle =>
      'Adapts to system DPI with customizable text scaling';

  @override
  String get browsingSection => 'Browsing & Desktop';

  @override
  String get gridPreviewTitle => 'Live Image Preview in Grid';

  @override
  String get gridPreviewSubtitle =>
      'Render cached image thumbnails in grid mode; turn off on slow WAN links';

  @override
  String get closeToTrayTitle => 'Close to System Tray';

  @override
  String get closeToTraySubtitle =>
      'Hide to taskbar notification tray instead of quitting when closing window';

  @override
  String get privacySection => 'Privacy & History';

  @override
  String get historyToggleTitle => 'Save Browsing & Playback History';

  @override
  String get historyToggleSubtitle =>
      'Turn off to stop recording recently opened files and media';

  @override
  String get clearHistoryTitle => 'Clear History';

  @override
  String get historyCleared => 'History cleared';

  @override
  String get playbackSection => 'Playback & Subtitles';

  @override
  String get subtitleEncodingTitle => 'Subtitle Encoding';

  @override
  String get subtitleEncodingSubtitle =>
      'Auto-detect UTF-8 / GB18030 / Big5 / Shift-JIS to prevent garbled subtitles';

  @override
  String get subtitleFontTitle => 'Subtitle Fallback Font';

  @override
  String get subtitleFontSubtitle =>
      'Fallback font for libass/libmpv; custom .ttf/.otf also loaded from app fonts/ folder';

  @override
  String get hwdecModeTitle => 'Hardware Decode Mode';

  @override
  String get hwdecModeSubtitle =>
      'Auto-safe balances speed and stability; use auto-copy or software for compatibility';

  @override
  String get hwdecAutoSafe => 'Auto Safe';

  @override
  String get hwdecAutoCopy => 'Auto Copy';

  @override
  String get hwdecDisabled => 'Software';

  @override
  String get videoQualityTitle => 'Video Quality & Deband';

  @override
  String get videoQualitySubtitle =>
      'Cross-platform libmpv scaling preset; High enables sharp scaling and debanding';

  @override
  String get qualityFast => 'Fast';

  @override
  String get qualityBalanced => 'Balanced';

  @override
  String get qualityHigh => 'High';

  @override
  String get hdrToneMappingTitle => 'HDR Tone Mapping';

  @override
  String get hdrToneMappingSubtitle =>
      'Maps HDR highlights naturally onto standard SDR displays';

  @override
  String get bufferSizeTitle => 'Streaming Buffer Size';

  @override
  String get bufferSizeSubtitle =>
      'Paired with the local sliding-window proxy (32 MB for TV, 256 MB for WAN)';

  @override
  String get audioDownmixTitle => 'Downmix Surround to Stereo';

  @override
  String get audioDownmixSubtitle =>
      'Improves dialogue clarity for 5.1/7.1 audio on laptops and headphones';

  @override
  String get audioNightModeTitle => 'Night Mode (Dynamic Compression)';

  @override
  String get audioNightModeSubtitle =>
      'Compresses loud peaks and boosts quiet dialogue for late-night viewing';

  @override
  String get audioPassthroughTitle => 'Audio Bitstream Passthrough';

  @override
  String get audioPassthroughSubtitle =>
      'Pass AC3 / EAC3 / DTS / TrueHD directly to AV receivers or soundbars';

  @override
  String get subtitleScaleTitle => 'Subtitle Scale';

  @override
  String get subtitlePosTitle => 'Subtitle Vertical Position';

  @override
  String get subtitleAssOverrideTitle => 'Override Embedded ASS Styles';

  @override
  String get subtitleAssOverrideSubtitle =>
      'Force user subtitle font and scale over embedded ASS/SSA styles';

  @override
  String get customMpvTitle => 'Advanced Custom mpv Options';

  @override
  String get customMpvSubtitle =>
      'One key=value per line (unsafe renderer keys like vo=gpu-next are blocked)';

  @override
  String get customMpvBlockedNotice => 'Blocked unsafe renderer keys: ';

  @override
  String get shortcutsSection => 'Shortcuts & Mouse Controls';

  @override
  String get mouseShortcutsSummary =>
      'Mouse side buttons: Back/Forward · Middle-click: Open folder in new tab / Close tab · Esc/Right-click while dragging: Cancel drag · Video double-click: Play/Pause · Right-click: Context menu';

  @override
  String get resetShortcuts => 'Reset Defaults';

  @override
  String get pressNewKeyHint => 'Press a new key…';

  @override
  String get credentialStorageTitle => 'Credential Storage';

  @override
  String get localProxyTitle => 'Local Streaming Proxy';

  @override
  String get localProxySubtitle =>
      'Sliding-window RingBuffer read-ahead · 403 auto-refresh · 302 header preservation';

  @override
  String get aboutSubtitle =>
      'High-Performance OpenList & WebDAV Client · GPL-3.0';

  @override
  String get transfersTitle => 'Transfers';

  @override
  String get favoritesTitle => 'Favorites';

  @override
  String get recentHistoryTitle => 'Recent History';

  @override
  String get historyPausedLabel =>
      'History recording is turned off in Settings';

  @override
  String get noRecentFiles => 'No recent files yet';

  @override
  String get noFavoritesYet => 'No favorites pinned yet';

  @override
  String get subtitles => 'Subtitles';

  @override
  String get audioTrack => 'Audio';

  @override
  String get episodes => 'Episodes';

  @override
  String get playlist => 'Playlist';

  @override
  String get autoNext => 'Auto-next';

  @override
  String get fullscreen => 'Fullscreen';

  @override
  String get exitFullscreen => 'Exit fullscreen';

  @override
  String get playbackSpeed => 'Playback Speed';

  @override
  String get subtitlesOff => 'Off';

  @override
  String get embeddedTracks => 'Embedded Tracks';

  @override
  String get sidecarSubtitles => 'Same-Directory Subtitles';

  @override
  String get fitContain => 'Fit';

  @override
  String get fitCover => 'Fill';

  @override
  String get fitStretch => 'Stretch';

  @override
  String get fileInfoNoInlineTitle =>
      'Inline preview is not built in for this format';

  @override
  String get linkCopied => 'Stream link copied';

  @override
  String get binaryFallbackBanner =>
      'Binary content detected — rendering skipped to prevent garbled text';

  @override
  String confirmDeleteBody(Object name) {
    return 'Delete \"$name\"? This cannot be undone.';
  }

  @override
  String get copiedJsonBundleToClipboard => 'Copied JSON bundle to clipboard';

  @override
  String get exportOrbisConfiguration => 'Export Orbis Configuration';

  @override
  String savedTo(String path) {
    return 'Saved to $path';
  }

  @override
  String saveFailed(Object error) {
    return 'Save failed: $error';
  }

  @override
  String get selectOrbisSyncConfigJson => 'Select Orbis Sync Config (.json)';

  @override
  String get loadedFileClickImportBelow => 'Loaded file — click Import below';

  @override
  String failedToReadFile(Object error) {
    return 'Failed to read file: $error';
  }

  @override
  String added(int count) {
    return '$count added';
  }

  @override
  String updated(int count) {
    return '$count updated';
  }

  @override
  String skipped(int count) {
    return '$count skipped';
  }

  @override
  String get msgText => ', ';

  @override
  String importedPreferencesApplied(String summary) {
    return 'Imported: $summary · preferences applied';
  }

  @override
  String imported(String summary) {
    return 'Imported: $summary';
  }

  @override
  String importFailedInvalidBundle(Object error) {
    return 'Import failed: invalid bundle ($error)';
  }

  @override
  String get crossDeviceConfigSync => 'Cross-Device Config Sync';

  @override
  String get l10nExport => 'Export';

  @override
  String get l10nImport => 'Import';

  @override
  String get close => 'Close';

  @override
  String get includeSitePasswordsOffBy =>
      'Include site passwords (OFF by default)';

  @override
  String get enableOnlyBetweenYourOwn =>
      'Enable only between your own trusted devices; never share screenshots';

  @override
  String get exportBundleCurrentlyContainsPlaintext =>
      'Export bundle currently contains plaintext site passwords.';

  @override
  String get includeAppearancePlaybackSettings =>
      'Include appearance & playback settings';

  @override
  String payloadSizeBytesQrScan(int bytes) {
    return 'Payload size: $bytes bytes · QR scan ready';
  }

  @override
  String payloadSizeBytesOverLimit(int bytes) {
    return 'Payload size: $bytes bytes · Over 1,800 B — use Copy or Save JSON';
  }

  @override
  String get copyJson => 'Copy JSON';

  @override
  String get saveJsonFile => 'Save .json File';

  @override
  String get pasteOrbisSyncV1Json => 'Paste orbis_sync_v1 JSON';

  @override
  String get applyAppearancePlaybackSettings =>
      'Apply appearance & playback settings';

  @override
  String get pasteClipboard => 'Paste Clipboard';

  @override
  String get loadJsonFile => 'Load .json File';

  @override
  String get parseImport => 'Parse & Import';

  @override
  String couldNotLaunchBrowserOpen(String url) {
    return 'Could not launch browser — open $url manually';
  }

  @override
  String get noSavedAdminPasswordYet =>
      'No saved admin password yet — reset it under Advanced below.';

  @override
  String get copiedAdminPasswordUsernameAdmin =>
      'Copied admin password (username: admin)';

  @override
  String get localOpenlistLan => 'Local OpenList (LAN)';

  @override
  String get selectOpenlistBinaryOrRelease =>
      'Select OpenList Binary or Release Archive (.tar.gz / .zip)';

  @override
  String get importedOpenlistBinaryClickStart =>
      'Imported OpenList binary — click Start Engine to launch.';

  @override
  String get localOpenlist5244 => 'Local OpenList (5244)';

  @override
  String get running => 'Running';

  @override
  String get starting => 'Starting…';

  @override
  String get downloading => 'Downloading…';

  @override
  String get extracting => 'Extracting…';

  @override
  String get stopped => 'Stopped';

  @override
  String get error => 'Error';

  @override
  String get notInstalled => 'Not Installed';

  @override
  String get localCloudAggregationServiceOpenlist =>
      'Local Cloud Aggregation Service (OpenList)';

  @override
  String get optionalServiceMount40Cloud =>
      'Optional service: mount 40+ cloud drives locally (not needed for existing remote sites)';

  @override
  String get verifyingMd5AndExtractingOpenlist =>
      'Verifying MD5 and extracting OpenList…';

  @override
  String get connectingToGithubReleases => 'Connecting to GitHub Releases…';

  @override
  String get detectedAnExistingOpenlistOn =>
      'Detected an existing OpenList on port 5244. Connect to it directly, or run an isolated instance on port 15244.';

  @override
  String get connect5244 => 'Connect 5244';

  @override
  String get localOpenlistStartedConnectedOpen =>
      'Local OpenList started & connected! Open WebUI to mount drives.';

  @override
  String get downloadStart => 'Download & Start';

  @override
  String get importBinary => 'Import Binary';

  @override
  String get startEngine => 'Start Engine';

  @override
  String get replaceBinary => 'Replace Binary';

  @override
  String get openWebuiAdmin => 'Open WebUI Admin';

  @override
  String get copyAdminPassword => 'Copy Admin Password';

  @override
  String get browseNow => 'Browse Now';

  @override
  String get restart => 'Restart';

  @override
  String get stop => 'Stop';

  @override
  String get quickGuideSignInTo =>
      'Quick guide: Sign in to WebUI as \"admin\" (copy password above) → add Alibaba, Quark, OneDrive, S3, SMB, etc. under Storages → return to Orbis and refresh.';

  @override
  String get localListeningPort => 'Local Listening Port';

  @override
  String get enterAValidPortBetween =>
      'Enter a valid port between 1024 and 65000';

  @override
  String get apply => 'Apply';

  @override
  String get autoStartWithOrbis => 'Auto-start with Orbis';

  @override
  String get startsSilentlyOnDesktopLaunch =>
      'Starts silently on desktop launch and exits cleanly when Orbis quits';

  @override
  String get allowLanAccessShareTo => 'Allow LAN Access (Share to Mobile / TV)';

  @override
  String get binds0000 =>
      'Binds 0.0.0.0 so Mobile & TV Orbis on the same Wi-Fi can scan & connect';

  @override
  String get lanQuickConnectQr => 'LAN Quick Connect QR';

  @override
  String get scanViaConfigSyncImport =>
      'Scan via Config Sync → Import on Mobile/TV, or enter the LAN URL above.';

  @override
  String get includeAdminPasswordInQr => 'Include admin password in QR';

  @override
  String copiedLanUrl(String url) {
    return 'Copied LAN URL: $url';
  }

  @override
  String get copyLanUrl => 'Copy LAN URL';

  @override
  String get advancedMirrorUpdateLogsUninstall =>
      'Advanced (Mirror / Update / Logs / Uninstall)';

  @override
  String get customGithubMirrorPrefixOptional =>
      'Custom GitHub Mirror Prefix (optional)';

  @override
  String get downloadUpdateCore => 'Download / Update Core';

  @override
  String get importLocalBinary => 'Import Local Binary';

  @override
  String get adminPasswordResetSyncedTo =>
      'Admin password reset, synced to Keychain, and copied.';

  @override
  String get resetAdminPassword => 'Reset Admin Password';

  @override
  String recentLogs(int count) {
    return 'Recent Logs ($count)';
  }

  @override
  String get copiedLogs => 'Copied logs';

  @override
  String get copyLogs => 'Copy';

  @override
  String get alsoDeleteOpenlistDataDirectory =>
      'Also delete OpenList data directory (removes mounted storages)';

  @override
  String get uninstall => 'Uninstall';

  @override
  String get noOpenlistServerYetLaunch =>
      'No OpenList server yet? Launch Local Engine →';

  @override
  String get authenticationFailedCheckUsernameAnd =>
      'Authentication failed: check username and password.';

  @override
  String get endpointReturned404VerifySubpath =>
      'Endpoint returned 404: verify subpath (e.g. /openlist or /dav).';

  @override
  String get tlsHandshakeFailedEnableAllow =>
      'TLS handshake failed: enable \"Allow self-signed TLS\" for private certs.';

  @override
  String get couldNotReachServerCheck =>
      'Could not reach server: check host, port, and network connectivity.';

  @override
  String get pleaseEnterAServerUrl => 'Please enter a server URL first.';

  @override
  String get serverUrlIsRequired => 'Server URL is required';

  @override
  String get autoFilledFromHostIf => 'Auto-filled from host if blank';

  @override
  String get recommendedNativeServerSearchPagination =>
      'Recommended: native server search, pagination, thumbnails & direct stream';

  @override
  String get universalCompatibleWithOpenlistDav =>
      'Universal: compatible with OpenList /dav, Synology/QNAP NAS, Nextcloud';

  @override
  String get detectedDavPathSwitchTo => 'Detected /dav path — switch to WebDAV';

  @override
  String get optionalForPublicSites => 'Optional for public sites';

  @override
  String get showPassword => 'Show password';

  @override
  String get hidePassword => 'Hide password';

  @override
  String get advancedRootPath => 'Advanced (Root Path)';

  @override
  String get startingRootPath => 'Starting root path';

  @override
  String get removeFromFavorites => 'Remove from Favorites';

  @override
  String get favoriteFolder => 'Favorite folder';

  @override
  String get editPath => 'Edit path';

  @override
  String get actions => 'Actions';

  @override
  String get passwordRequired => 'Password required';

  @override
  String get directoryPassword => 'Directory password';

  @override
  String get unlock => 'Unlock';

  @override
  String get local => 'Local';

  @override
  String get localStorage => 'Local Storage';

  @override
  String get removeFavorite => 'Remove favorite';

  @override
  String get reEnableHistoryRecordingTo =>
      'Re-enable history recording to track opened files here';

  @override
  String get filesYouPreviewOrPlay =>
      'Files you preview or play will appear here automatically';

  @override
  String get openEnclosingFolder => 'Open enclosing folder';

  @override
  String get newFolderName => 'New folder name';

  @override
  String get moveToDestination => 'Move to Destination';

  @override
  String get copyToDestination => 'Copy to Destination';

  @override
  String get target => 'Target';

  @override
  String get moveHere => 'Move Here';

  @override
  String get copyHere => 'Copy Here';

  @override
  String get cloudSites => 'Cloud Sites';

  @override
  String get localDrives => 'Local Drives';

  @override
  String get here => 'Here';

  @override
  String get readOnly => 'Read-only';

  @override
  String get localShortLabel => 'Local';

  @override
  String get current => 'Current';

  @override
  String get crossSite => 'Cross-Site';

  @override
  String get readOnlyDestination => 'Read-only destination';

  @override
  String get noSameSiteCopyPermission =>
      'No same-site copy permission; pick Local or another writable site';

  @override
  String get destinationIsReadOnlyChoose =>
      'Destination is read-only; choose a writable location';

  @override
  String get noSubfoldersHereYouCan =>
      'No subfolders here — you can select this folder directly';

  @override
  String get confirmPermanentDelete => 'Confirm Permanent Delete';

  @override
  String get folderAndAllOfIts => 'folder and all of its contents';

  @override
  String get file => 'file';

  @override
  String permanentlyDeleteLocalThisCannot(String itemType, String name) {
    return 'Permanently delete local $itemType \"$name\"? This cannot be undone.';
  }

  @override
  String permanentlyDeleteThisCannotBe(String itemType, String name) {
    return 'Permanently delete $itemType \"$name\"? This cannot be undone.';
  }

  @override
  String includingFolderS(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: ' (including $count folders)',
      one: ' (including 1 folder)',
    );
    return '$_temp0';
  }

  @override
  String permanentlyDeleteSelectedItemsThis(int count, String folderNote) {
    return 'Permanently delete $count selected items$folderNote? This cannot be undone.';
  }

  @override
  String get noSitesYetAddSite => 'No sites yet — Add Site…';

  @override
  String get thisDevice => 'This Device';

  @override
  String get browseLocalDrivesFolders => 'Browse local drives & folders';

  @override
  String get couldNotOpenSystemShare => 'Could not open system share sheet';

  @override
  String get shareFile => 'Share File';

  @override
  String get webdavLinksRequireServerCredentials =>
      'WebDAV links require server credentials and are not anonymous.';

  @override
  String get openlistSignedDirectLinkWorks =>
      'OpenList signed direct link — works across devices without login. Share responsibly.';

  @override
  String get copiedShareableDirectLink => 'Copied shareable direct link';

  @override
  String get copyDirectLink => 'Copy Direct Link';

  @override
  String get shareLink => 'Share Link';

  @override
  String get downloadAndShareFile => 'Share File';

  @override
  String get folderName => 'Folder name';

  @override
  String get newName => 'New name';

  @override
  String queuedTransferS(int count, String destination) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Queued $count transfers -> $destination',
      one: 'Queued 1 transfer -> $destination',
    );
    return '$_temp0';
  }

  @override
  String copiedItemSTo(int count, String destination, String target) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Copied $count items to $destination · $target',
      one: 'Copied 1 item to $destination · $target',
    );
    return '$_temp0';
  }

  @override
  String movedItemSTo(int count, String destination, String target) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Moved $count items to $destination · $target',
      one: 'Moved 1 item to $destination · $target',
    );
    return '$_temp0';
  }

  @override
  String get selectFilesToUpload => 'Select Files to Upload';

  @override
  String get localFilePath => 'Local file path';

  @override
  String queuedFileSForUpload(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Queued $count files for upload',
      one: 'Queued 1 file for upload',
    );
    return '$_temp0';
  }

  @override
  String get unlockWithPassword => 'Unlock';

  @override
  String cloudSitesLocalLocations(int cloudCount, int localCount) {
    return '$cloudCount cloud sites · $localCount local locations';
  }

  @override
  String favorites(int count) {
    return '$count favorites';
  }

  @override
  String recentItems(int count) {
    return '$count recent items';
  }

  @override
  String get pressBackAgainToExit => 'Press back again to exit Orbis';

  @override
  String get createOrUpload => 'Create or Upload';

  @override
  String get l10nLibrary => 'Library';

  @override
  String selected(int count) {
    return '$count selected';
  }

  @override
  String get pauseHistory => 'Pause History';

  @override
  String get resumeHistory => 'Resume History';

  @override
  String get addCloudOfflineDownload => 'Add Cloud Offline Download';

  @override
  String get clearFinishedTasks => 'Clear finished tasks';

  @override
  String get sort => 'Sort';

  @override
  String get removeFolderFromFavorites => 'Remove folder from Favorites';

  @override
  String get addFolderToFavorites => 'Add folder to Favorites';

  @override
  String get loadMore => 'Load more';

  @override
  String get allFilesAccessRequired => 'All Files Access Required';

  @override
  String get grantFullLocalStorageAccess =>
      'Grant full local storage access to browse device folders and copy or move files directly with your cloud sites.';

  @override
  String get grantAllFilesAccess => 'Grant All Files Access';

  @override
  String get noServer => 'No Server';

  @override
  String search(String query) {
    return 'Search: $query';
  }

  @override
  String get media => 'Media';

  @override
  String get mediaTabLabel => 'Media';

  @override
  String get all => 'All';

  @override
  String get mediaOnlyFilterOnClick =>
      'Media-only filter on; click to show all';

  @override
  String get showingAllFilesClickFor =>
      'Showing all files; click for media only';

  @override
  String get clear => 'Clear';

  @override
  String get searchAction => 'Search';

  @override
  String get searchLibraryAction => 'Search';

  @override
  String get scanToPair => 'Scan to pair';

  @override
  String get dPadToMoveOk =>
      'D-pad to move  ·  OK to open  ·  Hold OK / Menu for favorites & refresh  ·  BACK to go up';

  @override
  String get closeSplitView => 'Close Split View';

  @override
  String get toggleSplitView => 'Toggle Split View';

  @override
  String get dragToResizeNameSize =>
      'Drag to resize Name/Size (double-click to reset)';

  @override
  String get dragToResizeSizeModified =>
      'Drag to resize Size/Modified (double-click to reset)';

  @override
  String get copy => 'Copy';

  @override
  String get copyTo => 'Copy to…';

  @override
  String get cut => 'Cut';

  @override
  String get copyRight => 'Copy Right';

  @override
  String get moveTo => 'Move to…';

  @override
  String get renameF2 => 'Rename (F2)';

  @override
  String get clearSelectionEsc => 'Clear selection (Esc)';

  @override
  String get speedUnlimited => 'Speed: Unlimited';

  @override
  String capS(String speed) {
    return 'Cap: $speed/s';
  }

  @override
  String loadedOf(int loaded, int total) {
    return '$loaded loaded of $total';
  }

  @override
  String items(int count) {
    return '$count items';
  }

  @override
  String selectedItemsWithDetail(int count, String detail) {
    return '$count selected$detail';
  }

  @override
  String get swrCache => 'SWR cache';

  @override
  String active(int count) {
    return '$count active';
  }

  @override
  String get transferSpeedCap => 'Transfer Speed Cap';

  @override
  String get unlimited => 'Unlimited';

  @override
  String get customSpeed => 'Custom speed…';

  @override
  String pasteHereMove(int count) {
    return 'Paste Here (Move $count)';
  }

  @override
  String pasteHereCopy(int count) {
    return 'Paste Here (Copy $count)';
  }

  @override
  String get downloadTo => 'Download to…';

  @override
  String get shareLinkQr => 'Share Link / QR';

  @override
  String get addToFavorites => 'Add to Favorites';

  @override
  String get allLocations => 'All Locations';

  @override
  String get browseAllConnectedCloudSites =>
      'Browse all connected cloud sites and local drives in one place';

  @override
  String cloudSitesCount(int count) {
    return 'Cloud Sites ($count)';
  }

  @override
  String get noCloudSitesYetConnect =>
      'No cloud sites yet — connect an OpenList/WebDAV server or optionally launch the Local Cloud Aggregation Service for 40+ drives.';

  @override
  String get localCloudAggregationService => 'Local Cloud Aggregation Service';

  @override
  String localDrivesCountHeader(int count) {
    return 'Local Drives ($count)';
  }

  @override
  String get ro => 'RO';

  @override
  String favoritesCountHeader(int count) {
    return 'Favorites ($count)';
  }

  @override
  String history(int count) {
    return 'History ($count)';
  }

  @override
  String get pauseHistoryShort => 'Pause History';

  @override
  String get resumeHistoryShort => 'Resume History';

  @override
  String get clearHistory => 'Clear History';

  @override
  String get rightClickAnyFolderOr =>
      'Right-click any folder or file to star it for quick access';

  @override
  String get inspector => 'Inspector';

  @override
  String get closeInspector => 'Close inspector';

  @override
  String get selectAnItemToInspect => 'Select an item to inspect details.';

  @override
  String get l10nType => 'Type';

  @override
  String get path => 'Path';

  @override
  String get openFolder => 'Open Folder';

  @override
  String get shareDirectLink => 'Share Link';

  @override
  String itemsSelected(int count) {
    return '$count items selected';
  }

  @override
  String get fileCountColumn => 'Files';

  @override
  String get folders => 'Folders';

  @override
  String get totalSize => 'Total size';

  @override
  String batchDownloadCount(int count) {
    return 'Download ($count)';
  }

  @override
  String batchDeleteCount(int count) {
    return 'Delete ($count)';
  }

  @override
  String get chooseDownloadFolder => 'Choose Download Folder';

  @override
  String queuedFileSForDownload(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Queued $count files for download',
      one: 'Queued 1 file for download',
    );
    return '$_temp0';
  }

  @override
  String get saveFileAs => 'Save File As';

  @override
  String get saveFileTo => 'Save File To';

  @override
  String get destinationPath => 'Destination path';

  @override
  String queuedDownload(String name, String destination) {
    return 'Queued download: $name -> $destination';
  }

  @override
  String cutItemSPressCtrl(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Cut $count items — press Ctrl+V or paste in destination',
      one: 'Cut 1 item — press Ctrl+V or paste in destination',
    );
    return '$_temp0';
  }

  @override
  String copiedItemSPressCtrl(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Copied $count items — press Ctrl+V or paste in destination',
      one: 'Copied 1 item — press Ctrl+V or paste in destination',
    );
    return '$_temp0';
  }

  @override
  String queuedItemSForTransfer(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Queued $count items for transfer',
      one: 'Queued 1 item for transfer',
    );
    return '$_temp0';
  }

  @override
  String movedItemSHere(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Moved $count items here',
      one: 'Moved 1 item here',
    );
    return '$_temp0';
  }

  @override
  String copiedItemSHere(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Copied $count items here',
      one: 'Copied 1 item here',
    );
    return '$_temp0';
  }

  @override
  String queuedFileSForTransfer(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Queued $count files for transfer',
      one: 'Queued 1 file for transfer',
    );
    return '$_temp0';
  }

  @override
  String movedItemSToRight(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Moved $count items to right pane',
      one: 'Moved 1 item to right pane',
    );
    return '$_temp0';
  }

  @override
  String copiedItemSToRight(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Copied $count items to right pane',
      one: 'Copied 1 item to right pane',
    );
    return '$_temp0';
  }

  @override
  String get customTransferSpeedLimit => 'Custom Transfer Speed Limit';

  @override
  String get limitInMbS0 => 'Limit in MB/s (0 = unlimited)';

  @override
  String copiedLocalProxyStreamUrl(String name) {
    return 'Copied local proxy stream URL: $name';
  }

  @override
  String get noMediaServersConnectedYet => 'No Media Servers Connected Yet';

  @override
  String get connectAnOpenlistOrWebdav =>
      'Connect an OpenList or WebDAV site to browse, stream, and transfer files at full speed.';

  @override
  String get addFirstSite => 'Add First Site';

  @override
  String get openSetupWizard => 'Open Setup Wizard';

  @override
  String get currentFolderOrSiteIs => 'Current folder or site is read-only';

  @override
  String get cannotPasteClipboardItemsHere =>
      'Cannot paste clipboard items here';

  @override
  String get backAltLeft => 'Back (Alt+Left)';

  @override
  String get forwardAltRight => 'Forward (Alt+Right)';

  @override
  String get backToAllLocations => 'All Locations';

  @override
  String get allLocationsShort => 'All';

  @override
  String get addCurrentFolderToFavorites => 'Add folder to Favorites';

  @override
  String get favoritesNavLabel => 'Favorites';

  @override
  String get recentHistory => 'Recent History';

  @override
  String get filterPageEnterToSearch => 'Filter page · Enter to search all';

  @override
  String get filterCurrentFolder => 'Filter current folder…';

  @override
  String get searchEntireServerEnter => 'Search entire server (Enter)';

  @override
  String get clearSearch => 'Clear search';

  @override
  String get hideDotfiles => 'Hide dotfiles';

  @override
  String get showHiddenDotfiles => 'Show hidden dotfiles';

  @override
  String get cloudOfflineDownload => 'Cloud Offline Download';

  @override
  String get readOnlyAccount => 'Read-only account';

  @override
  String get readOnlyCannotCreateFolder => 'Read-only account';

  @override
  String get noCloudSitesYet => 'No cloud sites yet';

  @override
  String get localLocationsLabel => 'Local Drives';

  @override
  String get addOrRestoreLocalFolders => 'Add or restore local folders';

  @override
  String get removeFromSidebar => 'Remove from sidebar';

  @override
  String get unpin => 'Unpin';

  @override
  String get localEngineRunning => 'Local Engine · Running';

  @override
  String get localEngineStarting => 'Local Engine · Starting…';

  @override
  String get localEngineStopped => 'Local Engine · Stopped';

  @override
  String get stopLocalEngine => 'Stop Local Engine';

  @override
  String get startLocalEngine => 'Start Local Engine';

  @override
  String get openWebuiAdminConsole => 'Open WebUI Admin';

  @override
  String get localEngineConsole => 'Local Engine Console…';

  @override
  String get removeFromSidebarTitle => 'Remove from Sidebar';

  @override
  String get pinLocalFolder => 'Pin Local Folder…';

  @override
  String restore(String label) {
    return 'Restore $label';
  }

  @override
  String get restoreAllDefaults => 'Restore All Defaults';

  @override
  String get chooseFolderToPin => 'Choose folder to pin';

  @override
  String get closeSplitPane => 'Close Split View';

  @override
  String get select => 'Select';

  @override
  String get copyLeft => 'Copy Left';

  @override
  String get moveLeft => 'Move Left';

  @override
  String get tapOnAnyFolderOr => 'Tap ⋮ on any folder or file to star it here';

  @override
  String get reEnableHistoryRecordingFrom =>
      'Re-enable history recording from the top bar';

  @override
  String get tapToGrantFullStorage => 'Tap to grant full storage access';

  @override
  String get welcomeToOrbis => 'Welcome to Orbis';

  @override
  String get addYourFirstSite => 'Add your first site';

  @override
  String get share => 'Share';

  @override
  String get l10nExternal => 'External';

  @override
  String cutItemS(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Cut $count items',
      one: 'Cut 1 item',
    );
    return '$_temp0';
  }

  @override
  String copiedItemS(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Copied $count items',
      one: 'Copied 1 item',
    );
    return '$_temp0';
  }

  @override
  String get paste => 'Paste';

  @override
  String activeTransfersDetail(int count, String detail) {
    return '$count active · $detail';
  }

  @override
  String get searchMediaLibrary => 'Search Media Library';

  @override
  String get typeMovieOrAnimeTitle =>
      'Type movie or anime title and press Enter';

  @override
  String get clearSearchButton => 'Clear';

  @override
  String couldNotStartPairingServer(Object error) {
    return 'Could not start pairing server: $error';
  }

  @override
  String get switchMediaServer => 'Switch Media Server';

  @override
  String get scanToPairWithPhone => 'Scan to Pair with Phone';

  @override
  String get msg1ConnectPhoneToThe =>
      '1. Connect phone to the same Wi-Fi\n2. Scan QR or open URL in browser\n3. Enter PIN to push OpenList / WebDAV config';

  @override
  String get oneTimePin => 'ONE-TIME PIN';

  @override
  String get pressBackAgainToExitTv => 'Press BACK again to exit Orbis';

  @override
  String get useScanToPairAbove =>
      'Use \"Scan to pair\" above to add an OpenList / WebDAV site';

  @override
  String get loadingFullDirectoryIndex => 'Loading full directory index…';

  @override
  String noMediaFilesHereNon(int count) {
    return 'No media files here ($count non-media files hidden)';
  }

  @override
  String noItemsInThisFolder(String bucket) {
    return 'No \"$bucket\" items in this folder';
  }

  @override
  String get thisFolderIsEmpty => 'This folder is empty';

  @override
  String get scanQrToAddSite => 'Scan QR to Add Site';

  @override
  String get showAllFiles => 'Show All Files';

  @override
  String get goUp => 'Go Up';

  @override
  String get folderBadge => 'FOLDER';

  @override
  String get openCardHint => 'OPEN';

  @override
  String get playView => 'PLAY / VIEW';

  @override
  String get enterFolderToBrowse => 'Enter folder to browse';

  @override
  String get continueWatching => 'Continue Watching';

  @override
  String get stored => 'Stored';

  @override
  String get deflated => 'Deflated';

  @override
  String method(int methodId) {
    return 'Method $methodId';
  }

  @override
  String get noServerSelected => 'No server selected';

  @override
  String extractFailed(Object error) {
    return 'Extract failed: $error';
  }

  @override
  String extractedImagePreviewUnavailable(String size) {
    return 'Extracted $size (image preview unavailable)';
  }

  @override
  String showingFirst256KbOf(String size) {
    return 'Showing first 256 KB of $size';
  }

  @override
  String get archiveListView => 'Archive list view';

  @override
  String get retry => 'Retry';

  @override
  String page(int pageNumber, String name, String size) {
    return 'Page $pageNumber: $name ($size)';
  }

  @override
  String localArchiveFiles(int count, String size) {
    return 'Local Archive · $count files · $size';
  }

  @override
  String onlinePeekFiles(int count, String size) {
    return 'Online Peek · $count files · $size';
  }

  @override
  String get comicMode => 'Comic Mode';

  @override
  String directoryIndexedUsingOnlyBandwidth(String size, String percent) {
    return 'Directory indexed using only $size ($percent% bandwidth saved — no full download).';
  }

  @override
  String get peek => 'Peek';

  @override
  String get extract => 'Extract';

  @override
  String get chapters => 'chapters';

  @override
  String get light => 'Light';

  @override
  String get sepia => 'Sepia';

  @override
  String get dark => 'Dark';

  @override
  String get decreaseFontSize => 'Decrease font size';

  @override
  String get increaseFontSize => 'Increase font size';

  @override
  String get tableOfContents => 'Table of Contents';

  @override
  String get streamingEpubIndexViaHttp =>
      'Streaming EPUB index via HTTP Range…';

  @override
  String get thisChapterContainsNoReadable =>
      'This chapter contains no readable text.';

  @override
  String get previous => 'Previous';

  @override
  String chPx(int current, int total, int fontSize) {
    return 'Ch $current / $total · ${fontSize}px';
  }

  @override
  String get next => 'Next';

  @override
  String get previousImage => 'Previous image';

  @override
  String get nextImage => 'Next image';

  @override
  String get zoomOut => 'Zoom out';

  @override
  String get fitPage => 'Fit page';

  @override
  String get zoomIn => 'Zoom in';

  @override
  String get previousPage => 'Previous page';

  @override
  String get nextPage => 'Next page';

  @override
  String get truncatedTo256Kb => 'truncated to 256 KB';

  @override
  String get switchedToMedia3HwEngine => 'Switched to Media3 HW Engine';

  @override
  String get switchedToLibmpvSubtitleEngine =>
      'Switched to libmpv Subtitle Engine';

  @override
  String get muted => 'Muted';

  @override
  String get volume => 'Volume';

  @override
  String get noSubtitleTracks => 'No subtitle tracks';

  @override
  String get brightness => 'Brightness';

  @override
  String get paused => 'Paused';

  @override
  String get playing => 'Playing';

  @override
  String get switchingEngineResuming => 'Switching engine & resuming…';

  @override
  String seekStepS(int seconds) {
    return 'Seek step: ${seconds}s';
  }

  @override
  String get playbackError => 'Playback error';

  @override
  String get retryPlayback => 'Retry';

  @override
  String get more => 'More';

  @override
  String get previousEpisode => 'Previous episode';

  @override
  String seekBackS(int seconds) {
    return 'Seek back ${seconds}s';
  }

  @override
  String seekForwardS(int seconds) {
    return 'Seek forward ${seconds}s';
  }

  @override
  String get nextEpisode => 'Next episode';

  @override
  String get hotSwitchEngineMedia3Libmpv =>
      'Hot-switch engine (Media3 / libmpv, keeps position)';

  @override
  String get aspectRatioHwDecodeSeek => 'Aspect Ratio / HW Decode / Seek Step';

  @override
  String get unmuteM => 'Unmute (M)';

  @override
  String get muteM => 'Mute (M)';

  @override
  String get bluRayPgs => 'Blu-ray PGS';

  @override
  String get dvdVobsub => 'DVD VobSub';

  @override
  String get assSsa => 'ASS/SSA';

  @override
  String get defaultAudioStream => 'Default audio stream';

  @override
  String get aspectRatio => 'Aspect Ratio';

  @override
  String get hardwareDecoding => 'Hardware Decoding';

  @override
  String get hotSwitchEngine => 'Hot-Switch Engine';

  @override
  String get playbackOptions => 'Playback Options';

  @override
  String get seekForwardBackStep => 'Seek Forward / Back Step';

  @override
  String sidecarRunningSummary(String url, String extra) {
    return 'Running · $url$extra';
  }

  @override
  String get installedStopped => 'Installed · Stopped';

  @override
  String get notInstalledOnDemand40 =>
      'Not installed · On-demand 40+ cloud & protocol engine';

  @override
  String get localCloudServiceSubtitle => 'Local Cloud Aggregation Service';

  @override
  String get manageLocalService => 'Manage Local Service';

  @override
  String get mount40CloudDrivesLocally =>
      'Mount 40+ cloud drives locally without a separate NAS (optional if you already use a remote OpenList)';

  @override
  String get manage => 'Manage';

  @override
  String get allowLanAccessMobileTv => 'Allow LAN Access (Mobile / TV)';

  @override
  String get playerTouchGestures => 'Player Touch Gestures';

  @override
  String get brightnessVolumeSwipesDoubleTap =>
      'Brightness/volume swipes, double-tap seek & long-press speed';

  @override
  String get leftVerticalSwipe => 'Left Vertical Swipe';

  @override
  String get rightVerticalSwipe => 'Right Vertical Swipe';

  @override
  String get doubleTapSidesToSeek => 'Double-Tap Sides to Seek';

  @override
  String get longPressSpeedBoost => 'Long-Press Speed Boost';

  @override
  String get playbackVideoEngineTuning => 'Playback & Video Engine Tuning';

  @override
  String get stepUsedBySeekButtons =>
      'Step used by seek buttons, arrow keys, and side double-taps';

  @override
  String get msg5Seconds => '5 seconds';

  @override
  String get msg10SecondsDefault => '10 seconds (Default)';

  @override
  String get msg15Seconds => '15 seconds';

  @override
  String get msg30Seconds => '30 seconds';

  @override
  String get msg60Seconds => '60 seconds';

  @override
  String get customSeconds => 'Custom seconds…';

  @override
  String get externalPlayerDirectStream => 'External Player (Direct Stream)';

  @override
  String get autoDetectIinaPotplayerMpv =>
      'Auto-detect (IINA / PotPlayer / mpv / VLC / OS default)';

  @override
  String get auto => 'Auto';

  @override
  String get selectExternalMediaPlayer => 'Select External Media Player';

  @override
  String get choose => 'Choose…';

  @override
  String get subtitlesAntiGarble => 'Subtitles & Anti-Garble';

  @override
  String get system => 'System';

  @override
  String get systemDefault => 'System Default';

  @override
  String shortcutsCountSummary(int fileManagerCount, int playerCount) {
    return '$fileManagerCount File Manager · $playerCount Player shortcuts (click any key to rebind)';
  }

  @override
  String get mouseGestures => 'Mouse Gestures';

  @override
  String get fileManagerShortcuts => 'File Manager Shortcuts';

  @override
  String get playerShortcuts => 'Player Shortcuts';

  @override
  String get privacySecurityAbout => 'Privacy, Security & About';

  @override
  String get crossDeviceConfigSyncImport =>
      'Cross-Device Config Sync (Import / Export)';

  @override
  String get exportQrJsonSiteBundle =>
      'Export QR/JSON site bundle (passwords off by default) or import from another device';

  @override
  String get runSetupWizardAgain => 'Run Setup Wizard Again';

  @override
  String get walkThroughThemeSiteSetup =>
      'Walk through theme, site setup, and playback presets';

  @override
  String get browsing => 'Browsing';

  @override
  String get msg5s => '5s';

  @override
  String get msg10sDefault => '10s (Default)';

  @override
  String get msg15s => '15s';

  @override
  String get msg30s => '30s';

  @override
  String get msg60s => '60s';

  @override
  String get custom => 'Custom…';

  @override
  String get playerGestures => 'Player Gestures';

  @override
  String doubleTapLeftRightThird(int seconds) {
    return 'Double-tap left/right third to seek ±${seconds}s';
  }

  @override
  String get advancedPlaybackTuning => 'Advanced Playback Tuning';

  @override
  String get crossDeviceConfigSyncDetail => 'Cross-Device Config Sync';

  @override
  String get newTab => 'New Tab';

  @override
  String get closeTab => 'Close Tab';

  @override
  String get refreshFolder => 'Refresh Folder';

  @override
  String get focusSearch => 'Focus Search';

  @override
  String get goToParentFolder => 'Go to Parent Folder';

  @override
  String get newFolderButton => 'New Folder';

  @override
  String get copySelection => 'Copy Selection';

  @override
  String get cutSelection => 'Cut Selection';

  @override
  String get pasteHere => 'Paste Here';

  @override
  String get deleteSelection => 'Delete Selection';

  @override
  String get selectAllInFolder => 'Select All';

  @override
  String get toggleListGridView => 'Toggle List / Grid View';

  @override
  String get toggleSplitViewTooltip => 'Toggle Split View';

  @override
  String get toggleTransferQueue => 'Toggle Transfer Queue';

  @override
  String get toggleInspectorPane => 'Toggle Inspector Pane';

  @override
  String get playPause => 'Play / Pause';

  @override
  String get toggleFullscreen => 'Toggle Fullscreen';

  @override
  String get seekBackward => 'Seek Backward';

  @override
  String get seekForward => 'Seek Forward';

  @override
  String get volumeUp => 'Volume Up';

  @override
  String get volumeDown => 'Volume Down';

  @override
  String get muteUnmute => 'Mute / Unmute';

  @override
  String get previousEpisodeShortcut => 'Previous Episode';

  @override
  String get nextEpisodeShortcut => 'Next Episode';

  @override
  String get decreaseSpeed => 'Decrease Speed';

  @override
  String get increaseSpeed => 'Increase Speed';

  @override
  String get resetSpeed10x => 'Reset Speed (1.0x)';

  @override
  String get cycleSubtitleTrack => 'Cycle Subtitle Track';

  @override
  String get cycleAspectRatio => 'Cycle Aspect Ratio';

  @override
  String get screenBrightness => 'Screen Brightness';

  @override
  String get mediaVolume => 'Media Volume';

  @override
  String get disabled => 'Disabled';

  @override
  String get customSeekStepSeconds => 'Custom Seek Step (Seconds)';

  @override
  String get secondsRangeHint => 'Seconds (1–300)';

  @override
  String get autoShort => 'Auto';

  @override
  String noteIsAlsoAssignedTo(String shortcut, String action) {
    return 'Note: \"$shortcut\" is also assigned to \"$action\"';
  }

  @override
  String get chooseAppCacheDirectory => 'Choose App Cache Directory';

  @override
  String get setAppCacheDirectory => 'Set App Cache Directory';

  @override
  String get localFolderPath => 'Local folder path';

  @override
  String get change => 'Change';

  @override
  String get resetToDefault => 'Reset to default';

  @override
  String get manageCache => 'Manage Cache';

  @override
  String get appCacheDirectory => 'App Cache Directory';

  @override
  String unifiedCacheForExternalApp(String path) {
    return 'Unified cache for external-app staging, thumbnails & preview temp files: $path';
  }

  @override
  String stagedFiles(int count) {
    return '$count staged files';
  }

  @override
  String dirCaches(int count) {
    return '$count dir caches';
  }

  @override
  String get artworkCache => 'artwork cache';

  @override
  String archiveIndexes(int count) {
    return '$count archive indexes';
  }

  @override
  String cleared(String summary) {
    return 'Cleared: $summary';
  }

  @override
  String get manageAppCache => 'Manage App Cache';

  @override
  String get chooseCacheTypesToClear =>
      'Choose cache types to clear. Sites, favorites, history & transfers stay safe.';

  @override
  String get externalOpenPreviewStaging => 'External-Open & Preview Staging';

  @override
  String filesSummaryCount(int count, String size) {
    return '$count files · $size';
  }

  @override
  String get directoryListingCache => 'Directory Listing Cache';

  @override
  String cachedDirs(int count, String entries) {
    return '$count cached dirs · $entries';
  }

  @override
  String get imageCoverThumbnailCache => 'Image & Cover Thumbnail Cache';

  @override
  String ramImgsCoversDisk(
    int imageCount,
    String imageSize,
    int coverCount,
    String diskSize,
  ) {
    return 'RAM $imageCount imgs ($imageSize) · $coverCount covers · Disk $diskSize';
  }

  @override
  String get archiveIndexCache => 'Archive & Index Cache';

  @override
  String parsedArchiveCentralDirectories(int count) {
    return '$count parsed archive central directories';
  }

  @override
  String get clearAll => 'Clear All';

  @override
  String get clearing => 'Clearing…';

  @override
  String get clearSelected => 'Clear Selected';

  @override
  String get playback => 'Playback';

  @override
  String get subtitlesAudio => 'Subtitles & Audio';

  @override
  String get browsingLook => 'Browsing & Look';

  @override
  String get switchToSoftwareDecodeIf =>
      'Switch to software decode if a video exhibits artifacts';

  @override
  String get pressOkToCycle5s =>
      'Press OK to cycle: 5s / 10s / 15s / 30s / 60s';

  @override
  String get l10nOn => 'On';

  @override
  String get off => 'Off';

  @override
  String get mediaOnlyFilterVideoAudio =>
      'Media-Only Filter (Video / Audio / Photo)';

  @override
  String get hidesNfoAssSrtAnd =>
      'Hides .nfo / .ass / .srt and cover sidecar clutter on TV';

  @override
  String get showAll => 'Show All';

  @override
  String get pressOkToCycleSystem =>
      'Press OK to cycle System / Simplified Chinese / English';

  @override
  String get selectivelyClearDirectoryArtworkStaging =>
      'Selectively clear directory, artwork, staging & archive caches';

  @override
  String get manageCacheAction => 'Manage';

  @override
  String get generateSyncQrOrImport =>
      'Generate sync QR or import site config bundle';

  @override
  String get l10nSync => 'Sync';

  @override
  String get reOpenTheWelcomeGuide =>
      'Re-open the welcome guide & phone QR pairing flow';

  @override
  String get launch => 'Launch';

  @override
  String get enterAtLeastOneDownload =>
      'Enter at least one download URL (one per line).';

  @override
  String get noOfflineDownloadToolsAre =>
      'No offline download tools are enabled on this OpenList server.';

  @override
  String submittedCloudOfflineTaskS(int count, String tool) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Submitted $count cloud offline tasks via $tool',
      one: 'Submitted 1 cloud offline task via $tool',
    );
    return '$_temp0';
  }

  @override
  String get addOpenListOfflineDownload => 'Add Cloud Offline Download';

  @override
  String get downloadUrlsOnePerLine =>
      'Download URLs (one per line: HTTP / Magnet / ED2K)';

  @override
  String get targetCloudDirectory => 'Target Cloud Directory';

  @override
  String get tool => 'Tool';

  @override
  String get none => 'None';

  @override
  String get deletePolicy => 'Delete Policy';

  @override
  String get deleteOnSucceed => 'Delete on succeed';

  @override
  String get deleteOnFail => 'Delete on fail';

  @override
  String get neverDelete => 'Never delete';

  @override
  String get alwaysDelete => 'Always delete';

  @override
  String get submitTask => 'Submit Task';

  @override
  String get pending => 'Pending';

  @override
  String get transferStatusRunning => 'Running';

  @override
  String get completed => 'Completed';

  @override
  String get failed => 'Failed';

  @override
  String get cancelled => 'Cancelled';

  @override
  String sLeft(int seconds) {
    return '${seconds}s left';
  }

  @override
  String mSLeft(int minutes, int seconds) {
    return '${minutes}m ${seconds}s left';
  }

  @override
  String hMLeft(int hours, int minutes) {
    return '${hours}h ${minutes}m left';
  }

  @override
  String get localTransfersTab => 'Local';

  @override
  String get offline => 'Offline';

  @override
  String get cloudOffline => 'Cloud Offline';

  @override
  String get noTransfersYet => 'No transfers yet';

  @override
  String get downloadsUploadsAndCrossSite =>
      'Downloads, uploads, and cross-site copies will appear here';

  @override
  String get noOfflineDownloadToolsConfigured =>
      'No offline download tools configured';

  @override
  String get accountLacksOfflineDownloadPermission =>
      'Account lacks offline download permission';

  @override
  String get noCloudOfflineTasksYet => 'No cloud offline tasks yet';

  @override
  String get newOfflineTask => 'New Offline Task';

  @override
  String get canceled => 'Canceled';

  @override
  String get offlineStatusDownloading => 'Running';

  @override
  String get retrying => 'Retrying';

  @override
  String get remove => 'Remove';

  @override
  String couldNotOpen(String name) {
    return 'Could not open: $name';
  }

  @override
  String location(String path) {
    return 'Location: $path';
  }

  @override
  String get pause => 'Pause';

  @override
  String get playAction => 'Play';

  @override
  String get resume => 'Resume';

  @override
  String get moreActions => 'More actions';

  @override
  String get openWithSystemApp => 'Open with System App';

  @override
  String get showInFolder => 'Show in Folder';

  @override
  String get removeRecord => 'Remove Record';

  @override
  String get appearance => 'Appearance';

  @override
  String get connectServer => 'Connect Server';

  @override
  String get ready => 'Ready';

  @override
  String get highPerformanceOpenlistWebdavMedia =>
      'High-performance OpenList & WebDAV media client';

  @override
  String get skipForNow => 'Skip for now';

  @override
  String get skip => 'Skip';

  @override
  String get setUpYourAppearanceLanguage =>
      'Set up your appearance, language, and first OpenList / WebDAV site in under a minute.';

  @override
  String get nextConnectServer => 'Next: Connect Server';

  @override
  String get wizardStepBack => 'Back';

  @override
  String get connectYourFirstSite => 'Connect Your First Site';

  @override
  String get later => 'Later';

  @override
  String get connectContinue => 'Connect & Continue';

  @override
  String get youReAllSet => 'You’re All Set!';

  @override
  String connectedPasswordStoredInOs(String name) {
    return 'Connected: $name (password stored in OS Keychain)';
  }

  @override
  String connectedPasswordInSessionMemory(String name) {
    return 'Connected: $name (protected in session memory; OS keyring unavailable)';
  }

  @override
  String get youCanAddOpenlistOr =>
      'You can add OpenList or WebDAV servers anytime.';

  @override
  String get balanced => 'Balanced';

  @override
  String get high => 'High';

  @override
  String get desktopQuickShortcuts => 'Desktop Quick Shortcuts';

  @override
  String get ctrlTNewTabCtrl =>
      'Ctrl+T New Tab  ·  Ctrl+F Quick Filter  ·  Space Play/Pause  ·  F Fullscreen';

  @override
  String get startUsingOrbis => 'Start Using Orbis';

  @override
  String setupWizardStepProgress(int step) {
    return 'Setup Wizard · Step $step of 3';
  }

  @override
  String get skipWizard => 'Skip';

  @override
  String get welcomeToOrbisTv => 'Welcome to Orbis TV';

  @override
  String get streamDirectlyFromOpenlistWebdav =>
      'Stream directly from OpenList & WebDAV with hardware Media3 4K HDR decoding and instant phone QR pairing.';

  @override
  String get nextPairWithPhone => 'Next: Pair with Phone  →';

  @override
  String get pressOkToCycle => 'Press OK to cycle';

  @override
  String get scanWithPhoneToPush => 'Scan with Phone to Push Server Config';

  @override
  String get tvOnboardingPairingSteps =>
      '1. Connect phone to the same Wi-Fi\n2. Scan QR or open the URL below\n3. Enter the PIN & submit — TV advances automatically!';

  @override
  String get enterManually => 'Enter Manually';

  @override
  String get pairLater => 'Pair Later';

  @override
  String connectedTo(String name) {
    return 'Connected to \"$name\"';
  }

  @override
  String get orbisTvIsReady => 'Orbis TV Is Ready';

  @override
  String get dPadToBrowseOk =>
      'D-pad to browse · OK to play with hardware decode · BACK to go up (double-back to exit)';

  @override
  String get launchMediaLibrary => 'Launch Media Library';

  @override
  String get localOpenlist => 'Local OpenList';

  @override
  String get permissionDeniedThisAccountDoes =>
      'Permission denied — you do not have access to this folder or operation.';

  @override
  String get anItemWithTheSame =>
      'An item with the same name already exists at the destination.';

  @override
  String get authenticationFailedOrSessionExpired =>
      'Authentication failed or session expired. Check your site credentials.';

  @override
  String get thisFolderIsPasswordProtected =>
      'This folder is password-protected.';

  @override
  String get itemNotFoundItMay =>
      'Item not found — it may have been moved or deleted.';

  @override
  String get rateLimitedByServerHttp =>
      'Rate limited by server (HTTP 429). Please retry shortly.';

  @override
  String get thisOperationIsNotSupported =>
      'This operation is not supported by the active storage backend.';

  @override
  String get uploadRejectedFileExceedsServer =>
      'Upload rejected: file exceeds server or proxy size limit (HTTP 413).';

  @override
  String get uploadTimedOutAtReverse =>
      'Upload timed out at reverse proxy (HTTP 524).';

  @override
  String get webdavServerReturnedHttp500 =>
      'WebDAV server returned HTTP 500. If this backend is OpenList, switch to the native OpenList protocol.';

  @override
  String get networkConnectionFailedOrTimed =>
      'Network connection failed or timed out. Check your server URL and connectivity.';

  @override
  String get operationFailedPleaseRetry => 'Operation failed. Please retry.';

  @override
  String couldNotOpenWithA(String name) {
    return 'Could not open $name with a native app';
  }

  @override
  String launchingExternalPlayerWithDirect(int count) {
    return 'Launching external player with direct link (+$count companion tracks)…';
  }

  @override
  String get passingDirectStreamLinkTo =>
      'Passing direct stream link to external player…';

  @override
  String get couldNotLaunchAnExternal =>
      'Could not launch an external player automatically. Copy the direct link or pick an option below.';

  @override
  String thisStreamRequiresAuthenticationRaw(String protocol) {
    return 'This $protocol stream requires authentication; raw URLs typically return 401 in external players.';
  }

  @override
  String get thisStreamRequiresCustomHttp =>
      'This stream requires custom HTTP headers and may return 403 if opened directly.';

  @override
  String get largeFileExternalOpen => 'Large File External Open';

  @override
  String isNonStreamingFilesMust(String name, String size) {
    return '\"$name\" is $size. Non-streaming files must be downloaded into local cache before opening in a native app. Continue?';
  }

  @override
  String get copyLink => 'Copy Link';

  @override
  String get downloadOpen => 'Download & Open';

  @override
  String get openInExternalPlayer => 'Open in External Player';

  @override
  String get onDesktopYouCanStream =>
      'On Desktop you can stream via Orbis local keep-alive proxy (instant playback without downloading; keep Orbis open while watching).';

  @override
  String get copyDirectUrl => 'Copy Direct URL';

  @override
  String get streamViaLocalProxy => 'Stream via Local Proxy';

  @override
  String get tryDirectAnyway => 'Try Direct Anyway';

  @override
  String downloadAndOpenWithSize(String sizeSuffix) {
    return 'Download & Open$sizeSuffix';
  }

  @override
  String get couldNotLaunchExternalPlayer => 'Could not launch external player';

  @override
  String get couldNotLaunchExternalPlayerShort =>
      'Could not launch external player';

  @override
  String cachingSeeTransfersWillOpen(String name) {
    return 'Caching $name (see Transfers), will open when ready…';
  }

  @override
  String couldNotOpenInA(String name) {
    return 'Could not open $name in a native app';
  }

  @override
  String seekBackwardSeconds(Object seconds) {
    return 'Seek backward $seconds seconds';
  }

  @override
  String seekForwardSeconds(Object seconds) {
    return 'Seek forward $seconds seconds';
  }

  @override
  String get resetZoomAction => 'Reset zoom';

  @override
  String get zoomInAction => 'Zoom in';

  @override
  String get zoomOutAction => 'Zoom out';

  @override
  String get downloadImageAction => 'Download image';

  @override
  String get shareImageAction => 'Open / Share externally';

  @override
  String get media3HwdecAuto => 'Auto Hardware (Recommended)';

  @override
  String get media3HwdecSw => 'Software (FFmpeg)';

  @override
  String get media3HdrAuto => 'Auto (Native HDR / HW Map)';

  @override
  String get media3HdrForce => 'Force SDR / GL Tone-Map';

  @override
  String get media3HdrSubtitle =>
      'Auto uses native HDR, Android 12+ HW SDR, or TV VOP; use Force GL for washed-out Android 10–11 SDR displays';

  @override
  String get media3EngineSummary =>
      'Android uses the unified Media3 + NextLib engine: native 4K HDR hardware decode, TrueHD/DTS audio, libass styled ASS subtitles & live offset.';

  @override
  String get androidSubtitlesAutoHint =>
      'Auto UTF-8 / GBK / Big5 / Shift-JIS transcoding & native libass .ass subtitle rendering';

  @override
  String get pressOkToCycleSubtitlePos =>
      'Press OK to cycle vertical position (85% / 90% / 95% / 100%)';

  @override
  String get externalPlayerSyncProgressTitle => 'External Player Progress Sync';

  @override
  String get externalPlayerSyncProgressSubtitle =>
      'Auto-sync resume position when returning from MX / Nova / mpv / VLC';

  @override
  String syncedExternalProgress(Object time) {
    return 'Synced external progress $time';
  }

  @override
  String get syncedExternalCompleted => 'Marked completed from external player';

  @override
  String get playbackErrorFormatTitle =>
      'Format or codec not supported by built-in player';

  @override
  String get playbackErrorFormatHint =>
      'Open in an external player (Kodi / Nova / MX / mpv / VLC) for full codec support.';

  @override
  String get playbackErrorNetworkTitle =>
      'Playback interrupted or network error';

  @override
  String get playbackErrorNetworkHint =>
      'Check network or server connectivity and retry, or try an external player.';

  @override
  String get anomalyVideoUnsupported =>
      'Video codec unsupported by built-in decoder (screen may stay black)';

  @override
  String anomalyVideoUnsupportedCodec(Object codec) {
    return 'Video codec ($codec) is not supported by built-in decoder';
  }

  @override
  String get anomalyAudioUnsupported =>
      'Audio codec unsupported by built-in decoder (playback may be muted)';

  @override
  String anomalyAudioUnsupportedCodec(Object codec) {
    return 'Audio codec ($codec) is not supported by built-in decoder';
  }

  @override
  String get anomalyVideoNoFirstFrame =>
      'Playback is running without video frames (possible decode stall)';

  @override
  String get anomalyGenericHint =>
      'Playback anomaly detected — try an external player';

  @override
  String get dismissAction => 'Dismiss';

  @override
  String get uploadFolder => 'Upload Folder';

  @override
  String get selectFolderToUpload => 'Select folder to upload';

  @override
  String queuedFolderForUpload(Object name) {
    return 'Queued folder \"$name\" for upload';
  }

  @override
  String get sortOrderTooltip => 'Sort order';

  @override
  String get media3BufferSubtitle =>
      'Android Media3 caps in-memory video buffer at 48 MB to prevent OOM on 32-bit TVs';

  @override
  String get subtitleAppearanceTitle => 'Subtitle Appearance';

  @override
  String get subtitleTextOnlyNote =>
      'Scale & vertical position apply to SRT/VTT text subtitles; libass & Blu-ray PGS keep native styling';

  @override
  String get appCacheTitle => 'App Cache';

  @override
  String get appCacheMobileSubtitle =>
      'Inspect and selectively clear directory cache, artwork, archive indexes & temp files';

  @override
  String get uploadInsufficientSpace =>
      'Not enough free storage space to stage the selected file for upload';

  @override
  String conflictDialogTitle(Object current, Object total) {
    return 'Name Conflict ($current / $total)';
  }

  @override
  String conflictExistsSubtitle(Object name) {
    return '\"$name\" already exists in the destination';
  }

  @override
  String get conflictSourceLabel => 'Source';

  @override
  String get conflictExistingLabel => 'Existing';

  @override
  String get conflictFolderOverwriteWarn =>
      'Replacing will overwrite the existing destination folder and all of its contents';

  @override
  String get conflictSameLocationHint =>
      'Source and destination are the same folder; overwrite is disabled to prevent data loss';

  @override
  String conflictKeepBothPreview(Object name) {
    return 'Keep both will save as: $name';
  }

  @override
  String conflictApplyToRemaining(Object count) {
    return 'Apply this choice to all $count remaining conflicts';
  }

  @override
  String get conflictKeepBoth => 'Keep both';

  @override
  String get conflictOverwrite => 'Overwrite';

  @override
  String get conflictReplaceFolder => 'Replace folder';

  @override
  String conflictAllSkipped(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Skipped all $count conflicting items',
      one: 'Skipped 1 conflicting item',
    );
    return '$_temp0';
  }

  @override
  String get moveRight => 'Move Right';

  @override
  String get copyToLeftPane => 'Copy to left pane';

  @override
  String get moveToLeftPane => 'Move to left pane';

  @override
  String get copyToRightPane => 'Copy to right pane';

  @override
  String get moveToRightPane => 'Move to right pane';

  @override
  String get twoFactorRequiredTitle => 'Two-Factor Authentication (2FA)';

  @override
  String get twoFactorRequiredError =>
      'Two-factor authentication required. Enter the 6-digit code from your authenticator app.';

  @override
  String get twoFactorCodeLabel => '2FA Verification Code';

  @override
  String get twoFactorCodeHint => '6-digit code';

  @override
  String twoFactorEnterCodePrompt(Object site) {
    return '\"$site\" requires two-factor verification or its session expired. Enter the 6-digit code from your authenticator app:';
  }

  @override
  String get twoFactorInvalidCode =>
      'Invalid or expired verification code. Please try again.';

  @override
  String get twoFactorVerify => 'Verify & Sign In';

  @override
  String get twoFactorVerifying => 'Verifying…';

  @override
  String get twoFactorTotpSecretLabel => 'Auto-2FA Secret (TOTP, Optional)';

  @override
  String get twoFactorTotpSecretHint =>
      'Base32 key or otpauth:// URI; leave empty to enter 6-digit codes manually';

  @override
  String get twoFactorFormPrompt =>
      'This account requires 2FA. Enter the 6-digit code from your authenticator app to test or save.';

  @override
  String get reorderSites => 'Reorder';

  @override
  String get doneReordering => 'Done';

  @override
  String get dragToReorderSites => 'Drag handles on the right to reorder sites';

  @override
  String get setAsStartupLocation => 'Set as startup location';

  @override
  String get startupLocationBadge => 'Startup';

  @override
  String startupLocationUpdated(Object name) {
    return 'Set \"$name\" as startup location';
  }

  @override
  String get externalVolume => 'External Volume';

  @override
  String get permissionRequiredBadge => 'Permission';

  @override
  String get emptySitesHomeSubtitle =>
      'Connect an OpenList or WebDAV site to manage cloud and local files in one place.';

  @override
  String get moveUp => 'Move up';

  @override
  String get moveDown => 'Move down';

  @override
  String get startupLocationTitle => 'Startup Location';

  @override
  String get startupModeHome => 'Files Home (Recommended)';

  @override
  String get startupModeHomeDesc =>
      'Show Local Storage and Sites overview on every launch';

  @override
  String get startupModeLastVisited => 'Last Visited Location';

  @override
  String get startupModeLastVisitedDesc =>
      'Resume the last browsed storage and folder';

  @override
  String get startupModeSpecific => 'Specific Location';

  @override
  String get startupModeSpecificDesc =>
      'Open a chosen local folder or remote site on launch';

  @override
  String get startupTargetLabel => 'Selected Startup Location';

  @override
  String get chooseStartupLocation => 'Choose Startup Location';

  @override
  String get startupTargetNotSet => 'Not set — tap to choose';

  @override
  String storageUsageSummary(Object used, Object total, Object free) {
    return '$used used / $total total · $free free';
  }

  @override
  String storageUsageAggregated(Object used, Object total, Object count) {
    return '$used used / $total total ($count mounts)';
  }

  @override
  String get tvManageSitesSubtitle =>
      'Use Left/Right to switch, edit, or delete a site';

  @override
  String get tvAddSiteManually => 'Add Manually';

  @override
  String get tvConfirmDeleteSiteTitle => 'Delete Site';

  @override
  String tvConfirmDeleteSiteBody(Object name) {
    return 'Delete \"$name\"? Saved credentials, 2FA sessions, and local directory caches for this site will also be cleared.';
  }

  @override
  String tvPinFocusedItem(Object name) {
    return 'Favorite \"$name\"';
  }

  @override
  String tvUnpinFocusedItem(Object name) {
    return 'Unfavorite \"$name\"';
  }

  @override
  String tvPinCurrentFolder(Object name) {
    return 'Favorite current folder \"$name\"';
  }

  @override
  String tvUnpinCurrentFolder(Object name) {
    return 'Unfavorite current folder \"$name\"';
  }

  @override
  String get tvRefreshFolderAndCovers => 'Refresh Folder & Covers';

  @override
  String tvAddedToFavorites(Object name) {
    return 'Added to Favorites: $name';
  }

  @override
  String tvRemovedFromFavorites(Object name) {
    return 'Removed from Favorites: $name';
  }

  @override
  String get tvFavoritesEmptyHint =>
      'Hold OK (or press Menu) on any poster card, or favorite the current folder above.';

  @override
  String get tvContinueAndFavorites => 'Continue Watching · Favorites';

  @override
  String get tvFormHintLegend =>
      'D-pad to move · OK to edit · Back to exit edit';

  @override
  String get tvPressOkToEdit => 'OK to edit';

  @override
  String get tvPressBackWhenDone => 'Back when done';

  @override
  String get invalidServerUrl =>
      'Please enter a valid http:// or https:// server address.';

  @override
  String get localFilePathLabel => 'Local device file path';

  @override
  String get siteRemovedBadge => 'Site removed';

  @override
  String get siteRemovedCannotOpen =>
      'This site has been removed and can no longer be opened.';

  @override
  String get pdfPasswordPromptTitle => 'Encrypted PDF';

  @override
  String get pdfPasswordPromptHint => 'Enter PDF password';

  @override
  String archiveBinaryEntryNotice(Object size) {
    return 'Binary file ($size) cannot be previewed as plain text.';
  }

  @override
  String get tapToShowControls => 'Show playback controls';

  @override
  String get qrCodeSemanticLabel => 'Configuration QR code';

  @override
  String get sortAscending => 'Ascending';

  @override
  String get sortDescending => 'Descending';

  @override
  String get verifyTwoFactorAction => 'Verify 2FA';

  @override
  String get noSavedAdminPasswordHint =>
      'No saved admin password available to embed.';

  @override
  String get tvUnsupportedLocalSiteNotice =>
      'Local storage favorites from another device cannot be opened on TV.';

  @override
  String get editAction => 'Edit';

  @override
  String get noOpenListSiteYet => 'No OpenList site yet';

  @override
  String get noOpenListSiteOfflineHint =>
      'Add an OpenList site to view and manage cloud offline download tasks here.';

  @override
  String get noServerSelectedError => 'No server selected';

  @override
  String failedToLoadImage(Object error) {
    return 'Failed to load image: $error';
  }

  @override
  String get failedToLoadSubtitle => 'Failed to load subtitle';

  @override
  String get formatPdfDocument => 'PDF Document';

  @override
  String get formatEpubEbook => 'EPUB eBook';

  @override
  String get formatArchiveNonZip => 'Archive (Non-ZIP)';

  @override
  String get formatBinaryFile => 'Binary / File';

  @override
  String get subtitleCodepageAuto => 'Auto (UTF-8 / GBK / Big5)';

  @override
  String get noPlayerAvailable => 'No player available';

  @override
  String get hardwareDecodingOn => 'Hardware decoding ON';

  @override
  String get softwareDecodingOn => 'Software decoding ON';

  @override
  String get externalSubtitle => 'External subtitle';

  @override
  String trackLabel(Object id) {
    return 'Track $id';
  }

  @override
  String get anomalyDecoderFallback => 'Switched to a compatible audio track';

  @override
  String anomalyDecoderFallbackCodec(Object codec) {
    return 'Audio codec ($codec) unsupported — switched to a compatible track';
  }

  @override
  String anomalyDecoderFallbackTrack(Object codec, Object track) {
    return 'Audio codec ($codec) unsupported — switched to $track';
  }

  @override
  String anomalyDecoderFallbackTrackMedia3(Object codec, Object track) {
    return 'Audio codec ($codec) unsupported — switched to $track (switch to Media3 for native decoding)';
  }

  @override
  String dragMoveItemsTo(int count, String target) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Move $count items to $target',
      one: 'Move 1 item to $target',
    );
    return '$_temp0';
  }

  @override
  String dragCopyItemsTo(int count, String target) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Copy $count items to $target',
      one: 'Copy 1 item to $target',
    );
    return '$_temp0';
  }

  @override
  String dragMoveSingleTo(Object target) {
    return 'Move to $target';
  }

  @override
  String dragCopySingleTo(Object target) {
    return 'Copy to $target';
  }

  @override
  String get dragMoveLabel => 'Move';

  @override
  String get dragCannotDropHere => 'Cannot drop here';

  @override
  String get siteActionsTooltip => 'Site actions';

  @override
  String get downloadDirectoryTitle => 'Default Download Directory';

  @override
  String get downloadDirectorySubtitleAsk => 'Ask where to save every time';

  @override
  String downloadDirectorySubtitleAuto(Object dir) {
    return 'Save directly to $dir';
  }

  @override
  String get downloadModeAskEveryTime => 'Ask every time';

  @override
  String get downloadModeDirectSave => 'Save to default directory';

  @override
  String get downloadDirChange => 'Change Folder';

  @override
  String get downloadDirResetDefault => 'Reset to Default';

  @override
  String downloadDirPlatformDefault(Object dir) {
    return 'Platform Default ($dir)';
  }

  @override
  String downloadDirFallbackNotice(Object configured, Object fallback) {
    return 'Configured download folder \"$configured\" is unavailable or read-only; saved to \"$fallback\" instead.';
  }

  @override
  String get downloadDirNeedAllFilesNotice =>
      'Grant All-Files Access permission to choose a custom folder outside app storage.';

  @override
  String get chooseDefaultDownloadFolder => 'Choose Default Download Folder';

  @override
  String get useThisFolder => 'Use This Folder';

  @override
  String get defaultExternalVideoPlayer => 'Default External Video Player';

  @override
  String get defaultExternalAudioPlayer => 'Default External Audio Player';

  @override
  String get externalPlayerAskEveryTime => 'Ask every time (System chooser)';

  @override
  String get externalPlayerNoAppsFound =>
      'No compatible external players detected on this device.';

  @override
  String externalPlayerUnavailableFallback(Object name) {
    return 'Previous default player \"$name\" is no longer available — switched back to system chooser.';
  }

  @override
  String get externalPlayerChooseVideo => 'Choose Default Video Player';

  @override
  String get externalPlayerChooseAudio => 'Choose Default Audio Player';

  @override
  String get externalPlayerDetectedApps => 'Installed Compatible Players';

  @override
  String get markdownSourceView => 'Source view';

  @override
  String get markdownRenderedView => 'Rendered view';

  @override
  String get markdownCopyCode => 'Copy code';

  @override
  String get markdownCodeCopied => 'Code copied';

  @override
  String markdownRemoteImagesBanner(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Contains $count remote images',
      one: 'Contains 1 remote image',
    );
    return '$_temp0';
  }

  @override
  String get markdownLoadRemoteImages => 'Load images';

  @override
  String get markdownLinkCopied => 'Link copied to clipboard';

  @override
  String get markdownUnsafeLinkBlocked => 'Blocked unsafe link';

  @override
  String get dragCancelHint => 'Esc or right-click to cancel';

  @override
  String get dragHoldCtrlWithCancelHint =>
      'Hold Ctrl to copy · Esc / right-click to cancel';

  @override
  String get dragHoldOptionWithCancelHint =>
      'Hold Option to copy · Esc / right-click to cancel';

  @override
  String get dragRejectedSelfOrDescendant => 'Cannot move into itself';

  @override
  String get dragRejectedLocalEngineOffline => 'Local engine stopped';

  @override
  String get shortcutUndo => 'Undo file action';

  @override
  String get shortcutRedo => 'Redo file action';

  @override
  String get dragToResizeSplitPanes =>
      'Drag to resize panes (double-click to reset)';

  @override
  String get undoAction => 'Undo';

  @override
  String get redoAction => 'Redo';

  @override
  String undoSucceededMove(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Undid move of $count items',
      one: 'Undid move of 1 item',
    );
    return '$_temp0';
  }

  @override
  String redoSucceededMove(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Redid move of $count items',
      one: 'Redid move of 1 item',
    );
    return '$_temp0';
  }

  @override
  String undoSucceededCopy(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Undid copy of $count files',
      one: 'Undid copy of 1 file',
    );
    return '$_temp0';
  }

  @override
  String redoSucceededCopy(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Redid copy of $count files',
      one: 'Redid copy of 1 file',
    );
    return '$_temp0';
  }

  @override
  String undoSucceededRename(Object name) {
    return 'Restored name to \"$name\"';
  }

  @override
  String redoSucceededRename(Object name) {
    return 'Renamed to \"$name\" again';
  }

  @override
  String undoSucceededCreateFolder(Object name) {
    return 'Removed new folder \"$name\"';
  }

  @override
  String redoSucceededCreateFolder(Object name) {
    return 'Recreated folder \"$name\"';
  }

  @override
  String createdFolderToast(Object name) {
    return 'Created folder \"$name\"';
  }

  @override
  String renamedItemToast(Object name) {
    return 'Renamed to \"$name\"';
  }

  @override
  String get undoFailedSourceMissing => 'Cannot undo: item no longer exists';

  @override
  String get redoFailedSourceMissing =>
      'Cannot redo: source item no longer exists';

  @override
  String get undoFailedConflict => 'Cannot undo: target name already exists';

  @override
  String get redoFailedConflict => 'Cannot redo: target name already exists';

  @override
  String undoFailedFolderNotEmpty(Object name) {
    return 'Cannot undo: folder \"$name\" is no longer empty';
  }

  @override
  String get undoFailedModifiedExternally =>
      'Cannot undo copy: file was modified externally';

  @override
  String get undoFailedPermissionDenied =>
      'Cannot undo: destination is read-only or permission denied';

  @override
  String undoFailedGeneric(Object error) {
    return 'Undo failed: $error';
  }

  @override
  String redoFailedGeneric(Object error) {
    return 'Redo failed: $error';
  }

  @override
  String get trayShowOrbis => 'Open Orbis';

  @override
  String get trayQuitOrbis => 'Quit Orbis';

  @override
  String transferNotificationMultiTitle(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Orbis · $count active transfers',
      one: 'Orbis · 1 active transfer',
    );
    return '$_temp0';
  }

  @override
  String transferNotificationProgress(int count, int percent) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count transfers in progress · $percent%',
      one: '1 transfer in progress · $percent%',
    );
    return '$_temp0';
  }

  @override
  String transferNotificationRunning(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count transfers in progress…',
      one: '1 transfer in progress…',
    );
    return '$_temp0';
  }

  @override
  String get operationCancelled => 'Operation cancelled.';

  @override
  String upstreamServerError(int status, String detail) {
    return 'Server returned HTTP $status: $detail';
  }

  @override
  String rateLimitedRetryAfter(int seconds) {
    return 'Rate limited by server (HTTP 429). Retry after ${seconds}s.';
  }

  @override
  String get databaseError =>
      'Local database error. Please retry or restart Orbis.';

  @override
  String ioError(String detail) {
    return 'Local file I/O error: $detail';
  }

  @override
  String get credentialVaultHardware => 'OS Keychain (Hardware-backed)';

  @override
  String get credentialVaultSession =>
      'Session Memory Vault (Keychain fallback)';

  @override
  String get localRootHome => 'Home Folder';

  @override
  String get localRootDesktop => 'Desktop';

  @override
  String get localRootDownloads => 'Downloads';

  @override
  String get localRootDocuments => 'Documents';

  @override
  String get localRootInternalStorage => 'Internal Storage';

  @override
  String get localRootDcim => 'DCIM';

  @override
  String get localRootMovies => 'Movies';

  @override
  String get localRootFilesystem => '/';

  @override
  String get fileTypeVideo => 'Video';

  @override
  String get fileTypeAudio => 'Audio';

  @override
  String get fileTypeImage => 'Image';

  @override
  String get fileTypeEpub => 'EPUB eBook';

  @override
  String get fileTypeArchive => 'Archive';

  @override
  String get fileTypeText => 'Text';

  @override
  String get fileTypeOther => 'File';

  @override
  String get capServerSearch => 'Server search';

  @override
  String get capThumbnails => 'Thumbnails';

  @override
  String get capPagination => 'Pagination';

  @override
  String get connectionReadyWebDav => 'Standard WebDAV ready';

  @override
  String connectionSupportsFeatures(String features) {
    return 'Supports $features';
  }

  @override
  String connectionSuccessSummary(int ms, String summary) {
    return 'Connected ($ms ms) · $summary';
  }

  @override
  String get moveToTrash => 'Move to Trash';

  @override
  String get deletePermanently => 'Delete Permanently';

  @override
  String movedItemsToTrash(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Moved $count items to Trash',
      one: 'Moved 1 item to Trash',
    );
    return '$_temp0';
  }

  @override
  String get trashUnavailableTitle => 'Trash Unavailable';

  @override
  String trashUnavailableBody(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          'This volume does not support moving items to Trash. Permanently delete $count selected items instead? This cannot be undone.',
      one: 'This volume does not support moving items to Trash. Permanently delete 1 selected item instead? This cannot be undone.',
    );
    return '$_temp0';
  }

  @override
  String trashFailedMessage(String detail) {
    return 'Could not move items to Trash: $detail';
  }

  @override
  String dropExternalHereToUpload(String target) {
    return 'Drop files or folders to upload to $target';
  }

  @override
  String dropExternalHereToCopy(String target) {
    return 'Drop files or folders to copy to $target';
  }

  @override
  String get dropExternalUnsupported =>
      'Only local files and folders can be dropped into Orbis';

  @override
  String dropExternalSkippedUnsupported(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Skipped $count unsupported items',
      one: 'Skipped 1 unsupported item',
    );
    return '$_temp0';
  }

  @override
  String get dropExternalReadOnly =>
      'Cannot drop files into this read-only location';

  @override
  String get inboundShareInsufficientStorage =>
      'Not enough free storage space to receive shared files';

  @override
  String get inboundShareTextNotSupported =>
      'Orbis can only upload shared files, not plain text';

  @override
  String inboundShareLocalCopied(int count, String target) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Saved $count shared items to $target',
      one: 'Saved 1 shared item to $target',
    );
    return '$_temp0';
  }

  @override
  String get checkForUpdates => 'Check for Updates';

  @override
  String get checkForUpdatesSubtitle =>
      'Manually check GitHub Releases (no background telemetry)';

  @override
  String get checkingForUpdates => 'Checking for updates…';

  @override
  String updateUpToDate(String version) {
    return 'Orbis $version is up to date';
  }

  @override
  String get updateAvailableTitle => 'Update Available';

  @override
  String updateAvailableBody(String latest, String current) {
    return 'Orbis $latest is available (current: $current). Open GitHub Releases to view release notes?';
  }

  @override
  String get openReleasePage => 'Open Release Page';

  @override
  String updateCheckFailed(String detail) {
    return 'Could not check for updates: $detail';
  }

  @override
  String get startWithLocalFiles => 'Start with Local Files';

  @override
  String get fileReadPermissionDenied => 'No permission to read this file.';

  @override
  String get fileLockedOrInUse =>
      'This file is locked or in use by another program.';
}
