import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/servers/config_sync_dialog.dart';
import 'package:orbis/features/settings/settings_shared.dart';

/// Mobile-dedicated Settings view (Android / iOS):
/// - Zero bottom-sheet option popups: every multi-choice setting expands cleanly
///   inline via [InlineAccordionSelector], matching Orbis's frosted UI language.
/// - Zero desktop-only options (no Tray, no Keyboard Shortcuts, no Mouse side buttons).
/// - Android unifies onto Media3 + NextLib and hides `libmpv`-only knobs.
class MobileSettingsView extends ConsumerWidget {
  /// Creates the mobile settings view.
  const MobileSettingsView({required this.capabilities, super.key});

  /// Active platform capability flags.
  final PlatformCapabilities capabilities;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(appSettingsProvider);
    final settingsNotifier = ref.read(appSettingsProvider.notifier);
    final strings = ref.watch(appStringsProvider);
    final vault = ref.watch(secretStoreProvider);
    final isMedia3Only = capabilities.supportsMedia3Engine;
    final subCodepage = ref.watch(subtitleCodepageProvider);
    final subFont = ref.watch(subtitleFontProvider);
    final library = ref.watch(libraryProvider);
    final normalizedAndroidHwdec = settings.hwdecMode == HwdecMode.disabled
        ? HwdecMode.disabled
        : HwdecMode.autoSafe;

    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 32),
      children: [
        // 1. Appearance & Language (inline collapsible)
        SettingsGroupCard(
          title: strings.appearanceSection,
          children: [
            InlineAccordionSelector<ThemeMode>(
              icon: Icons.palette_outlined,
              title: strings.themeModeLabel,
              currentLabel: switch (settings.themeMode) {
                ThemeMode.system => strings.themeSystem,
                ThemeMode.light => strings.themeLight,
                ThemeMode.dark => strings.themeDark,
              },
              selectedValue: settings.themeMode,
              options: <(ThemeMode, String, String?)>[
                (ThemeMode.system, strings.themeSystem, null),
                (ThemeMode.light, strings.themeLight, null),
                (ThemeMode.dark, strings.themeDark, null),
              ],
              onSelected: settingsNotifier.setThemeMode,
            ),
            const Divider(height: 1),
            InlineAccordionSelector<AppLanguagePreference>(
              icon: Icons.translate_rounded,
              title: strings.languageLabel,
              currentLabel: switch (settings.languagePreference) {
                AppLanguagePreference.system => strings.languageSystem,
                AppLanguagePreference.zh => '简体中文',
                AppLanguagePreference.en => 'English',
              },
              selectedValue: settings.languagePreference,
              options: <(AppLanguagePreference, String, String?)>[
                (AppLanguagePreference.system, strings.languageSystem, null),
                (AppLanguagePreference.zh, '简体中文', null),
                (AppLanguagePreference.en, 'English', null),
              ],
              onSelected: settingsNotifier.setLanguagePreference,
            ),
            const Divider(height: 1),
            InlineAccordionSelector<double>(
              icon: Icons.text_fields_rounded,
              title: strings.fontSizeLabel,
              currentLabel: '${(settings.uiFontScale * 100).round()}%',
              selectedValue: settings.uiFontScale,
              options: const <(double, String, String?)>[
                (0.9, '90%', null),
                (1.0, '100%', null),
                (1.1, '110%', null),
                (1.25, '125%', null),
              ],
              onSelected: settingsNotifier.setUiFontScale,
            ),
          ],
        ),
        const SizedBox(height: 12),

        // 2. Browsing
        SettingsGroupCard(
          title: strings.l10n.browsing,
          children: [
            SwitchListTile(
              secondary: const Icon(Icons.photo_library_outlined),
              title: Text(
                strings.gridPreviewTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                strings.gridPreviewSubtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              value: settings.gridInlinePreview,
              onChanged: settingsNotifier.setGridInlinePreview,
            ),
            const Divider(height: 1),
            const TempCacheDirSettingsTile(),
          ],
        ),
        const SizedBox(height: 12),

        // 3. Playback & Subtitles (inline collapsible)
        SettingsGroupCard(
          title: strings.playbackSection,
          children: [
            InlineAccordionSelector<int>(
              icon: Icons.fast_forward_rounded,
              title: strings.l10n.seekForwardBackStep,
              currentLabel: '${settings.playerSeekSeconds}s',
              selectedValue: settings.playerSeekSeconds,
              options: <(int, String, String?)>[
                (5, strings.l10n.msg5s, null),
                (10, strings.l10n.msg10sDefault, null),
                (15, strings.l10n.msg15s, null),
                (30, strings.l10n.msg30s, null),
                (60, strings.l10n.msg60s, null),
                (-1, strings.l10n.custom, null),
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
              currentLabel: isMedia3Only
                  ? androidHwdecModeLabel(normalizedAndroidHwdec, strings)
                  : hwdecModeLabel(settings.hwdecMode, strings),
              selectedValue: isMedia3Only
                  ? normalizedAndroidHwdec
                  : settings.hwdecMode,
              options: isMedia3Only
                  ? <(HwdecMode, String, String?)>[
                      (HwdecMode.autoSafe, strings.l10n.media3HwdecAuto, null),
                      (HwdecMode.disabled, strings.l10n.media3HwdecSw, null),
                    ]
                  : HwdecMode.values
                        .map((m) => (m, hwdecModeLabel(m, strings), null))
                        .toList(growable: false),
              onSelected: settingsNotifier.setHwdecMode,
            ),
            if (isMedia3Only) ...[
              const Divider(height: 1),
              InlineAccordionSelector<double>(
                icon: Icons.format_size_outlined,
                title: strings.subtitleScaleTitle,
                subtitle: strings.l10n.androidSubtitlesAutoHint,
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
            ] else ...[
              const Divider(height: 1),
              InlineAccordionSelector<SubtitleCodepagePreference>(
                icon: Icons.closed_caption_outlined,
                title: strings.subtitleEncodingTitle,
                currentLabel: subCodepage.label,
                selectedValue: subCodepage,
                options: SubtitleCodepagePreference.values
                    .map((p) => (p, p.label, null))
                    .toList(growable: false),
                onSelected: (v) =>
                    ref.read(subtitleCodepageProvider.notifier).select(v),
              ),
              const Divider(height: 1),
              InlineAccordionSelector<String>(
                icon: Icons.font_download_outlined,
                title: strings.subtitleFontTitle,
                currentLabel: subFont.isEmpty
                    ? (strings.l10n.themeSystem)
                    : subFont,
                selectedValue: subFont,
                options: <(String, String, String?)>[
                  ('Noto Sans CJK SC', 'Noto Sans CJK SC', null),
                  ('Source Han Sans SC', 'Source Han Sans SC', null),
                  ('PingFang SC', 'PingFang SC', null),
                  ('', strings.l10n.systemDefault, null),
                ],
                onSelected: (v) =>
                    ref.read(subtitleFontProvider.notifier).select(v),
              ),
            ],
          ],
        ),
        const SizedBox(height: 12),

        // 3.5 Player Touch Gestures
        SettingsGroupCard(
          title: strings.l10n.playerGestures,
          children: [
            InlineAccordionSelector<PlayerVerticalSwipeAction>(
              icon: Icons.brightness_6_outlined,
              title: strings.l10n.leftVerticalSwipe,
              currentLabel: verticalSwipeActionLabel(
                settings.playerLeftSwipeAction,
                strings,
              ),
              selectedValue: settings.playerLeftSwipeAction,
              options: PlayerVerticalSwipeAction.values
                  .map((a) => (a, verticalSwipeActionLabel(a, strings), null))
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
                  .map((a) => (a, verticalSwipeActionLabel(a, strings), null))
                  .toList(growable: false),
              onSelected: settingsNotifier.setPlayerRightSwipeAction,
            ),
            const Divider(height: 1),
            SwitchListTile(
              secondary: const Icon(Icons.touch_app_outlined),
              title: Text(
                strings.l10n.doubleTapSidesToSeek,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                strings.l10n.doubleTapLeftRightThird(settings.playerSeekSeconds),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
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

        // 4. Collapsible Advanced Playback & Audio
        CollapsibleSettingsCard(
          icon: Icons.tune_rounded,
          title: strings.l10n.advancedPlaybackTuning,
          subtitle: isMedia3Only
              ? 'Media3 · HDR ${androidHdrToneMappingLabel(settings.hdrToneMapping, strings)} · ${settings.playerBufferMb} MB'
              : '${videoQualityLabel(settings.videoQualityProfile, strings)} · HDR ${hdrToneMappingLabel(settings.hdrToneMapping, strings)} · ${settings.playerBufferMb} MB',
          children: [
            ...buildCommonPlaybackTuningTiles(
              context: context,
              ref: ref,
              strings: strings,
              settings: settings,
              settingsNotifier: settingsNotifier,
              showSubtitles: isMedia3Only,
              isMedia3Only: isMedia3Only,
              includeAudioPassthrough: isMedia3Only,
              includeAssOverride: !isMedia3Only,
              includeCustomMpv: !isMedia3Only,
              bufferChoices: const <int>[32, 64, 128, 256],
            ),
            if (isMedia3Only) ...[
              const Divider(height: 1),
              SwitchListTile(
                secondary: const Icon(Icons.open_in_new_rounded),
                title: Text(
                  strings.l10n.externalPlayerSyncProgressTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  strings.l10n.externalPlayerSyncProgressSubtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                value: settings.externalPlayerSyncProgress,
                onChanged: settingsNotifier.setExternalPlayerSyncProgress,
              ),
            ],
          ],
        ),
        const SizedBox(height: 12),

        // 5. Privacy, History & About
        SettingsGroupCard(
          title: strings.privacySection,
          children: [
            SwitchListTile(
              secondary: const Icon(Icons.history_toggle_off_rounded),
              title: Text(
                strings.historyToggleTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              value: library.historyEnabled,
              onChanged: (enabled) =>
                  ref.read(libraryProvider.notifier).setHistoryEnabled(enabled),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.delete_sweep_outlined),
              title: Text(strings.clearHistoryTitle),
              trailing: Text(
                '${library.history.length}',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              enabled: library.history.isNotEmpty,
              onTap: library.history.isEmpty
                  ? null
                  : () {
                      ref.read(libraryProvider.notifier).clearHistory();
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(strings.historyCleared)),
                      );
                    },
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.vpn_key_outlined),
              title: Text(strings.credentialStorageTitle),
              subtitle: Text(
                vault.localizedBackendLabel(isZh: strings.isZh),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.sync_alt_rounded),
              title: Text(
                strings.l10n.crossDeviceConfigSync2,
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => showConfigSyncDialog(context),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.auto_awesome_outlined),
              title: Text(
                strings.l10n.runSetupWizardAgain,
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => context.push('/onboarding'),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: const Text('Orbis'),
              trailing: Text(
                'v3.0.0',
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                strings.aboutSubtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ],
    );
  }
}
