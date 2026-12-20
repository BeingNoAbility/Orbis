import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/local_openlist_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/servers/config_sync_dialog.dart';
import 'package:orbis/features/servers/local_openlist_dialog.dart';
import 'package:orbis/features/settings/settings_shared.dart';
import 'package:orbis/src/rust/models.dart';

/// Desktop-dedicated Settings view:
/// - Top 2 essential cards always visible (Appearance & Display, Browsing & Desktop).
/// - Advanced groups tucked inside clean `ExpansionTile` collapsible cards.
/// - Never renders Android-only `Media3` engine toggles.
class DesktopSettingsView extends ConsumerWidget {
  /// Creates the desktop settings view.
  const DesktopSettingsView({required this.capabilities, super.key});

  /// Active platform capabilities.
  final PlatformCapabilities capabilities;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(appSettingsProvider);
    final settingsNotifier = ref.read(appSettingsProvider.notifier);
    final strings = ref.watch(appStringsProvider);
    final secretStore = ref.watch(secretStoreProvider);
    final library = ref.watch(libraryProvider);
    final appVersion = ref.watch(appVersionLabelProvider);
    final isMedia3Only = capabilities.supportsMedia3Engine;
    final normalizedAndroidHwdec = settings.hwdecMode == HwdecMode.disabled
        ? HwdecMode.disabled
        : HwdecMode.autoSafe;
    final subCodepage = ref.watch(subtitleCodepageProvider);
    final subFont = ref.watch(subtitleFontProvider);
    final sidecarState = capabilities.supportsLocalOpenListSidecar
        ? ref.watch(localOpenListProvider)
        : null;
    final fileManagerShortcuts = capabilities.supportsDesktopShortcuts
        ? fileManagerShortcutLabels(strings)
        : const <String, String>{};
    final playerShortcuts = capabilities.supportsDesktopShortcuts
        ? playerShortcutLabels(strings)
        : const <String, String>{};
    final sidecarStatus = sidecarState?.status;
    final sidecarSummary = sidecarStatus == null
        ? ''
        : sidecarStatus.phase == SidecarPhase.running
        ? (strings.l10n.running2(
            sidecarStatus.localUrl,
            sidecarStatus.installedVersion.isNotEmpty
                ? ' · ${sidecarStatus.installedVersion}'
                : '',
          ))
        : sidecarStatus.installed
        ? (strings.l10n.installedStopped)
        : (strings.l10n.notInstalledOnDemand40);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 780),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
          children: [
            // 1. Core Appearance & Display (always open)
            SettingsGroupCard(
              title: strings.appearanceSection,
              children: [
                ListTile(
                  leading: const Icon(Icons.palette_outlined),
                  title: Text(strings.themeModeLabel),
                  trailing: OrbisSegmentedPill<ThemeMode>(
                    expand: false,
                    compact: !capabilities.isTouchPrimary,
                    selected: settings.themeMode,
                    options: <OrbisSegmentOption<ThemeMode>>[
                      OrbisSegmentOption<ThemeMode>(
                        value: ThemeMode.system,
                        label: strings.themeSystem,
                      ),
                      OrbisSegmentOption<ThemeMode>(
                        value: ThemeMode.light,
                        label: strings.themeLight,
                      ),
                      OrbisSegmentOption<ThemeMode>(
                        value: ThemeMode.dark,
                        label: strings.themeDark,
                      ),
                    ],
                    onChanged: settingsNotifier.setThemeMode,
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.translate_rounded),
                  title: Text(strings.languageLabel),
                  trailing: OrbisSegmentedPill<AppLanguagePreference>(
                    expand: false,
                    compact: !capabilities.isTouchPrimary,
                    selected: settings.languagePreference,
                    options: <OrbisSegmentOption<AppLanguagePreference>>[
                      OrbisSegmentOption<AppLanguagePreference>(
                        value: AppLanguagePreference.system,
                        label: strings.languageSystem,
                      ),
                      const OrbisSegmentOption<AppLanguagePreference>(
                        value: AppLanguagePreference.en,
                        label: 'English',
                      ),
                      const OrbisSegmentOption<AppLanguagePreference>(
                        value: AppLanguagePreference.zh,
                        label: '简体中文',
                      ),
                    ],
                    onChanged: settingsNotifier.setLanguagePreference,
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.text_fields_rounded),
                  title: Text(strings.fontSizeLabel),
                  subtitle: Text(strings.fontSizeSubtitle),
                  trailing: OrbisSegmentedPill<double>(
                    expand: false,
                    compact: !capabilities.isTouchPrimary,
                    selected:
                        const <double>[
                          0.9,
                          1.0,
                          1.1,
                          1.25,
                        ].contains(settings.uiFontScale)
                        ? settings.uiFontScale
                        : 1.0,
                    options: const <OrbisSegmentOption<double>>[
                      OrbisSegmentOption<double>(value: 0.9, label: '90%'),
                      OrbisSegmentOption<double>(value: 1.0, label: '100%'),
                      OrbisSegmentOption<double>(value: 1.1, label: '110%'),
                      OrbisSegmentOption<double>(value: 1.25, label: '125%'),
                    ],
                    onChanged: settingsNotifier.setUiFontScale,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // 2. Browsing & Desktop Essentials (always open)
            SettingsGroupCard(
              title: capabilities.isTouchPrimary
                  ? strings.l10n.browsing
                  : strings.browsingSection,
              children: [
                SwitchListTile(
                  secondary: const Icon(Icons.photo_library_outlined),
                  title: Text(strings.gridPreviewTitle),
                  subtitle: Text(strings.gridPreviewSubtitle),
                  value: settings.gridInlinePreview,
                  onChanged: settingsNotifier.setGridInlinePreview,
                ),
                const Divider(height: 1),
                const DefaultDownloadDirSettingsTile(),
                const Divider(height: 1),
                const TempCacheDirSettingsTile(),
                if (capabilities.supportsSystemTray) ...[
                  const Divider(height: 1),
                  SwitchListTile(
                    secondary: const Icon(Icons.minimize_rounded),
                    title: Text(strings.closeToTrayTitle),
                    subtitle: Text(strings.closeToTraySubtitle),
                    value: settings.closeToTray,
                    onChanged: settingsNotifier.setCloseToTray,
                  ),
                ],
              ],
            ),
            const SizedBox(height: 12),

            // 2.5 Collapsible: Desktop Local OpenList Aggregation Service (Desktop OS ONLY)
            if (capabilities.supportsLocalOpenListSidecar &&
                sidecarStatus != null) ...[
              CollapsibleSettingsCard(
                icon: Icons.hub_rounded,
                title: strings.l10n.localCloudAggregationService2,
                subtitle: sidecarSummary,
                children: [
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.tune_rounded),
                    title: Text(strings.l10n.manageLocalService),
                    subtitle: Text(strings.l10n.mount40CloudDrivesLocally),
                    trailing: FilledButton.tonal(
                      onPressed: () => LocalOpenListDialog.show(context),
                      child: Text(strings.l10n.manage),
                    ),
                  ),
                  const Divider(height: 1),
                  SwitchListTile(
                    secondary: const Icon(Icons.power_settings_new_rounded),
                    title: Text(strings.l10n.autoStartWithOrbis),
                    value: sidecarStatus.installed && sidecarStatus.autoStart,
                    onChanged: sidecarStatus.installed
                        ? (v) => ref
                              .read(localOpenListProvider.notifier)
                              .updateConfig(autoStart: v)
                        : null,
                  ),
                  const Divider(height: 1),
                  SwitchListTile(
                    secondary: const Icon(Icons.wifi_tethering_rounded),
                    title: Text(strings.l10n.allowLanAccessMobileTv),
                    value: sidecarStatus.bindLan,
                    onChanged: (v) => ref
                        .read(localOpenListProvider.notifier)
                        .updateConfig(bindLan: v),
                  ),
                ],
              ),
              const SizedBox(height: 12),
            ],

            // 3.5 Touch Player Gestures (always visible on Android/iOS tablets even
            // when rendered in wide landscape layout >= 1080dp).
            if (capabilities.isTouchPrimary) ...[
              CollapsibleSettingsCard(
                icon: Icons.touch_app_outlined,
                title: strings.l10n.playerTouchGestures,
                subtitle: strings.l10n.brightnessVolumeSwipesDoubleTap,
                children: [
                  const Divider(height: 1),
                  InlineAccordionSelector<PlayerVerticalSwipeAction>(
                    icon: Icons.brightness_6_outlined,
                    title: strings.l10n.leftVerticalSwipe,
                    currentLabel: verticalSwipeActionLabel(
                      settings.playerLeftSwipeAction,
                      strings,
                    ),
                    selectedValue: settings.playerLeftSwipeAction,
                    options: PlayerVerticalSwipeAction.values
                        .map(
                          (a) =>
                              (a, verticalSwipeActionLabel(a, strings), null),
                        )
                        .toList(growable: false),
                    onSelected: settingsNotifier.setPlayerLeftSwipeAction,
                  ),
                  const Divider(height: 1),
                  InlineAccordionSelector<PlayerVerticalSwipeAction>(
                    icon: Icons.volume_up_outlined,
                    title: strings.l10n.rightVerticalSwipe,
                    currentLabel: verticalSwipeActionLabel(
                      settings.playerRightSwipeAction,
                      strings,
                    ),
                    selectedValue: settings.playerRightSwipeAction,
                    options: PlayerVerticalSwipeAction.values
                        .map(
                          (a) =>
                              (a, verticalSwipeActionLabel(a, strings), null),
                        )
                        .toList(growable: false),
                    onSelected: settingsNotifier.setPlayerRightSwipeAction,
                  ),
                  const Divider(height: 1),
                  SwitchListTile(
                    secondary: const Icon(Icons.touch_app_outlined),
                    title: Text(strings.l10n.doubleTapSidesToSeek),
                    value: settings.playerDoubleTapSidesSeek,
                    onChanged: settingsNotifier.setPlayerDoubleTapSidesSeek,
                  ),
                  const Divider(height: 1),
                  InlineAccordionSelector<double>(
                    icon: Icons.speed_rounded,
                    title: strings.l10n.longPressSpeedBoost,
                    currentLabel: '${settings.playerLongPressRate}x',
                    selectedValue: settings.playerLongPressRate,
                    options: const <(double, String, String?)>[
                      (1.5, '1.5x', null),
                      (2.0, '2.0x', null),
                      (2.5, '2.5x', null),
                      (3.0, '3.0x', null),
                    ],
                    onSelected: settingsNotifier.setPlayerLongPressRate,
                  ),
                ],
              ),
              const SizedBox(height: 12),
            ],

            // 3. Collapsible: Playback & Video/Audio Engine Tuning
            // Desktop uses libmpv with full advanced tuning; wide Android tablets
            // (capabilities.supportsMedia3Engine) show unified Media3 + NextLib options.
            CollapsibleSettingsCard(
              icon: Icons.video_settings_outlined,
              title: strings.l10n.playbackVideoEngineTuning,
              subtitle: isMedia3Only
                  ? 'Media3 · ${androidHwdecModeLabel(normalizedAndroidHwdec, strings)} · ${settings.playerBufferMb.clamp(16, 48)} MB'
                  : 'libmpv · ${hwdecModeLabel(settings.hwdecMode, strings)} · ${videoQualityLabel(settings.videoQualityProfile, strings)} · ${settings.playerBufferMb} MB',
              children: [
                const Divider(height: 1),
                InlineAccordionSelector<int>(
                  icon: Icons.fast_forward_rounded,
                  title: strings.l10n.seekForwardBackStep,
                  subtitle: strings.l10n.stepUsedBySeekButtons,
                  currentLabel: '${settings.playerSeekSeconds}s',
                  selectedValue: settings.playerSeekSeconds,
                  options: <(int, String, String?)>[
                    (5, strings.l10n.msg5Seconds, null),
                    (10, strings.l10n.msg10SecondsDefault, null),
                    (15, strings.l10n.msg15Seconds, null),
                    (30, strings.l10n.msg30Seconds, null),
                    (60, strings.l10n.msg60Seconds, null),
                    (-1, strings.l10n.customSeconds, null),
                  ],
                  onSelected: (v) {
                    if (v < 0) {
                      promptCustomSeekSecondsDialog(
                        context,
                        ref,
                        strings,
                        settings.playerSeekSeconds,
                      );
                    } else {
                      settingsNotifier.setPlayerSeekSeconds(v);
                    }
                  },
                ),
                const Divider(height: 1),
                InlineAccordionSelector<HwdecMode>(
                  icon: Icons.memory_outlined,
                  title: strings.hwdecModeTitle,
                  subtitle: strings.hwdecModeSubtitle,
                  currentLabel: isMedia3Only
                      ? androidHwdecModeLabel(normalizedAndroidHwdec, strings)
                      : hwdecModeLabel(settings.hwdecMode, strings),
                  selectedValue: isMedia3Only
                      ? normalizedAndroidHwdec
                      : settings.hwdecMode,
                  options: isMedia3Only
                      ? <(HwdecMode, String, String?)>[
                          (
                            HwdecMode.autoSafe,
                            strings.l10n.media3HwdecAuto,
                            null,
                          ),
                          (
                            HwdecMode.disabled,
                            strings.l10n.media3HwdecSw,
                            null,
                          ),
                        ]
                      : HwdecMode.values
                            .map((m) => (m, hwdecModeLabel(m, strings), null))
                            .toList(growable: false),
                  onSelected: settingsNotifier.setHwdecMode,
                ),
                const Divider(height: 1),
                ...buildCommonPlaybackTuningTiles(
                  context: context,
                  ref: ref,
                  strings: strings,
                  settings: settings,
                  settingsNotifier: settingsNotifier,
                  isMedia3Only: isMedia3Only,
                  includeAudioPassthrough: !isMedia3Only,
                  includeCustomMpv: false,
                ),
                if (isMedia3Only) ...[
                  const Divider(height: 1),
                  SwitchListTile(
                    secondary: const Icon(Icons.open_in_new_rounded),
                    title: Text(strings.l10n.externalPlayerSyncProgressTitle),
                    subtitle: Text(
                      strings.l10n.externalPlayerSyncProgressSubtitle,
                    ),
                    value: settings.externalPlayerSyncProgress,
                    onChanged: settingsNotifier.setExternalPlayerSyncProgress,
                  ),
                  const Divider(height: 1),
                  const AndroidExternalPlayersSettingsTiles(),
                ],
                if (!isMedia3Only) ...[
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.open_in_new_rounded),
                    title: Text(strings.l10n.externalPlayerDirectStream),
                    subtitle: Text(
                      settings.externalPlayerPath.trim().isEmpty
                          ? (strings.l10n.autoDetectIinaPotplayerMpv)
                          : settings.externalPlayerPath.trim(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (settings.externalPlayerPath.trim().isNotEmpty)
                          TextButton(
                            onPressed: () =>
                                settingsNotifier.setExternalPlayerPath(''),
                            child: Text(strings.l10n.auto),
                          ),
                        OutlinedButton(
                          onPressed: () async {
                            final picked =
                                await NativeFileBridge.pickOpenFilePath(
                                  title: strings.l10n.selectExternalMediaPlayer,
                                );
                            if (picked != null && picked.isNotEmpty) {
                              settingsNotifier.setExternalPlayerPath(picked);
                            }
                          },
                          child: Text(strings.l10n.choose),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.tune_outlined),
                    title: Text(strings.customMpvTitle),
                    subtitle: Text(
                      settings.customMpvOptions.trim().isEmpty
                          ? strings.customMpvSubtitle
                          : settings.customMpvOptions.trim().replaceAll(
                              '\n',
                              ' · ',
                            ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => editCustomMpvOptionsDialog(
                      context,
                      ref,
                      strings,
                      settings.customMpvOptions,
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 12),

            // 4. Collapsible: Subtitle Rendering & Anti-Garble (Desktop) / Appearance (Android Media3)
            CollapsibleSettingsCard(
              icon: Icons.subtitles_outlined,
              title: isMedia3Only
                  ? strings.l10n.subtitleAppearanceTitle
                  : strings.l10n.subtitlesAntiGarble,
              subtitle: isMedia3Only
                  ? '${(settings.subtitleScale * 100).round()}% · ${settings.subtitlePos}%'
                  : '${subCodepage.localizedLabel(strings)} · ${subFont.isEmpty ? (strings.l10n.system) : subFont}',
              children: [
                if (isMedia3Only) ...[
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.info_outline_rounded, size: 20),
                    title: Text(
                      strings.l10n.subtitleTextOnlyNote,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ],
                if (!isMedia3Only) ...[
                  const Divider(height: 1),
                  InlineAccordionSelector<SubtitleCodepagePreference>(
                    icon: Icons.closed_caption_outlined,
                    title: strings.subtitleEncodingTitle,
                    subtitle: strings.subtitleEncodingSubtitle,
                    currentLabel: subCodepage.localizedLabel(strings),
                    selectedValue: subCodepage,
                    options: SubtitleCodepagePreference.values
                        .map((p) => (p, p.localizedLabel(strings), null))
                        .toList(growable: false),
                    onSelected: (v) =>
                        ref.read(subtitleCodepageProvider.notifier).select(v),
                  ),
                  const Divider(height: 1),
                  InlineAccordionSelector<String>(
                    icon: Icons.font_download_outlined,
                    title: strings.subtitleFontTitle,
                    subtitle: strings.subtitleFontSubtitle,
                    currentLabel: subFont.isEmpty
                        ? (strings.l10n.systemDefault)
                        : subFont,
                    selectedValue: subFont,
                    options: <(String, String, String?)>[
                      ('Noto Sans CJK SC', 'Noto Sans CJK SC', null),
                      ('Source Han Sans SC', 'Source Han Sans SC', null),
                      ('', strings.l10n.systemDefault, null),
                    ],
                    onSelected: (v) =>
                        ref.read(subtitleFontProvider.notifier).select(v),
                  ),
                ],
                const Divider(height: 1),
                InlineAccordionSelector<double>(
                  icon: Icons.format_size_outlined,
                  title: strings.subtitleScaleTitle,
                  subtitle: isMedia3Only
                      ? strings.l10n.androidSubtitlesAutoHint
                      : null,
                  currentLabel: '${(settings.subtitleScale * 100).round()}%',
                  selectedValue: settings.subtitleScale,
                  options: const <(double, String, String?)>[
                    (0.8, '80%', null),
                    (1.0, '100%', null),
                    (1.2, '120%', null),
                    (1.4, '140%', null),
                  ],
                  onSelected: settingsNotifier.setSubtitleScale,
                ),
                const Divider(height: 1),
                InlineAccordionSelector<int>(
                  icon: Icons.vertical_align_bottom_outlined,
                  title: strings.subtitlePosTitle,
                  currentLabel: '${settings.subtitlePos}%',
                  selectedValue: settings.subtitlePos,
                  options: const <(int, String, String?)>[
                    (85, '85%', null),
                    (90, '90%', null),
                    (95, '95%', null),
                    (100, '100%', null),
                  ],
                  onSelected: settingsNotifier.setSubtitlePos,
                ),
                if (!isMedia3Only) ...[
                  const Divider(height: 1),
                  SwitchListTile(
                    secondary: const Icon(Icons.text_format_outlined),
                    title: Text(strings.subtitleAssOverrideTitle),
                    subtitle: Text(strings.subtitleAssOverrideSubtitle),
                    value: settings.subtitleAssOverride,
                    onChanged: settingsNotifier.setSubtitleAssOverride,
                  ),
                ],
              ],
            ),
            const SizedBox(height: 12),

            // 5. Collapsible: Keyboard & Mouse Shortcuts (Desktop only)
            if (capabilities.supportsDesktopShortcuts) ...[
              CollapsibleSettingsCard(
                icon: Icons.keyboard_outlined,
                title: strings.shortcutsSection,
                subtitle: strings.l10n.shortcutsCountSummary(
                  fileManagerShortcuts.length,
                  playerShortcuts.length,
                ),
                children: [
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.mouse_outlined),
                    title: Text(strings.l10n.mouseGestures),
                    subtitle: Text(strings.mouseShortcutsSummary),
                  ),
                  const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        strings.l10n.fileManagerShortcuts,
                        style: Theme.of(context).textTheme.labelMedium
                            ?.copyWith(
                              color: Theme.of(context).colorScheme.primary,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                    ),
                  ),
                  for (final entry in fileManagerShortcuts.entries) ...[
                    ListTile(
                      visualDensity: VisualDensity.compact,
                      leading: const Icon(Icons.folder_outlined, size: 18),
                      title: Text(entry.value),
                      trailing: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                        ),
                        onPressed: () => captureShortcutDialog(
                          context,
                          ref,
                          actionId: entry.key,
                          actionLabel: entry.value,
                          prompt: strings.pressNewKeyHint,
                          cancelLabel: strings.cancel,
                        ),
                        child: Text(
                          settings.shortcuts[entry.key] ??
                              defaultAppShortcuts[entry.key] ??
                              '',
                        ),
                      ),
                    ),
                    const Divider(height: 1),
                  ],
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        strings.l10n.playerShortcuts,
                        style: Theme.of(context).textTheme.labelMedium
                            ?.copyWith(
                              color: Theme.of(context).colorScheme.primary,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                    ),
                  ),
                  for (final entry in playerShortcuts.entries) ...[
                    ListTile(
                      visualDensity: VisualDensity.compact,
                      leading: const Icon(Icons.play_circle_outline, size: 18),
                      title: Text(entry.value),
                      trailing: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                        ),
                        onPressed: () => captureShortcutDialog(
                          context,
                          ref,
                          actionId: entry.key,
                          actionLabel: entry.value,
                          prompt: strings.pressNewKeyHint,
                          cancelLabel: strings.cancel,
                        ),
                        child: Text(
                          settings.shortcuts[entry.key] ??
                              defaultAppShortcuts[entry.key] ??
                              '',
                        ),
                      ),
                    ),
                    const Divider(height: 1),
                  ],
                  ListTile(
                    leading: const Icon(Icons.restart_alt_rounded),
                    title: Text(strings.resetShortcuts),
                    onTap: settingsNotifier.resetShortcuts,
                  ),
                ],
              ),
              const SizedBox(height: 12),
            ],

            // 6. Collapsible: Privacy, Security & About
            CollapsibleSettingsCard(
              icon: Icons.shield_outlined,
              title: strings.l10n.privacySecurityAbout,
              subtitle:
                  'Orbis $appVersion · ${secretStore.localizedBackendLabel(isZh: strings.isZh)}',
              children: [
                const Divider(height: 1),
                SwitchListTile(
                  secondary: const Icon(Icons.history_toggle_off_rounded),
                  title: Text(strings.historyToggleTitle),
                  subtitle: Text(strings.historyToggleSubtitle),
                  value: library.historyEnabled,
                  onChanged: (enabled) => ref
                      .read(libraryProvider.notifier)
                      .setHistoryEnabled(enabled),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.delete_sweep_outlined),
                  title: Text(strings.clearHistoryTitle),
                  subtitle: Text('${library.history.length}'),
                  enabled: library.history.isNotEmpty,
                  onTap: () {
                    ref.read(libraryProvider.notifier).clearHistory();
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(strings.historyCleared)),
                    );
                  },
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.key_outlined),
                  title: Text(strings.credentialStorageTitle),
                  subtitle: Text(
                    secretStore.localizedBackendLabel(isZh: strings.isZh),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.speed_outlined),
                  title: Text(strings.localProxyTitle),
                  subtitle: Text(strings.localProxySubtitle),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.sync_alt_rounded),
                  title: Text(strings.l10n.crossDeviceConfigSyncImport),
                  subtitle: Text(strings.l10n.exportQrJsonSiteBundle),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => showConfigSyncDialog(context),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.auto_awesome_outlined),
                  title: Text(strings.l10n.runSetupWizardAgain),
                  subtitle: Text(strings.l10n.walkThroughThemeSiteSetup),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => context.push('/onboarding'),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.info_outline),
                  title: const Text('Orbis'),
                  subtitle: Text(strings.aboutSubtitle),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
