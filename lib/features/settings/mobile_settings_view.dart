import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/servers/config_sync_dialog.dart';
import 'package:orbis/features/settings/settings_shared.dart';

/// Mobile-dedicated Settings view (Android / iOS):
/// - Zero bottom-sheet option popups: every multi-choice setting expands cleanly
///   inline via [InlineAccordionSelector], matching Orbis's frosted UI language.
/// - Zero desktop-only options (no Tray, no Keyboard Shortcuts, no Mouse side buttons).
/// - Android shows Media3/libmpv engine selector; iOS hides it automatically.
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
    final engine = ref.watch(playerEnginePreferenceProvider);
    final subCodepage = ref.watch(subtitleCodepageProvider);
    final subFont = ref.watch(subtitleFontProvider);
    final library = ref.watch(libraryProvider);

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
          title: strings.isZh ? '浏览体验' : 'Browsing',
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
            if (capabilities.supportsMedia3Engine) ...[
              InlineAccordionSelector<PlayerEnginePreference>(
                icon: Icons.video_settings_outlined,
                title: strings.playerEngineTitle,
                currentLabel: playerEngineLabel(engine, strings),
                selectedValue: engine,
                options: <(PlayerEnginePreference, String, String?)>[
                  (
                    PlayerEnginePreference.auto,
                    playerEngineLabel(PlayerEnginePreference.auto, strings),
                    strings.isZh
                        ? '优先推荐，兼顾硬件解码与字幕效果'
                        : 'Recommended balance of HW decode & subtitles',
                  ),
                  (
                    PlayerEnginePreference.mediaKit,
                    'libmpv',
                    strings.isZh
                        ? '特效 ASS 字幕与全格式支持最强'
                        : 'Best ASS subtitle & codec compatibility',
                  ),
                  (
                    PlayerEnginePreference.media3,
                    'Media3',
                    strings.isZh
                        ? 'Android 原生硬解，省电低发热'
                        : 'Native Android HW decode, low power',
                  ),
                ],
                onSelected: (v) =>
                    ref.read(playerEnginePreferenceProvider.notifier).select(v),
              ),
              const Divider(height: 1),
            ],
            InlineAccordionSelector<int>(
              icon: Icons.fast_forward_rounded,
              title: strings.isZh ? '快进 / 快退步进秒数' : 'Seek Forward / Back Step',
              currentLabel: '${settings.playerSeekSeconds}s',
              selectedValue: settings.playerSeekSeconds,
              options: <(int, String, String?)>[
                (5, strings.isZh ? '5 秒' : '5s', null),
                (10, strings.isZh ? '10 秒（默认）' : '10s (Default)', null),
                (15, strings.isZh ? '15 秒' : '15s', null),
                (30, strings.isZh ? '30 秒' : '30s', null),
                (60, strings.isZh ? '60 秒' : '60s', null),
                (-1, strings.isZh ? '自定义秒数…' : 'Custom…', null),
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
              currentLabel: hwdecModeLabel(settings.hwdecMode, strings),
              selectedValue: settings.hwdecMode,
              options: HwdecMode.values
                  .map((m) => (m, hwdecModeLabel(m, strings), null))
                  .toList(growable: false),
              onSelected: settingsNotifier.setHwdecMode,
            ),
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
                  ? (strings.isZh ? '跟随系统' : 'System')
                  : subFont,
              selectedValue: subFont,
              options: <(String, String, String?)>[
                ('Noto Sans CJK SC', 'Noto Sans CJK SC', null),
                ('Source Han Sans SC', 'Source Han Sans SC', null),
                ('PingFang SC', 'PingFang SC', null),
                ('', strings.isZh ? '跟随系统字体' : 'System Default', null),
              ],
              onSelected: (v) =>
                  ref.read(subtitleFontProvider.notifier).select(v),
            ),
          ],
        ),
        const SizedBox(height: 12),

        // 3.5 Player Touch Gestures
        SettingsGroupCard(
          title: strings.isZh ? '播放器手势' : 'Player Gestures',
          children: [
            InlineAccordionSelector<PlayerVerticalSwipeAction>(
              icon: Icons.brightness_6_outlined,
              title: strings.isZh ? '左侧上下滑动' : 'Left Vertical Swipe',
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
              title: strings.isZh ? '右侧上下滑动' : 'Right Vertical Swipe',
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
                strings.isZh ? '左右两侧双击快退 / 快进' : 'Double-Tap Sides to Seek',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                strings.isZh
                    ? '双击画面左/右 1/3 跳转 ±${settings.playerSeekSeconds}秒，中间双击暂停/播放'
                    : 'Double-tap left/right third to seek ±${settings.playerSeekSeconds}s',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              value: settings.playerDoubleTapSidesSeek,
              onChanged: settingsNotifier.setPlayerDoubleTapSidesSeek,
            ),
            const Divider(height: 1),
            InlineAccordionSelector<double>(
              icon: Icons.speed_rounded,
              title: strings.isZh ? '长按画面倍速' : 'Long-Press Speed Boost',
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
          title: strings.isZh ? '高级播放与音频调优' : 'Advanced Playback Tuning',
          subtitle:
              '${videoQualityLabel(settings.videoQualityProfile, strings)} · HDR ${hdrToneMappingLabel(settings.hdrToneMapping, strings)} · ${settings.playerBufferMb} MB',
          children: [
            InlineAccordionSelector<VideoQualityProfile>(
              icon: Icons.high_quality_outlined,
              title: strings.videoQualityTitle,
              currentLabel: videoQualityLabel(
                settings.videoQualityProfile,
                strings,
              ),
              selectedValue: settings.videoQualityProfile,
              options: VideoQualityProfile.values
                  .map((q) => (q, videoQualityLabel(q, strings), null))
                  .toList(growable: false),
              onSelected: settingsNotifier.setVideoQualityProfile,
            ),
            const Divider(height: 1),
            InlineAccordionSelector<HdrToneMapping>(
              icon: Icons.hdr_on_rounded,
              title: strings.hdrToneMappingTitle,
              currentLabel: hdrToneMappingLabel(
                settings.hdrToneMapping,
                strings,
              ),
              selectedValue: settings.hdrToneMapping,
              options: HdrToneMapping.values
                  .map((h) => (h, hdrToneMappingLabel(h, strings), null))
                  .toList(growable: false),
              onSelected: settingsNotifier.setHdrToneMapping,
            ),
            const Divider(height: 1),
            InlineAccordionSelector<int>(
              icon: Icons.storage_rounded,
              title: strings.bufferSizeTitle,
              currentLabel: '${settings.playerBufferMb} MB',
              selectedValue: settings.playerBufferMb,
              options: const <(int, String, String?)>[
                (32, '32 MB', null),
                (64, '64 MB', null),
                (128, '128 MB', null),
                (256, '256 MB', null),
              ],
              onSelected: settingsNotifier.setPlayerBufferMb,
            ),
            const Divider(height: 1),
            SwitchListTile(
              secondary: const Icon(Icons.headphones_outlined),
              title: Text(
                strings.audioDownmixTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              value: settings.audioDownmixStereo,
              onChanged: settingsNotifier.setAudioDownmixStereo,
            ),
            const Divider(height: 1),
            SwitchListTile(
              secondary: const Icon(Icons.nightlight_outlined),
              title: Text(
                strings.audioNightModeTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              value: settings.audioNightMode,
              onChanged: settingsNotifier.setAudioNightMode,
            ),
            const Divider(height: 1),
            SwitchListTile(
              secondary: const Icon(Icons.text_format_rounded),
              title: Text(
                strings.subtitleAssOverrideTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              value: settings.subtitleAssOverride,
              onChanged: settingsNotifier.setSubtitleAssOverride,
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.code_rounded, size: 22),
              title: Text(
                strings.customMpvTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const Icon(Icons.chevron_right_rounded, size: 20),
              onTap: () => editCustomMpvOptionsDialog(
                context,
                ref,
                strings,
                settings.customMpvOptions,
              ),
            ),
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
                vault.backendLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.sync_alt_rounded),
              title: Text(
                strings.isZh ? '跨设备配置同步（导入 / 导出）' : 'Cross-Device Config Sync',
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => showConfigSyncDialog(context),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.auto_awesome_outlined),
              title: Text(
                strings.isZh ? '重新运行首次启动向导' : 'Run Setup Wizard Again',
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => context.push('/onboarding'),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: const Text('Orbis'),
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
