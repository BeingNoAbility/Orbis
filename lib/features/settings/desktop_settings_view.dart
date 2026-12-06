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
                InlineAccordionSelector<HwdecMode>(
                  icon: Icons.memory_outlined,
                  title: strings.hwdecModeTitle,
                  subtitle: strings.hwdecModeSubtitle,
                  currentLabel: hwdecModeLabel(settings.hwdecMode, strings),
                  selectedValue: settings.hwdecMode,
                  options: HwdecMode.values
                      .map((m) => (m, hwdecModeLabel(m, strings), null))
                      .toList(growable: false),
                  onSelected: settingsNotifier.setHwdecMode,
                ),
                const Divider(height: 1),
                InlineAccordionSelector<VideoQualityProfile>(
                  icon: Icons.high_quality_outlined,
                  title: strings.videoQualityTitle,
                  subtitle: strings.videoQualitySubtitle,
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
                  icon: Icons.hdr_on_outlined,
                  title: strings.hdrToneMappingTitle,
                  subtitle: strings.hdrToneMappingSubtitle,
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
                  icon: Icons.storage_outlined,
                  title: strings.bufferSizeTitle,
                  subtitle: strings.bufferSizeSubtitle,
                  currentLabel: '${settings.playerBufferMb} MB',
                  selectedValue: settings.playerBufferMb,
                  options: const <(int, String, String?)>[
                    (32, '32 MB', null),
                    (128, '128 MB', null),
                    (256, '256 MB', null),
                  ],
                  onSelected: settingsNotifier.setPlayerBufferMb,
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
                InlineAccordionSelector<SubtitleCodepagePreference>(
                  icon: Icons.closed_caption_outlined,
                  title: strings.subtitleEncodingTitle,
                  subtitle: strings.subtitleEncodingSubtitle,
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
                  subtitle: strings.subtitleFontSubtitle,
                  currentLabel: subFont.isEmpty
                      ? (strings.isZh ? '跟随系统字体' : 'System Default')
                      : subFont,
                  selectedValue: subFont,
                  options: <(String, String, String?)>[
                    ('Noto Sans CJK SC', 'Noto Sans CJK SC', null),
                    ('Source Han Sans SC', 'Source Han Sans SC', null),
                    ('', strings.isZh ? '跟随系统字体' : 'System Default', null),
                  ],
                  onSelected: (v) =>
                      ref.read(subtitleFontProvider.notifier).select(v),
                ),
                const Divider(height: 1),
                InlineAccordionSelector<double>(
                  icon: Icons.format_size_outlined,
                  title: strings.subtitleScaleTitle,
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
                  leading: const Icon(Icons.sync_alt_rounded),
                  title: Text(
                    strings.isZh
                        ? '跨设备配置同步（导入 / 导出）'
                        : 'Cross-Device Config Sync (Import / Export)',
                  ),
                  subtitle: Text(
                    strings.isZh ? '生成同步二维码或导出/导入 JSON 站点配置（默认不含密码）' : 'Export QR/JSON site bundle (passwords off by default) or import from another device',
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
                  subtitle: Text(
                    strings.isZh ? '快速引导配置外观、站点连接与默认播放策略' : 'Walk through theme, site setup, and playback presets',
                  ),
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
