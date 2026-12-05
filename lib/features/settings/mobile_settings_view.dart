import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/settings/settings_shared.dart';

/// Mobile-dedicated Settings view:
/// - Zero cramped `SegmentedButton` or wrapping dropdowns: every multi-option
///   item is a clean single-line `ListTile` opening a native bottom sheet.
/// - Zero desktop clutter (no system tray, no mouse/keyboard shortcuts).
/// - `Media3` engine selector shown ONLY on Android (hidden on iOS).
class MobileSettingsView extends ConsumerWidget {
  /// Creates the mobile settings view.
  const MobileSettingsView({required this.capabilities, super.key});

  /// Active platform capabilities.
  final PlatformCapabilities capabilities;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(appSettingsProvider);
    final settingsNotifier = ref.read(appSettingsProvider.notifier);
    final strings = ref.watch(appStringsProvider);
    final secretStore = ref.watch(secretStoreProvider);
    final sortLocale = ref.watch(sortLocaleProvider);
    final library = ref.watch(libraryProvider);
    final engine = ref.watch(playerEnginePreferenceProvider);
    final subCodepage = ref.watch(subtitleCodepageProvider);
    final subFont = ref.watch(subtitleFontProvider);

    final themeValueLabel = switch (settings.themeMode) {
      ThemeMode.system => strings.themeSystem,
      ThemeMode.light => strings.themeLight,
      ThemeMode.dark => strings.themeDark,
    };
    final langValueLabel = switch (settings.languagePreference) {
      AppLanguagePreference.system => strings.languageSystem,
      AppLanguagePreference.zh => '简体中文',
      AppLanguagePreference.en => 'English',
    };

    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 28),
      children: [
        // 1. Appearance
        SettingsGroupCard(
          title: strings.appearanceSection,
          children: [
            _MobileSelectTile(
              icon: Icons.palette_outlined,
              title: strings.themeModeLabel,
              value: themeValueLabel,
              onTap: () async {
                final picked = await showOptionBottomSheet<ThemeMode>(
                  context: context,
                  title: strings.themeModeLabel,
                  selected: settings.themeMode,
                  options: <(ThemeMode, String, String?)>[
                    (ThemeMode.system, strings.themeSystem, null),
                    (ThemeMode.light, strings.themeLight, null),
                    (ThemeMode.dark, strings.themeDark, null),
                  ],
                );
                if (picked != null) settingsNotifier.setThemeMode(picked);
              },
            ),
            const Divider(height: 1),
            _MobileSelectTile(
              icon: Icons.translate_rounded,
              title: strings.languageLabel,
              value: langValueLabel,
              onTap: () async {
                final picked =
                    await showOptionBottomSheet<AppLanguagePreference>(
                      context: context,
                      title: strings.languageLabel,
                      selected: settings.languagePreference,
                      options: <(AppLanguagePreference, String, String?)>[
                        (
                          AppLanguagePreference.system,
                          strings.languageSystem,
                          null,
                        ),
                        (AppLanguagePreference.zh, '简体中文', null),
                        (AppLanguagePreference.en, 'English', null),
                      ],
                    );
                if (picked != null) {
                  settingsNotifier.setLanguagePreference(picked);
                }
              },
            ),
            const Divider(height: 1),
            _MobileSelectTile(
              icon: Icons.text_fields_rounded,
              title: strings.fontSizeLabel,
              value: '${(settings.uiFontScale * 100).round()}%',
              onTap: () async {
                final picked = await showOptionBottomSheet<double>(
                  context: context,
                  title: strings.fontSizeLabel,
                  selected: settings.uiFontScale,
                  options: const <(double, String, String?)>[
                    (0.9, '90%', null),
                    (1.0, '100%', null),
                    (1.1, '110%', null),
                    (1.25, '125%', null),
                  ],
                );
                if (picked != null) settingsNotifier.setUiFontScale(picked);
              },
            ),
          ],
        ),
        const SizedBox(height: 12),

        // 2. Browsing & Data Saver
        SettingsGroupCard(
          title: strings.isZh ? '浏览与排序' : 'Browsing & Sorting',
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
            _MobileSelectTile(
              icon: Icons.sort_by_alpha_rounded,
              title: strings.naturalSortTitle,
              value: sortLocaleLabel(sortLocale, strings),
              onTap: () async {
                final picked = await showOptionBottomSheet<String>(
                  context: context,
                  title: strings.naturalSortTitle,
                  selected: sortLocale ?? '',
                  options: sortLocaleOptions(strings)
                      .map((p) => (p.$1, p.$2, null))
                      .toList(growable: false),
                );
                if (picked != null) {
                  ref
                      .read(sortLocaleProvider.notifier)
                      .setLocale(picked.isEmpty ? null : picked);
                }
              },
            ),
          ],
        ),
        const SizedBox(height: 12),

        // 3. Playback & Subtitles (core items)
        SettingsGroupCard(
          title: strings.playbackSection,
          children: [
            if (capabilities.supportsMedia3Engine) ...[
              _MobileSelectTile(
                icon: Icons.video_settings_outlined,
                title: strings.playerEngineTitle,
                value: playerEngineLabel(engine, strings),
                onTap: () async {
                  final picked =
                      await showOptionBottomSheet<PlayerEnginePreference>(
                        context: context,
                        title: strings.playerEngineTitle,
                        selected: engine,
                        options: <(PlayerEnginePreference, String, String?)>[
                          (
                            PlayerEnginePreference.auto,
                            strings.isZh ? '自动' : 'Auto',
                            strings.isZh
                                ? '优先 libmpv，兼容设备回退 Media3'
                                : 'libmpv primary with Media3 fallback',
                          ),
                          (
                            PlayerEnginePreference.mediaKit,
                            'libmpv',
                            strings.isZh
                                ? '最强格式与特效字幕支持'
                                : 'Best codec & ASS support',
                          ),
                          (
                            PlayerEnginePreference.media3,
                            'Media3',
                            strings.isZh
                                ? '安卓原生硬解内核'
                                : 'Android native hardware decoder',
                          ),
                        ],
                      );
                  if (picked != null) {
                    ref
                        .read(playerEnginePreferenceProvider.notifier)
                        .select(picked);
                  }
                },
              ),
              const Divider(height: 1),
            ],
            _MobileSelectTile(
              icon: Icons.memory_outlined,
              title: strings.hwdecModeTitle,
              value: hwdecModeLabel(settings.hwdecMode, strings),
              onTap: () async {
                final picked = await showOptionBottomSheet<HwdecMode>(
                  context: context,
                  title: strings.hwdecModeTitle,
                  selected: settings.hwdecMode,
                  options: HwdecMode.values
                      .map((m) => (m, hwdecModeLabel(m, strings), null))
                      .toList(growable: false),
                );
                if (picked != null) settingsNotifier.setHwdecMode(picked);
              },
            ),
            const Divider(height: 1),
            _MobileSelectTile(
              icon: Icons.closed_caption_outlined,
              title: strings.subtitleEncodingTitle,
              value: subCodepage.label,
              onTap: () async {
                final picked =
                    await showOptionBottomSheet<SubtitleCodepagePreference>(
                      context: context,
                      title: strings.subtitleEncodingTitle,
                      selected: subCodepage,
                      options: SubtitleCodepagePreference.values
                          .map((p) => (p, p.label, null))
                          .toList(growable: false),
                    );
                if (picked != null) {
                  ref.read(subtitleCodepageProvider.notifier).select(picked);
                }
              },
            ),
            const Divider(height: 1),
            _MobileSelectTile(
              icon: Icons.font_download_outlined,
              title: strings.subtitleFontTitle,
              value: subFont.isEmpty
                  ? (strings.isZh ? '跟随系统' : 'System')
                  : subFont,
              onTap: () async {
                final picked = await showOptionBottomSheet<String>(
                  context: context,
                  title: strings.subtitleFontTitle,
                  selected: subFont,
                  options: <(String, String, String?)>[
                    ('Noto Sans CJK SC', 'Noto Sans CJK SC', null),
                    ('Source Han Sans SC', 'Source Han Sans SC', null),
                    ('', strings.isZh ? '跟随系统字体' : 'System Default', null),
                  ],
                );
                if (picked != null) {
                  ref.read(subtitleFontProvider.notifier).select(picked);
                }
              },
            ),
          ],
        ),
        const SizedBox(height: 12),

        // 4. Collapsible Advanced Playback Tuning
        CollapsibleSettingsCard(
          icon: Icons.tune_outlined,
          title: strings.isZh ? '高级播放与音频调优' : 'Advanced Playback Tuning',
          subtitle:
              '${videoQualityLabel(settings.videoQualityProfile, strings)} · HDR ${hdrToneMappingLabel(settings.hdrToneMapping, strings)} · ${settings.playerBufferMb} MB',
          children: [
            const Divider(height: 1),
            _MobileSelectTile(
              icon: Icons.high_quality_outlined,
              title: strings.videoQualityTitle,
              value: videoQualityLabel(settings.videoQualityProfile, strings),
              onTap: () async {
                final picked = await showOptionBottomSheet<VideoQualityProfile>(
                  context: context,
                  title: strings.videoQualityTitle,
                  selected: settings.videoQualityProfile,
                  options: VideoQualityProfile.values
                      .map((q) => (q, videoQualityLabel(q, strings), null))
                      .toList(growable: false),
                );
                if (picked != null) {
                  settingsNotifier.setVideoQualityProfile(picked);
                }
              },
            ),
            const Divider(height: 1),
            _MobileSelectTile(
              icon: Icons.hdr_on_outlined,
              title: strings.hdrToneMappingTitle,
              value: hdrToneMappingLabel(settings.hdrToneMapping, strings),
              onTap: () async {
                final picked = await showOptionBottomSheet<HdrToneMapping>(
                  context: context,
                  title: strings.hdrToneMappingTitle,
                  selected: settings.hdrToneMapping,
                  options: HdrToneMapping.values
                      .map((h) => (h, hdrToneMappingLabel(h, strings), null))
                      .toList(growable: false),
                );
                if (picked != null) settingsNotifier.setHdrToneMapping(picked);
              },
            ),
            const Divider(height: 1),
            _MobileSelectTile(
              icon: Icons.storage_outlined,
              title: strings.bufferSizeTitle,
              value: '${settings.playerBufferMb} MB',
              onTap: () async {
                final picked = await showOptionBottomSheet<int>(
                  context: context,
                  title: strings.bufferSizeTitle,
                  selected: settings.playerBufferMb,
                  options: const <(int, String, String?)>[
                    (32, '32 MB', null),
                    (128, '128 MB', null),
                    (256, '256 MB', null),
                  ],
                );
                if (picked != null) settingsNotifier.setPlayerBufferMb(picked);
              },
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
              secondary: const Icon(Icons.text_format_outlined),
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
              leading: const Icon(Icons.code_rounded),
              title: Text(
                strings.customMpvTitle,
                maxLines: 1,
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
        ),
        const SizedBox(height: 12),

        // 5. Privacy & About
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
              title: Text(
                strings.clearHistoryTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: Text('${library.history.length}'),
              enabled: library.history.isNotEmpty,
              onTap: () {
                ref.read(libraryProvider.notifier).clearHistory();
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(SnackBar(content: Text(strings.historyCleared)));
              },
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.key_outlined),
              title: Text(
                strings.credentialStorageTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                secretStore.backendLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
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

class _MobileSelectTile extends StatelessWidget {
  const _MobileSelectTile({
    required this.icon,
    required this.title,
    required this.value,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      leading: Icon(icon),
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 148),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
            const SizedBox(width: 2),
            Icon(Icons.chevron_right, size: 18, color: scheme.onSurfaceVariant),
          ],
        ),
      ),
      onTap: onTap,
    );
  }
}
