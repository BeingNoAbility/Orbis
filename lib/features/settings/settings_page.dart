import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/preview/player_backend.dart';

/// 2B Modern Frosted Settings page:
/// Appearance & DPI font scaling, Language (System/ZH/EN), Browsing & Tray,
/// Privacy & History, Directory ICU4X sorting, Playback & Subtitles,
/// Customizable Shortcuts & Mouse controls, Security, and About.
/// (Site editing/deletion lives directly in the sidebar / site switcher menu.)
class SettingsPage extends ConsumerWidget {
  /// Creates the page.
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(appSettingsProvider);
    final settingsNotifier = ref.read(appSettingsProvider.notifier);
    final engine = ref.watch(playerEnginePreferenceProvider);
    final secretStore = ref.watch(secretStoreProvider);
    final sortLocale = ref.watch(sortLocaleProvider);
    final strings = ref.watch(appStringsProvider);
    final library = ref.watch(libraryProvider);
    final subCodepage = ref.watch(subtitleCodepageProvider);
    final subFont = ref.watch(subtitleFontProvider);

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(title: Text(strings.settingsTitle)),
      body: AppTheme.micaBackdrop(
        context,
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 780),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                children: [
                  _SettingsGroupCard(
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
                        leading: const Icon(Icons.translate_outlined),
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
                          onSelectionChanged: (selected) => settingsNotifier
                              .setLanguagePreference(selected.first),
                        ),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.text_fields_rounded),
                        title: Text(strings.fontSizeLabel),
                        subtitle: Text(strings.fontSizeSubtitle),
                        trailing: SegmentedButton<double>(
                          segments: const <ButtonSegment<double>>[
                            ButtonSegment<double>(
                              value: 0.90,
                              label: Text('90%'),
                            ),
                            ButtonSegment<double>(
                              value: 1.00,
                              label: Text('100%'),
                            ),
                            ButtonSegment<double>(
                              value: 1.10,
                              label: Text('110%'),
                            ),
                            ButtonSegment<double>(
                              value: 1.25,
                              label: Text('125%'),
                            ),
                          ],
                          selected: <double>{
                            _nearestScale(settings.uiFontScale),
                          },
                          onSelectionChanged: (selected) =>
                              settingsNotifier.setUiFontScale(selected.first),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _SettingsGroupCard(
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
                      SwitchListTile(
                        secondary: const Icon(Icons.minimize_rounded),
                        title: Text(strings.closeToTrayTitle),
                        subtitle: Text(strings.closeToTraySubtitle),
                        value: settings.closeToTray,
                        onChanged: settingsNotifier.setCloseToTray,
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _SettingsGroupCard(
                    title: strings.privacySection,
                    children: [
                      SwitchListTile(
                        secondary: const Icon(Icons.history_rounded),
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
                    ],
                  ),
                  const SizedBox(height: 12),
                  _SettingsGroupCard(
                    title: strings.sortingSection,
                    children: [
                      ListTile(
                        leading: const Icon(Icons.sort_by_alpha),
                        title: Text(strings.naturalSortTitle),
                        subtitle: Text(strings.naturalSortSubtitle),
                        trailing: DropdownButton<String?>(
                          value: sortLocale,
                          underline: const SizedBox.shrink(),
                          borderRadius: BorderRadius.circular(
                            AppTheme.radiusMd,
                          ),
                          items: <DropdownMenuItem<String?>>[
                            DropdownMenuItem<String?>(
                              value: null,
                              child: Text(
                                strings.isZh ? '自动（跟随系统/拼音）' : 'Auto (System)',
                              ),
                            ),
                            const DropdownMenuItem<String?>(
                              value: 'zh-u-co-pinyin',
                              child: Text('中文拼音'),
                            ),
                            const DropdownMenuItem<String?>(
                              value: 'zh-u-co-stroke',
                              child: Text('中文笔画'),
                            ),
                            const DropdownMenuItem<String?>(
                              value: 'en-US',
                              child: Text('English'),
                            ),
                            const DropdownMenuItem<String?>(
                              value: 'ja-JP',
                              child: Text('日本語'),
                            ),
                            const DropdownMenuItem<String?>(
                              value: 'ko-KR',
                              child: Text('한국어'),
                            ),
                            const DropdownMenuItem<String?>(
                              value: 'de-DE',
                              child: Text('Deutsch'),
                            ),
                          ],
                          onChanged: (value) {
                            ref
                                .read(sortLocaleProvider.notifier)
                                .setLocale(value);
                            ref.read(browserProvider.notifier).load();
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _SettingsGroupCard(
                    title: strings.playbackSection,
                    children: [
                      ListTile(
                        leading: const Icon(Icons.subtitles_outlined),
                        title: Text(strings.subtitleEncodingTitle),
                        subtitle: Text(strings.subtitleEncodingSubtitle),
                        trailing: DropdownButton<SubtitleCodepagePreference>(
                          value: subCodepage,
                          underline: const SizedBox.shrink(),
                          borderRadius: BorderRadius.circular(
                            AppTheme.radiusMd,
                          ),
                          items: SubtitleCodepagePreference.values
                              .map(
                                (p) => DropdownMenuItem(
                                  value: p,
                                  child: Text(p.label),
                                ),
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
                          borderRadius: BorderRadius.circular(
                            AppTheme.radiusMd,
                          ),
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
                              child: Text(
                                strings.isZh ? '跟随系统字体' : 'System Default',
                              ),
                            ),
                          ],
                          onChanged: (value) {
                            if (value != null) {
                              ref
                                  .read(subtitleFontProvider.notifier)
                                  .select(value);
                            }
                          },
                        ),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.video_settings_outlined),
                        title: Text(strings.playerEngineTitle),
                        subtitle: Text(switch (engine) {
                          PlayerEnginePreference.auto =>
                            strings.isZh ? '自动（优先 libmpv，TV 端支持 Media3 硬解回退）' : 'Auto (libmpv primary · Media3 TV hardware fallback)',
                          PlayerEnginePreference.mediaKit => 'libmpv',
                          PlayerEnginePreference.media3 => 'AndroidX Media3',
                        }),
                        trailing: SegmentedButton<PlayerEnginePreference>(
                          segments:
                              const <ButtonSegment<PlayerEnginePreference>>[
                                ButtonSegment<PlayerEnginePreference>(
                                  value: PlayerEnginePreference.auto,
                                  label: Text('Auto'),
                                ),
                                ButtonSegment<PlayerEnginePreference>(
                                  value: PlayerEnginePreference.mediaKit,
                                  label: Text('libmpv'),
                                ),
                                ButtonSegment<PlayerEnginePreference>(
                                  value: PlayerEnginePreference.media3,
                                  label: Text('Media3'),
                                ),
                              ],
                          selected: <PlayerEnginePreference>{engine},
                          onSelectionChanged: (selected) {
                            ref
                                .read(playerEnginePreferenceProvider.notifier)
                                .select(selected.first);
                          },
                        ),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.memory_outlined),
                        title: Text(strings.hwdecModeTitle),
                        subtitle: Text(strings.hwdecModeSubtitle),
                        trailing: DropdownButton<HwdecMode>(
                          value: settings.hwdecMode,
                          underline: const SizedBox.shrink(),
                          borderRadius: BorderRadius.circular(
                            AppTheme.radiusMd,
                          ),
                          items: <DropdownMenuItem<HwdecMode>>[
                            DropdownMenuItem(
                              value: HwdecMode.autoSafe,
                              child: Text(strings.hwdecAutoSafe),
                            ),
                            DropdownMenuItem(
                              value: HwdecMode.autoCopy,
                              child: Text(strings.hwdecAutoCopy),
                            ),
                            DropdownMenuItem(
                              value: HwdecMode.disabled,
                              child: Text(strings.hwdecDisabled),
                            ),
                          ],
                          onChanged: (value) {
                            if (value != null) {
                              settingsNotifier.setHwdecMode(value);
                            }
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
                          borderRadius: BorderRadius.circular(
                            AppTheme.radiusMd,
                          ),
                          items: <DropdownMenuItem<VideoQualityProfile>>[
                            DropdownMenuItem(
                              value: VideoQualityProfile.fast,
                              child: Text(strings.qualityFast),
                            ),
                            DropdownMenuItem(
                              value: VideoQualityProfile.balanced,
                              child: Text(strings.qualityBalanced),
                            ),
                            DropdownMenuItem(
                              value: VideoQualityProfile.high,
                              child: Text(strings.qualityHigh),
                            ),
                          ],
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
                          borderRadius: BorderRadius.circular(
                            AppTheme.radiusMd,
                          ),
                          items: <DropdownMenuItem<HdrToneMapping>>[
                            DropdownMenuItem(
                              value: HdrToneMapping.auto,
                              child: Text(strings.isZh ? '自动' : 'Auto'),
                            ),
                            const DropdownMenuItem(
                              value: HdrToneMapping.bt2446a,
                              child: Text('BT.2446a'),
                            ),
                            const DropdownMenuItem(
                              value: HdrToneMapping.hable,
                              child: Text('Hable'),
                            ),
                            const DropdownMenuItem(
                              value: HdrToneMapping.reinhard,
                              child: Text('Reinhard'),
                            ),
                          ],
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
                          borderRadius: BorderRadius.circular(
                            AppTheme.radiusMd,
                          ),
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
                          borderRadius: BorderRadius.circular(
                            AppTheme.radiusMd,
                          ),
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
                        leading: const Icon(
                          Icons.vertical_align_bottom_outlined,
                        ),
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
                          borderRadius: BorderRadius.circular(
                            AppTheme.radiusMd,
                          ),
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
                        secondary: const Icon(Icons.subtitles_outlined),
                        title: Text(strings.subtitleAssOverrideTitle),
                        subtitle: Text(strings.subtitleAssOverrideSubtitle),
                        value: settings.subtitleAssOverride,
                        onChanged: settingsNotifier.setSubtitleAssOverride,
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
                        onTap: () => _editCustomMpvOptions(
                          context,
                          ref,
                          strings,
                          settings.customMpvOptions,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _SettingsGroupCard(
                    title: strings.shortcutsSection,
                    children: [
                      ListTile(
                        leading: const Icon(Icons.mouse_outlined),
                        title: Text(
                          strings.isZh ? '鼠标手势与侧键' : 'Mouse Gestures',
                        ),
                        subtitle: Text(strings.mouseShortcutsSummary),
                      ),
                      const Divider(height: 1),
                      for (final entry in _shortcutLabels(strings).entries) ...[
                        ListTile(
                          dense: true,
                          leading: const Icon(
                            Icons.keyboard_outlined,
                            size: 18,
                          ),
                          title: Text(entry.value),
                          trailing: OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                            ),
                            onPressed: () => _captureShortcut(
                              context,
                              ref,
                              actionId: entry.key,
                              actionLabel: entry.value,
                              prompt: strings.pressNewKeyHint,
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
                  _SettingsGroupCard(
                    title: strings.securitySection,
                    children: [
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
                    ],
                  ),
                  const SizedBox(height: 12),
                  _SettingsGroupCard(
                    title: strings.aboutSection,
                    children: [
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
          ),
        ),
      ),
    );
  }

  static double _nearestScale(double scale) {
    const presets = <double>[0.90, 1.00, 1.10, 1.25];
    var best = 1.00;
    var bestDiff = 999.0;
    for (final p in presets) {
      final d = (scale - p).abs();
      if (d < bestDiff) {
        bestDiff = d;
        best = p;
      }
    }
    return best;
  }

  static Map<String, String> _shortcutLabels(dynamic strings) {
    final zh = strings.isZh as bool;
    return <String, String>{
      'playPause': zh ? '播放 / 暂停' : 'Play / Pause',
      'fullscreen': zh ? '全屏切换' : 'Toggle Fullscreen',
      'seekBack': zh ? '快退 10 秒' : 'Seek Back 10s',
      'seekForward': zh ? '快进 10 秒' : 'Seek Forward 10s',
      'newTab': zh ? '新建标签页' : 'New Tab',
      'closeTab': zh ? '关闭标签页' : 'Close Tab',
      'refresh': zh ? '刷新目录' : 'Refresh Folder',
      'focusSearch': zh ? '聚焦搜索框' : 'Focus Search',
    };
  }

  Future<void> _captureShortcut(
    BuildContext context,
    WidgetRef ref, {
    required String actionId,
    required String actionLabel,
    required String prompt,
  }) async {
    final captured = await showDialog<String>(
      context: context,
      builder: (ctx) => _KeyCaptureDialog(title: actionLabel, prompt: prompt),
    );
    if (captured != null && captured.isNotEmpty) {
      ref.read(appSettingsProvider.notifier).setShortcut(actionId, captured);
    }
  }
}

class _KeyCaptureDialog extends StatefulWidget {
  const _KeyCaptureDialog({required this.title, required this.prompt});

  final String title;
  final String prompt;

  @override
  State<_KeyCaptureDialog> createState() => _KeyCaptureDialogState();
}

class _KeyCaptureDialogState extends State<_KeyCaptureDialog> {
  final FocusNode _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return KeyboardListener(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: (event) {
        if (event is! KeyDownEvent) return;
        final key = event.logicalKey;
        if (key == LogicalKeyboardKey.escape) {
          Navigator.of(context).pop();
          return;
        }
        if (key == LogicalKeyboardKey.controlLeft ||
            key == LogicalKeyboardKey.controlRight ||
            key == LogicalKeyboardKey.shiftLeft ||
            key == LogicalKeyboardKey.shiftRight ||
            key == LogicalKeyboardKey.altLeft ||
            key == LogicalKeyboardKey.altRight) {
          return;
        }
        final keys = HardwareKeyboard.instance.logicalKeysPressed;
        final ctrl =
            keys.contains(LogicalKeyboardKey.controlLeft) ||
            keys.contains(LogicalKeyboardKey.controlRight);
        final alt =
            keys.contains(LogicalKeyboardKey.altLeft) ||
            keys.contains(LogicalKeyboardKey.altRight);
        final label = key.keyLabel.isEmpty ? key.debugName ?? '' : key.keyLabel;
        if (label.isEmpty) return;
        final parts = <String>[
          if (ctrl) 'Ctrl',
          if (alt) 'Alt',
          label == ' ' ? 'Space' : label,
        ];
        Navigator.of(context).pop(parts.join('+'));
      },
      child: AlertDialog(
        title: Text(widget.title),
        content: Text(widget.prompt),
      ),
    );
  }
}

Future<void> _editCustomMpvOptions(
  BuildContext context,
  WidgetRef ref,
  AppStrings strings,
  String initialValue,
) async {
  final controller = TextEditingController(text: initialValue);
  final saved = await showDialog<String>(
    context: context,
    builder: (ctx) {
      return StatefulBuilder(
        builder: (ctx, setModalState) {
          final parsed = PlayerEngineConfig.sanitizeCustomMpvOptions(
            controller.text,
          );
          return AlertDialog(
            title: Text(strings.customMpvTitle),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    strings.customMpvSubtitle,
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: controller,
                    maxLines: 5,
                    decoration: const InputDecoration(
                      hintText: 'sharpen=0.3\ndeband-iterations=2',
                    ),
                    onChanged: (_) => setModalState(() {}),
                  ),
                  if (parsed.blockedKeys.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      '${strings.customMpvBlockedNotice}${parsed.blockedKeys.join(', ')}',
                      style: Theme.of(ctx).textTheme.bodySmall
                          ?.copyWith(color: Theme.of(ctx).colorScheme.error),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: Text(strings.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
                child: Text(strings.save),
              ),
            ],
          );
        },
      );
    },
  );
  controller.dispose();
  if (saved != null) {
    ref.read(appSettingsProvider.notifier).setCustomMpvOptions(saved);
  }
}

class _SettingsGroupCard extends StatelessWidget {
  const _SettingsGroupCard({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 4, 6, 6),
          child: Text(
            title,
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: Theme.of(context).colorScheme.primary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        AppTheme.frostedPanel(
          context,
          borderRadius: AppTheme.radiusLg,
          child: Column(mainAxisSize: MainAxisSize.min, children: children),
        ),
      ],
    );
  }
}
