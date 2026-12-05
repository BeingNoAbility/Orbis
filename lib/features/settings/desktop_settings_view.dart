import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/settings/settings_shared.dart';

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
    final sortLocale = ref.watch(sortLocaleProvider);
    final library = ref.watch(libraryProvider);
    final subCodepage = ref.watch(subtitleCodepageProvider);
    final subFont = ref.watch(subtitleFontProvider);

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
                  trailing: SegmentedButton<ThemeMode>(
                    segments: <ButtonSegment<ThemeMode>>[
                      ButtonSegment<ThemeMode>(
                        value: ThemeMode.system,
                        label: Text(strings.themeSystem),
                      ),
                      ButtonSegment<ThemeMode>(
                        value: ThemeMode.light,
                        label: Text(strings.themeLight),
                      ),
                      ButtonSegment<ThemeMode>(
                        value: ThemeMode.dark,
                        label: Text(strings.themeDark),
                      ),
                    ],
                    selected: <ThemeMode>{settings.themeMode},
                    onSelectionChanged: (selected) =>
                        settingsNotifier.setThemeMode(selected.first),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.translate_rounded),
                  title: Text(strings.languageLabel),
                  trailing: SegmentedButton<AppLanguagePreference>(
                    segments: <ButtonSegment<AppLanguagePreference>>[
                      ButtonSegment<AppLanguagePreference>(
                        value: AppLanguagePreference.system,
                        label: Text(strings.languageSystem),
                      ),
                      const ButtonSegment<AppLanguagePreference>(
                        value: AppLanguagePreference.en,
                        label: Text('English'),
                      ),
                      const ButtonSegment<AppLanguagePreference>(
                        value: AppLanguagePreference.zh,
                        label: Text('简体中文'),
                      ),
                    ],
                    selected: <AppLanguagePreference>{
                      settings.languagePreference,
                    },
                    onSelectionChanged: (selected) =>
                        settingsNotifier.setLanguagePreference(selected.first),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.text_fields_rounded),
                  title: Text(strings.fontSizeLabel),
                  subtitle: Text(strings.fontSizeSubtitle),
                  trailing: SegmentedButton<double>(
                    segments: const <ButtonSegment<double>>[
                      ButtonSegment<double>(value: 0.9, label: Text('90%')),
                      ButtonSegment<double>(value: 1.0, label: Text('100%')),
                      ButtonSegment<double>(value: 1.1, label: Text('110%')),
                      ButtonSegment<double>(value: 1.25, label: Text('125%')),
                    ],
                    selected: <double>{
                      const <double>[
                            0.9,
                            1.0,
                            1.1,
                            1.25,
                          ].contains(settings.uiFontScale)
                          ? settings.uiFontScale
                          : 1.0,
                    },
                    onSelectionChanged: (selected) =>
                        settingsNotifier.setUiFontScale(selected.first),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // 2. Browsing & Desktop Essentials (always open)
            SettingsGroupCard(
              title: strings.browsingSection,
              children: [
                SwitchListTile(
                  secondary: const Icon(Icons.photo_library_outlined),
                  title: Text(strings.gridPreviewTitle),
                  subtitle: Text(strings.gridPreviewSubtitle),
                  value: settings.gridInlinePreview,
                  onChanged: settingsNotifier.setGridInlinePreview,
                ),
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
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.sort_by_alpha_rounded),
                  title: Text(strings.naturalSortTitle),
                  subtitle: Text(strings.naturalSortSubtitle),
                  trailing: DropdownButton<String>(
                    value: sortLocale ?? '',
                    underline: const SizedBox.shrink(),
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                    items: sortLocaleOptions(strings)
                        .map(
                          (pair) => DropdownMenuItem<String>(
                            value: pair.$1,
                            child: Text(pair.$2),
                          ),
                        )
                        .toList(growable: false),
                    onChanged: (value) {
                      ref
                          .read(sortLocaleProvider.notifier)
                          .setLocale(
                            (value == null || value.isEmpty) ? null : value,
                          );
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // 3. Collapsible: Playback & Video/Audio Engine Tuning (NO Media3 on Desktop)
            CollapsibleSettingsCard(
              icon: Icons.video_settings_outlined,
              title: strings.isZh
                  ? '播放与画质高级调优'
                  : 'Playback & Video Engine Tuning',
              subtitle:
                  'libmpv · ${hwdecModeLabel(settings.hwdecMode, strings)} · ${videoQualityLabel(settings.videoQualityProfile, strings)} · ${settings.playerBufferMb} MB',
              children: [
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.memory_outlined),
                  title: Text(strings.hwdecModeTitle),
                  subtitle: Text(strings.hwdecModeSubtitle),
                  trailing: DropdownButton<HwdecMode>(
                    value: settings.hwdecMode,
                    underline: const SizedBox.shrink(),
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                    items: HwdecMode.values
                        .map(
                          (m) => DropdownMenuItem(
                            value: m,
                            child: Text(hwdecModeLabel(m, strings)),
                          ),
                        )
                        .toList(growable: false),
                    onChanged: (value) {
                      if (value != null) settingsNotifier.setHwdecMode(value);
                    },
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.high_quality_outlined),
                  title: Text(strings.videoQualityTitle),
                  subtitle: Text(strings.videoQualitySubtitle),
                  trailing: DropdownButton<VideoQualityProfile>(
                    value: settings.videoQualityProfile,
                    underline: const SizedBox.shrink(),
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                    items: VideoQualityProfile.values
                        .map(
                          (q) => DropdownMenuItem(
                            value: q,
                            child: Text(videoQualityLabel(q, strings)),
                          ),
                        )
                        .toList(growable: false),
                    onChanged: (value) {
                      if (value != null) {
                        settingsNotifier.setVideoQualityProfile(value);
                      }
                    },
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.hdr_on_outlined),
                  title: Text(strings.hdrToneMappingTitle),
                  subtitle: Text(strings.hdrToneMappingSubtitle),
                  trailing: DropdownButton<HdrToneMapping>(
                    value: settings.hdrToneMapping,
                    underline: const SizedBox.shrink(),
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                    items: HdrToneMapping.values
                        .map(
                          (h) => DropdownMenuItem(
                            value: h,
                            child: Text(hdrToneMappingLabel(h, strings)),
                          ),
                        )
                        .toList(growable: false),
                    onChanged: (value) {
                      if (value != null) {
                        settingsNotifier.setHdrToneMapping(value);
                      }
                    },
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.storage_outlined),
                  title: Text(strings.bufferSizeTitle),
                  subtitle: Text(strings.bufferSizeSubtitle),
                  trailing: DropdownButton<int>(
                    value: settings.playerBufferMb,
                    underline: const SizedBox.shrink(),
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                    items: const <DropdownMenuItem<int>>[
                      DropdownMenuItem(value: 32, child: Text('32 MB')),
                      DropdownMenuItem(value: 128, child: Text('128 MB')),
                      DropdownMenuItem(value: 256, child: Text('256 MB')),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        settingsNotifier.setPlayerBufferMb(value);
                      }
                    },
                  ),
                ),
                const Divider(height: 1),
                SwitchListTile(
                  secondary: const Icon(Icons.headphones_outlined),
                  title: Text(strings.audioDownmixTitle),
                  subtitle: Text(strings.audioDownmixSubtitle),
                  value: settings.audioDownmixStereo,
                  onChanged: settingsNotifier.setAudioDownmixStereo,
                ),
                const Divider(height: 1),
                SwitchListTile(
                  secondary: const Icon(Icons.nightlight_outlined),
                  title: Text(strings.audioNightModeTitle),
                  subtitle: Text(strings.audioNightModeSubtitle),
                  value: settings.audioNightMode,
                  onChanged: settingsNotifier.setAudioNightMode,
                ),
                const Divider(height: 1),
                SwitchListTile(
                  secondary: const Icon(Icons.speaker_group_outlined),
                  title: Text(strings.audioPassthroughTitle),
                  subtitle: Text(strings.audioPassthroughSubtitle),
                  value: settings.audioPassthrough,
                  onChanged: settingsNotifier.setAudioPassthrough,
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
            ),
            const SizedBox(height: 12),

            // 4. Collapsible: Subtitle Rendering & Anti-Garble
            CollapsibleSettingsCard(
              icon: Icons.subtitles_outlined,
              title: strings.isZh ? '字幕渲染与防乱码' : 'Subtitles & Anti-Garble',
              subtitle:
                  '${subCodepage.label} · ${subFont.isEmpty ? (strings.isZh ? '系统字体' : 'System') : subFont}',
              children: [
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.closed_caption_outlined),
                  title: Text(strings.subtitleEncodingTitle),
                  subtitle: Text(strings.subtitleEncodingSubtitle),
                  trailing: DropdownButton<SubtitleCodepagePreference>(
                    value: subCodepage,
                    underline: const SizedBox.shrink(),
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                    items: SubtitleCodepagePreference.values
                        .map(
                          (p) =>
                              DropdownMenuItem(value: p, child: Text(p.label)),
                        )
                        .toList(growable: false),
                    onChanged: (value) {
                      if (value != null) {
                        ref
                            .read(subtitleCodepageProvider.notifier)
                            .select(value);
                      }
                    },
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.font_download_outlined),
                  title: Text(strings.subtitleFontTitle),
                  subtitle: Text(strings.subtitleFontSubtitle),
                  trailing: DropdownButton<String>(
                    value: subFont,
                    underline: const SizedBox.shrink(),
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                    items: <DropdownMenuItem<String>>[
                      const DropdownMenuItem(
                        value: 'Noto Sans CJK SC',
                        child: Text('Noto Sans CJK SC'),
                      ),
                      const DropdownMenuItem(
                        value: 'Source Han Sans SC',
                        child: Text('Source Han Sans SC'),
                      ),
                      DropdownMenuItem(
                        value: '',
                        child: Text(strings.isZh ? '跟随系统字体' : 'System Default'),
                      ),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        ref.read(subtitleFontProvider.notifier).select(value);
                      }
                    },
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.format_size_outlined),
                  title: Text(strings.subtitleScaleTitle),
                  trailing: DropdownButton<double>(
                    value:
                        const <double>[
                          0.8,
                          1.0,
                          1.2,
                          1.4,
                        ].contains(settings.subtitleScale)
                        ? settings.subtitleScale
                        : 1.0,
                    underline: const SizedBox.shrink(),
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                    items: const <DropdownMenuItem<double>>[
                      DropdownMenuItem(value: 0.8, child: Text('80%')),
                      DropdownMenuItem(value: 1.0, child: Text('100%')),
                      DropdownMenuItem(value: 1.2, child: Text('120%')),
                      DropdownMenuItem(value: 1.4, child: Text('140%')),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        settingsNotifier.setSubtitleScale(value);
                      }
                    },
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.vertical_align_bottom_outlined),
                  title: Text(strings.subtitlePosTitle),
                  trailing: DropdownButton<int>(
                    value:
                        const <int>[
                          85,
                          90,
                          95,
                          100,
                        ].contains(settings.subtitlePos)
                        ? settings.subtitlePos
                        : 95,
                    underline: const SizedBox.shrink(),
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                    items: const <DropdownMenuItem<int>>[
                      DropdownMenuItem(value: 85, child: Text('85%')),
                      DropdownMenuItem(value: 90, child: Text('90%')),
                      DropdownMenuItem(value: 95, child: Text('95%')),
                      DropdownMenuItem(value: 100, child: Text('100%')),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        settingsNotifier.setSubtitlePos(value);
                      }
                    },
                  ),
                ),
                const Divider(height: 1),
                SwitchListTile(
                  secondary: const Icon(Icons.text_format_outlined),
                  title: Text(strings.subtitleAssOverrideTitle),
                  subtitle: Text(strings.subtitleAssOverrideSubtitle),
                  value: settings.subtitleAssOverride,
                  onChanged: settingsNotifier.setSubtitleAssOverride,
                ),
              ],
            ),
            const SizedBox(height: 12),

            // 5. Collapsible: Keyboard & Mouse Shortcuts (Desktop only)
            if (capabilities.supportsDesktopShortcuts) ...[
              CollapsibleSettingsCard(
                icon: Icons.keyboard_outlined,
                title: strings.shortcutsSection,
                subtitle: strings.mouseShortcutsSummary,
                children: [
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.mouse_outlined),
                    title: Text(strings.isZh ? '鼠标手势与侧键' : 'Mouse Gestures'),
                    subtitle: Text(strings.mouseShortcutsSummary),
                  ),
                  const Divider(height: 1),
                  for (final entry in shortcutLabels(strings).entries) ...[
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.keyboard_outlined, size: 18),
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
              title: strings.isZh ? '隐私、安全与关于' : 'Privacy, Security & About',
              subtitle: 'Orbis · ${secretStore.backendLabel}',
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
                  subtitle: Text(secretStore.backendLabel),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.speed_outlined),
                  title: Text(strings.localProxyTitle),
                  subtitle: Text(strings.localProxySubtitle),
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
