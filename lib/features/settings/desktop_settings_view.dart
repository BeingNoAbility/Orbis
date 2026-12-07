import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/local_openlist_provider.dart';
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
    final subCodepage = ref.watch(subtitleCodepageProvider);
    final subFont = ref.watch(subtitleFontProvider);
    final sidecarState = capabilities.supportsLocalOpenListSidecar
        ? ref.watch(localOpenListProvider)
        : null;
    final sidecarStatus = sidecarState?.status;
    final sidecarSummary = sidecarStatus == null
        ? ''
        : sidecarStatus.phase == SidecarPhase.running
        ? (strings.isZh
              ? '运行中 · ${sidecarStatus.localUrl}${sidecarStatus.installedVersion.isNotEmpty ? ' · ${sidecarStatus.installedVersion}' : ''}'
              : 'Running · ${sidecarStatus.localUrl}${sidecarStatus.installedVersion.isNotEmpty ? ' · ${sidecarStatus.installedVersion}' : ''}')
        : sidecarStatus.installed
        ? (strings.isZh ? '已安装 · 已停止' : 'Installed · Stopped')
        : (strings.isZh
              ? '未安装 · 按需启用支持 40+ 网盘与存储协议'
              : 'Not installed · On-demand 40+ cloud & protocol engine');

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
                    compact: true,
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
                    compact: true,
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
                    compact: true,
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

            // 2.5 Collapsible: Desktop Local OpenList Sidecar Engine (Desktop OS ONLY)
            if (capabilities.supportsLocalOpenListSidecar &&
                sidecarStatus != null) ...[
              CollapsibleSettingsCard(
                icon: Icons.hub_rounded,
                title: strings.isZh
                    ? '本机聚合引擎（OpenList Sidecar）'
                    : 'Local Aggregation Engine (OpenList)',
                subtitle: sidecarSummary,
                children: [
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.tune_rounded),
                    title: Text(
                      strings.isZh ? '打开本机引擎控制台' : 'Open Local Engine Console',
                    ),
                    subtitle: Text(
                      strings.isZh
                          ? '一键下载 / 启停 / 打开 WebUI 挂载网盘 / 局域网扫码共享给手机与电视'
                          : 'Download, start/stop, launch WebUI & LAN QR sharing',
                    ),
                    trailing: FilledButton.tonal(
                      onPressed: () => LocalOpenListDialog.show(context),
                      child: Text(strings.isZh ? '管理引擎' : 'Manage'),
                    ),
                    onTap: () => LocalOpenListDialog.show(context),
                  ),
                  const Divider(height: 1),
                  SwitchListTile(
                    secondary: const Icon(Icons.power_settings_new_rounded),
                    title: Text(
                      strings.isZh ? '随 Orbis 启动自动运行' : 'Auto-start with Orbis',
                    ),
                    value: sidecarStatus.autoStart,
                    onChanged: (v) => ref
                        .read(localOpenListProvider.notifier)
                        .updateConfig(autoStart: v),
                  ),
                  const Divider(height: 1),
                  SwitchListTile(
                    secondary: const Icon(Icons.wifi_tethering_rounded),
                    title: Text(
                      strings.isZh
                          ? '允许局域网访问（共享给手机 / 电视）'
                          : 'Allow LAN Access (Mobile / TV)',
                    ),
                    value: sidecarStatus.bindLan,
                    onChanged: (v) => ref
                        .read(localOpenListProvider.notifier)
                        .updateConfig(bindLan: v),
                  ),
                ],
              ),
              const SizedBox(height: 12),
            ],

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
                InlineAccordionSelector<int>(
                  icon: Icons.fast_forward_rounded,
                  title: strings.isZh
                      ? '快进 / 快退步进秒数'
                      : 'Seek Forward / Back Step',
                  subtitle: strings.isZh ? '播放器快进/快退按钮、方向键与两侧双击共用的跳转时长' : 'Step used by seek buttons, arrow keys, and side double-taps',
                  currentLabel: '${settings.playerSeekSeconds}s',
                  selectedValue: settings.playerSeekSeconds,
                  options: <(int, String, String?)>[
                    (5, strings.isZh ? '5 秒' : '5 seconds', null),
                    (
                      10,
                      strings.isZh ? '10 秒（默认）' : '10 seconds (Default)',
                      null,
                    ),
                    (15, strings.isZh ? '15 秒' : '15 seconds', null),
                    (30, strings.isZh ? '30 秒' : '30 seconds', null),
                    (60, strings.isZh ? '60 秒' : '60 seconds', null),
                    (-1, strings.isZh ? '自定义秒数…' : 'Custom seconds…', null),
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
                  currentLabel: hwdecModeLabel(settings.hwdecMode, strings),
                  selectedValue: settings.hwdecMode,
                  options: HwdecMode.values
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
                  includeAudioPassthrough: true,
                  includeCustomMpv: false,
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.open_in_new_rounded),
                  title: Text(
                    strings.isZh
                        ? '外部播放器（直链透传）'
                        : 'External Player (Direct Stream)',
                  ),
                  subtitle: Text(
                    settings.externalPlayerPath.trim().isEmpty
                        ? (strings.isZh
                              ? '自动探测（IINA / PotPlayer / mpv / VLC / 系统默认）'
                              : 'Auto-detect (IINA / PotPlayer / mpv / VLC / OS default)')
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
                          child: Text(strings.isZh ? '恢复自动' : 'Auto'),
                        ),
                      OutlinedButton(
                        onPressed: () async {
                          final picked =
                              await NativeFileBridge.pickOpenFilePath(
                                title: strings.isZh
                                    ? '选择外部播放器可执行文件'
                                    : 'Select External Media Player',
                              );
                          if (picked != null && picked.isNotEmpty) {
                            settingsNotifier.setExternalPlayerPath(picked);
                          }
                        },
                        child: Text(strings.isZh ? '选择…' : 'Choose…'),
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
                subtitle: strings.isZh ? '文件管理 16 项 · 播放器 14 项（点击按键可自定义录制）' : '16 File Manager · 14 Player shortcuts (click any key to rebind)',
                children: [
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.mouse_outlined),
                    title: Text(strings.isZh ? '鼠标手势与侧键' : 'Mouse Gestures'),
                    subtitle: Text(strings.mouseShortcutsSummary),
                  ),
                  const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        strings.isZh ? '文件管理快捷键' : 'File Manager Shortcuts',
                        style: Theme.of(context).textTheme.labelMedium
                            ?.copyWith(
                              color: Theme.of(context).colorScheme.primary,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                    ),
                  ),
                  for (final entry in fileManagerShortcutLabels(
                    strings,
                  ).entries) ...[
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
                        strings.isZh ? '播放器快捷键' : 'Player Shortcuts',
                        style: Theme.of(context).textTheme.labelMedium
                            ?.copyWith(
                              color: Theme.of(context).colorScheme.primary,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                    ),
                  ),
                  for (final entry in playerShortcutLabels(
                    strings,
                  ).entries) ...[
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
