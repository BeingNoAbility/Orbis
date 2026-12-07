import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/platform/shortcut_matcher.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/orbis_dialogs.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/src/rust/models.dart';

/// Shared frosted card container for Settings sections.
class SettingsGroupCard extends StatelessWidget {
  /// Creates a group card.
  const SettingsGroupCard({
    required this.title,
    required this.children,
    super.key,
  });

  /// Section title rendered above the frosted panel.
  final String title;

  /// Child rows inside the card.
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 4, 6, 8),
          child: Text(
            title,
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.primary,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.2,
            ),
          ),
        ),
        RepaintBoundary(
          child: Material(
            color: theme.brightness == Brightness.dark
                ? const Color(0xFF151E2C).withValues(alpha: 0.88)
                : Colors.white.withValues(alpha: 0.88),
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppTheme.radiusLg),
              side: BorderSide(
                color: theme.brightness == Brightness.dark
                    ? Colors.white.withValues(alpha: 0.10)
                    : const Color(0xFFCBD5E1).withValues(alpha: 0.65),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(mainAxisSize: MainAxisSize.min, children: children),
          ),
        ),
      ],
    );
  }
}

/// Collapsible frosted card (`ExpansionTile`) so advanced settings stay tucked
/// away until needed, keeping Settings clean and scannable.
class CollapsibleSettingsCard extends StatelessWidget {
  /// Creates a collapsible card.
  const CollapsibleSettingsCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.children,
    this.initiallyExpanded = false,
    super.key,
  });

  /// Leading section icon.
  final IconData icon;

  /// Section header title.
  final String title;

  /// Concise summary shown while collapsed.
  final String subtitle;

  /// Child rows revealed when expanded.
  final List<Widget> children;

  /// Whether the section starts expanded.
  final bool initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return RepaintBoundary(
      child: Material(
        color: theme.brightness == Brightness.dark
            ? const Color(0xFF151E2C).withValues(alpha: 0.88)
            : Colors.white.withValues(alpha: 0.88),
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusLg),
          side: BorderSide(
            color: theme.brightness == Brightness.dark
                ? Colors.white.withValues(alpha: 0.10)
                : const Color(0xFFCBD5E1).withValues(alpha: 0.65),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Theme(
          data: theme.copyWith(dividerColor: Colors.transparent),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppTheme.radiusLg),
            child: ExpansionTile(
              initiallyExpanded: initiallyExpanded,
              leading: Icon(icon, color: theme.colorScheme.primary),
              title: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              children: children,
            ),
          ),
        ),
      ),
    );
  }
}

/// Localized labels for customizable Desktop File Manager shortcuts (16 actions).
Map<String, String> fileManagerShortcutLabels(
  AppStrings strings,
) => <String, String>{
  'newTab': strings.isZh ? '新建标签页' : 'New Tab',
  'closeTab': strings.isZh ? '关闭标签页' : 'Close Tab',
  'refresh': strings.isZh ? '刷新目录' : 'Refresh Folder',
  'focusSearch': strings.isZh ? '聚焦搜索框' : 'Focus Search',
  'goUp': strings.isZh ? '返回上级目录' : 'Go to Parent Folder',
  'newFolder': strings.isZh ? '新建文件夹' : 'New Folder',
  'copy': strings.isZh ? '复制选中项' : 'Copy Selection',
  'cut': strings.isZh ? '剪切选中项' : 'Cut Selection',
  'paste': strings.isZh ? '粘贴到当前目录' : 'Paste Here',
  'rename': strings.isZh ? '重命名' : 'Rename',
  'delete': strings.isZh ? '删除选中项' : 'Delete Selection',
  'selectAll': strings.isZh ? '全选当前目录' : 'Select All',
  'toggleViewMode': strings.isZh ? '切换列表 / 网格视图' : 'Toggle List / Grid View',
  'toggleSplitView': strings.isZh ? '开启 / 关闭双栏分屏' : 'Toggle Split View',
  'toggleTransfers': strings.isZh ? '打开 / 收起传输队列' : 'Toggle Transfer Queue',
  'toggleInspector': strings.isZh ? '打开 / 收起详情侧栏' : 'Toggle Inspector Pane',
};

/// Localized labels for customizable Player shortcuts (14 actions).
Map<String, String> playerShortcutLabels(AppStrings strings) =>
    <String, String>{
      'playPause': strings.isZh ? '播放 / 暂停' : 'Play / Pause',
      'fullscreen': strings.isZh ? '切换全屏' : 'Toggle Fullscreen',
      'seekBack': strings.isZh ? '快退（按设定步进）' : 'Seek Backward',
      'seekForward': strings.isZh ? '快进（按设定步进）' : 'Seek Forward',
      'volumeUp': strings.isZh ? '增大音量' : 'Volume Up',
      'volumeDown': strings.isZh ? '减小音量' : 'Volume Down',
      'mute': strings.isZh ? '静音 / 取消静音' : 'Mute / Unmute',
      'prevEpisode': strings.isZh ? '上一集' : 'Previous Episode',
      'nextEpisode': strings.isZh ? '下一集' : 'Next Episode',
      'speedDown': strings.isZh ? '降低倍速' : 'Decrease Speed',
      'speedUp': strings.isZh ? '提高倍速' : 'Increase Speed',
      'speedReset': strings.isZh ? '恢复 1.0x 原速' : 'Reset Speed (1.0x)',
      'cycleSubtitle': strings.isZh ? '切换字幕轨道' : 'Cycle Subtitle Track',
      'cycleFitMode': strings.isZh ? '切换画面比例' : 'Cycle Aspect Ratio',
    };

/// Human-readable label for [PlayerVerticalSwipeAction].
String verticalSwipeActionLabel(
  PlayerVerticalSwipeAction action,
  AppStrings strings,
) => switch (action) {
  PlayerVerticalSwipeAction.brightness =>
    strings.isZh ? '调节屏幕亮度' : 'Screen Brightness',
  PlayerVerticalSwipeAction.volume => strings.isZh ? '调节媒体音量' : 'Media Volume',
  PlayerVerticalSwipeAction.off => strings.isZh ? '关闭手势' : 'Disabled',
};

/// Prompts for a custom player seek step in seconds (`1..300`).
Future<void> promptCustomSeekSecondsDialog(
  BuildContext context,
  WidgetRef ref,
  AppStrings strings,
  int currentSeconds,
) async {
  final raw = await showOrbisTextDialog(
    context: context,
    strings: strings,
    title: strings.isZh ? '自定义快进 / 快退秒数' : 'Custom Seek Step (Seconds)',
    label: strings.isZh ? '步进秒数（1 ~ 300）' : 'Seconds (1–300)',
    initial: '$currentSeconds',
  );
  if (raw == null) return;
  final parsed = int.tryParse(raw.trim());
  if (parsed == null || parsed <= 0) return;
  ref.read(appSettingsProvider.notifier).setPlayerSeekSeconds(parsed);
}

/// Human-readable label for [HwdecMode].
String hwdecModeLabel(HwdecMode mode, AppStrings strings) => switch (mode) {
  HwdecMode.autoSafe => strings.hwdecAutoSafe,
  HwdecMode.autoCopy => strings.hwdecAutoCopy,
  HwdecMode.disabled => strings.hwdecDisabled,
};

/// Human-readable label for [VideoQualityProfile].
String videoQualityLabel(VideoQualityProfile profile, AppStrings strings) =>
    switch (profile) {
      VideoQualityProfile.fast => strings.qualityFast,
      VideoQualityProfile.balanced => strings.qualityBalanced,
      VideoQualityProfile.high => strings.qualityHigh,
    };

/// Human-readable label for [HdrToneMapping].
String hdrToneMappingLabel(HdrToneMapping mapping, AppStrings strings) =>
    switch (mapping) {
      HdrToneMapping.auto => strings.isZh ? '自动' : 'Auto',
      HdrToneMapping.bt2446a => 'BT.2446a',
      HdrToneMapping.hable => 'Hable',
      HdrToneMapping.reinhard => 'Reinhard',
    };

/// Human-readable label for [PlayerEnginePreference].
String playerEngineLabel(PlayerEnginePreference pref, AppStrings strings) =>
    switch (pref) {
      PlayerEnginePreference.auto => strings.isZh ? '自动' : 'Auto',
      PlayerEnginePreference.mediaKit => 'libmpv',
      PlayerEnginePreference.media3 => 'Media3',
    };

/// Modal dialog to capture a new keyboard shortcut on Desktop.
Future<void> captureShortcutDialog(
  BuildContext context,
  WidgetRef ref, {
  required String actionId,
  required String actionLabel,
  required String prompt,
  required String cancelLabel,
}) async {
  final focusNode = FocusNode();
  final captured = await showDialog<String>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.42),
    builder: (ctx) {
      final theme = Theme.of(ctx);
      final scheme = theme.colorScheme;
      return KeyboardListener(
        focusNode: focusNode,
        autofocus: true,
        onKeyEvent: (event) {
          if (event is! KeyDownEvent) return;
          if (event.logicalKey == LogicalKeyboardKey.escape) {
            Navigator.of(ctx).pop();
            return;
          }
          final spec = ShortcutMatcher.formatKeyEvent(event);
          if (spec != null && spec.isNotEmpty) {
            Navigator.of(ctx).pop(spec);
          }
        },
        child: OrbisFrostedDialog(
          maxWidth: 400,
          maxHeight: 240,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.keyboard_outlined, color: scheme.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      actionLabel,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 16,
                ),
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                  border: Border.all(
                    color: scheme.primary.withValues(alpha: 0.28),
                  ),
                ),
                child: Text(
                  prompt,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium,
                ),
              ),
              const SizedBox(height: 14),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: Text(cancelLabel),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
  focusNode.dispose();
  if (captured != null && captured.isNotEmpty) {
    final existing = ref.read(appSettingsProvider).shortcuts;
    final strings = ref.read(appStringsProvider);
    final isPlayerAction = playerShortcutLabels(strings).containsKey(actionId);
    final peerLabels = isPlayerAction
        ? playerShortcutLabels(strings)
        : fileManagerShortcutLabels(strings);
    final conflict = existing.entries
        .where(
          (e) =>
              e.key != actionId &&
              peerLabels.containsKey(e.key) &&
              e.value.toLowerCase() == captured.toLowerCase(),
        )
        .firstOrNull;
    ref.read(appSettingsProvider.notifier).setShortcut(actionId, captured);
    if (conflict != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.isZh
                ? '提示：「$captured」同时绑定了「${peerLabels[conflict.key]}」'
                : 'Note: "$captured" is also assigned to "${peerLabels[conflict.key]}"',
          ),
        ),
      );
    }
  }
}

/// Modal dialog to edit advanced custom `mpv` options with live unsafe-key guard.
Future<void> editCustomMpvOptionsDialog(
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

/// Unified inline collapsible single-select tile shared across Desktop and
/// Mobile settings. Replaces OS-mismatched dropdown popups and bottom sheets
/// with a smooth in-place accordion that matches Orbis's frosted design system.
class InlineAccordionSelector<T> extends StatefulWidget {
  /// Creates an inline collapsible option selector.
  const InlineAccordionSelector({
    required this.icon,
    required this.title,
    required this.currentLabel,
    required this.selectedValue,
    required this.options,
    required this.onSelected,
    this.subtitle,
    super.key,
  });

  /// Leading icon.
  final IconData icon;

  /// Setting title.
  final String title;

  /// Optional short explanation shown under the title.
  final String? subtitle;

  /// Currently selected value label displayed on the right before expansion.
  final String currentLabel;

  /// Currently active option value.
  final T selectedValue;

  /// List of `(value, label, optionalSubtitle)` choices.
  final List<(T, String, String?)> options;

  /// Called when the user picks a choice.
  final ValueChanged<T> onSelected;

  @override
  State<InlineAccordionSelector<T>> createState() =>
      _InlineAccordionSelectorState<T>();
}

class _InlineAccordionSelectorState<T>
    extends State<InlineAccordionSelector<T>> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          leading: Icon(widget.icon, size: 22),
          title: Text(
            widget.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: widget.subtitle == null
              ? null
              : Text(
                  widget.subtitle!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 150),
                child: Text(
                  widget.currentLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: _expanded ? scheme.primary : scheme.onSurfaceVariant,
                    fontWeight: _expanded ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              AnimatedRotation(
                turns: _expanded ? 0.5 : 0.0,
                duration: const Duration(milliseconds: 160),
                child: Icon(
                  Icons.expand_more_rounded,
                  size: 20,
                  color: _expanded ? scheme.primary : scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          onTap: () => setState(() => _expanded = !_expanded),
        ),
        ClipRect(
          child: AnimatedSize(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: _expanded
                ? Container(
                    margin: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest.withValues(
                        alpha: 0.45,
                      ),
                      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                      border: Border.all(
                        color: scheme.outlineVariant.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < widget.options.length; i++) ...[
                          if (i > 0)
                            Divider(
                              height: 1,
                              indent: 14,
                              endIndent: 14,
                              color: scheme.outlineVariant.withValues(
                                alpha: 0.25,
                              ),
                            ),
                          _buildOptionRow(context, widget.options[i]),
                        ],
                      ],
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ),
      ],
    );
  }

  Widget _buildOptionRow(BuildContext context, (T, String, String?) opt) {
    final scheme = Theme.of(context).colorScheme;
    final active = opt.$1 == widget.selectedValue;
    return InkWell(
      borderRadius: BorderRadius.circular(AppTheme.radiusSm),
      onTap: () {
        widget.onSelected(opt.$1);
        setState(() => _expanded = false);
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    opt.$2,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                      color: active ? scheme.primary : scheme.onSurface,
                    ),
                  ),
                  if (opt.$3 != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      opt.$3!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (active)
              Icon(Icons.check_rounded, size: 18, color: scheme.primary),
          ],
        ),
      ),
    );
  }
}

/// Shared advanced video/audio/buffer tuning rows reused by Desktop and Mobile
/// Settings views so both shells stay behaviorally identical with minimal duplication.
List<Widget> buildCommonPlaybackTuningTiles({
  required BuildContext context,
  required WidgetRef ref,
  required AppStrings strings,
  required AppSettingsState settings,
  required AppSettingsNotifier settingsNotifier,
  bool showSubtitles = true,
  bool includeAudioPassthrough = false,
  bool includeAssOverride = false,
  bool includeCustomMpv = true,
  List<int> bufferChoices = const <int>[32, 128, 256],
}) {
  return <Widget>[
    InlineAccordionSelector<VideoQualityProfile>(
      icon: Icons.high_quality_outlined,
      title: strings.videoQualityTitle,
      subtitle: showSubtitles ? strings.videoQualitySubtitle : null,
      currentLabel: videoQualityLabel(settings.videoQualityProfile, strings),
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
      subtitle: showSubtitles ? strings.hdrToneMappingSubtitle : null,
      currentLabel: hdrToneMappingLabel(settings.hdrToneMapping, strings),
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
      subtitle: showSubtitles ? strings.bufferSizeSubtitle : null,
      currentLabel: '${settings.playerBufferMb} MB',
      selectedValue: settings.playerBufferMb,
      options: bufferChoices
          .map((mb) => (mb, '$mb MB', null))
          .toList(growable: false),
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
      subtitle: showSubtitles ? Text(strings.audioDownmixSubtitle) : null,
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
      subtitle: showSubtitles ? Text(strings.audioNightModeSubtitle) : null,
      value: settings.audioNightMode,
      onChanged: settingsNotifier.setAudioNightMode,
    ),
    if (includeAudioPassthrough) ...[
      const Divider(height: 1),
      SwitchListTile(
        secondary: const Icon(Icons.speaker_group_outlined),
        title: Text(strings.audioPassthroughTitle),
        subtitle: showSubtitles ? Text(strings.audioPassthroughSubtitle) : null,
        value: settings.audioPassthrough,
        onChanged: settingsNotifier.setAudioPassthrough,
      ),
    ],
    if (includeAssOverride) ...[
      const Divider(height: 1),
      SwitchListTile(
        secondary: const Icon(Icons.text_format_rounded),
        title: Text(
          strings.subtitleAssOverrideTitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: showSubtitles
            ? Text(strings.subtitleAssOverrideSubtitle)
            : null,
        value: settings.subtitleAssOverride,
        onChanged: settingsNotifier.setSubtitleAssOverride,
      ),
    ],
    if (includeCustomMpv) ...[
      const Divider(height: 1),
      ListTile(
        leading: const Icon(Icons.tune_outlined),
        title: Text(
          strings.customMpvTitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: showSubtitles
            ? Text(
                settings.customMpvOptions.trim().isEmpty
                    ? strings.customMpvSubtitle
                    : settings.customMpvOptions.trim().replaceAll('\n', ' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              )
            : null,
        trailing: const Icon(Icons.chevron_right_rounded, size: 20),
        onTap: () => editCustomMpvOptionsDialog(
          context,
          ref,
          strings,
          settings.customMpvOptions,
        ),
      ),
    ],
  ];
}

/// Shared unified cache directory selector & granular cache manager (Desktop + Mobile).
class TempCacheDirSettingsTile extends ConsumerWidget {
  /// Creates the tile.
  const TempCacheDirSettingsTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tempCacheDir = ref.watch(
      appSettingsProvider.select((s) => s.tempCacheDir),
    );
    final strings = ref.watch(appStringsProvider);
    final currentPath = NativeFileBridge.effectiveCacheDirPath(tempCacheDir);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          leading: const Icon(Icons.folder_special_outlined),
          title: Text(
            strings.isZh ? '应用缓存目录' : 'App Cache Directory',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            strings.isZh
                ? '统一存放外部应用打开暂存、图片/封面缩略图与预览临时缓存：$currentPath'
                : 'Unified cache for external-app staging, thumbnails & preview temp files: $currentPath',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton(
                onPressed: () async {
                  var picked = await NativeFileBridge.pickDirectoryPath(
                    title: strings.isZh
                        ? '选择应用缓存目录'
                        : 'Choose App Cache Directory',
                  );
                  if (picked == null && context.mounted) {
                    picked = await showOrbisTextDialog(
                      context: context,
                      strings: strings,
                      title: strings.isZh
                          ? '设置应用缓存目录'
                          : 'Set App Cache Directory',
                      label: strings.isZh ? '本地目录路径' : 'Local folder path',
                      initial: currentPath,
                    );
                  }
                  if (picked != null && picked.trim().isNotEmpty) {
                    ref
                        .read(appSettingsProvider.notifier)
                        .setTempCacheDir(picked);
                  }
                },
                child: Text(strings.isZh ? '更改' : 'Change'),
              ),
              if (tempCacheDir.isNotEmpty)
                IconButton(
                  tooltip: strings.isZh ? '恢复默认' : 'Reset to default',
                  icon: const Icon(Icons.restore_rounded, size: 18),
                  onPressed: () => ref
                      .read(appSettingsProvider.notifier)
                      .setTempCacheDir(''),
                ),
              FilledButton.tonalIcon(
                onPressed: () => showGranularCacheManagerDialog(context, ref),
                icon: const Icon(Icons.cleaning_services_outlined, size: 16),
                label: Text(strings.isZh ? '清理缓存' : 'Manage Cache'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Opens a frosted granular Cache Manager dialog shared by Desktop, Mobile, and TV.
///
/// Allows inspecting live occupancy and selectively clearing:
/// - External-open & preview temp files
/// - SQLite directory listing cache (`dir_cache`)
/// - Image & cover thumbnail cache (RAM + disk `thumbnails/`)
/// - Remote archive & index cache (Rust `archive_cache`)
Future<void> showGranularCacheManagerDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) => _GranularCacheManagerDialog(parentRef: ref),
  );
}

class _GranularCacheManagerDialog extends StatefulWidget {
  const _GranularCacheManagerDialog({required this.parentRef});

  final WidgetRef parentRef;

  @override
  State<_GranularCacheManagerDialog> createState() =>
      _GranularCacheManagerDialogState();
}

class _GranularCacheManagerDialogState
    extends State<_GranularCacheManagerDialog> {
  bool _loading = true;
  bool _clearing = false;
  CacheDiskUsage _disk = const CacheDiskUsage();
  CacheStats _coreStats = const CacheStats(
    dirCacheEntries: 0,
    dirCacheBytes: 0,
    archiveCacheEntries: 0,
  );
  int _ramImages = 0;
  int _ramCovers = 0;

  bool _selExternal = true;
  bool _selDirCache = true;
  bool _selArtwork = true;
  bool _selArchive = true;

  @override
  void initState() {
    super.initState();
    _refreshStats();
  }

  Future<void> _refreshStats() async {
    setState(() => _loading = true);
    final customDir = widget.parentRef.read(appSettingsProvider).tempCacheDir;
    final repo = widget.parentRef.read(coreRepositoryProvider);
    CacheDiskUsage disk = const CacheDiskUsage();
    CacheStats stats = const CacheStats(
      dirCacheEntries: 0,
      dirCacheBytes: 0,
      archiveCacheEntries: 0,
    );
    try {
      disk = await NativeFileBridge.measureCacheDiskUsage(customDir);
    } catch (_) {}
    try {
      stats = await repo.getCacheStats();
    } catch (_) {}
    final imgCache = PaintingBinding.instance.imageCache;
    if (!mounted) return;
    setState(() {
      _disk = disk;
      _coreStats = stats;
      _ramImages = imgCache.currentSize;
      _ramCovers = folderCoverCacheCount;
      _loading = false;
    });
  }

  Future<void> _runClear({
    required bool clearExternal,
    required bool clearDir,
    required bool clearArtwork,
    required bool clearArchive,
  }) async {
    if (_clearing) return;
    setState(() => _clearing = true);
    final customDir = widget.parentRef.read(appSettingsProvider).tempCacheDir;
    final repo = widget.parentRef.read(coreRepositoryProvider);
    final strings = widget.parentRef.read(appStringsProvider);
    final clearedParts = <String>[];

    if (clearExternal) {
      final n = await NativeFileBridge.clearExternalOpenCache(customDir);
      clearedParts.add(strings.isZh ? '暂存文件 $n 项' : '$n staged files');
    }
    if (clearDir) {
      try {
        final n = await repo.clearDirCache();
        clearedParts.add(strings.isZh ? '目录缓存 $n 条' : '$n dir caches');
      } catch (_) {}
    }
    if (clearArtwork) {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      clearFolderCoverCache();
      await NativeFileBridge.clearThumbnailDiskCache(customDir);
      clearedParts.add(strings.isZh ? '图片/封面缓存' : 'artwork cache');
    }
    if (clearArchive) {
      try {
        final n = await repo.clearArchiveCache();
        clearedParts.add(strings.isZh ? '压缩包索引 $n 条' : '$n archive indexes');
      } catch (_) {}
    }

    await _refreshStats();
    if (!mounted) return;
    setState(() => _clearing = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          strings.isZh
              ? '已清理：${clearedParts.join(' · ')}'
              : 'Cleared: ${clearedParts.join(' · ')}',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = widget.parentRef.watch(appStringsProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final imgCacheBytes = PaintingBinding.instance.imageCache.currentSizeBytes;
    final hasAnySelected =
        _selExternal || _selDirCache || _selArtwork || _selArchive;

    return OrbisFrostedDialog(
      maxWidth: 520,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                ),
                child: Icon(
                  Icons.cleaning_services_outlined,
                  size: 19,
                  color: scheme.primary,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      strings.isZh ? '分类清理应用缓存' : 'Manage App Cache',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      strings.isZh ? '按类型选择要清理的缓存，不会删除站点、收藏、历史与传输任务' : 'Choose cache types to clear. Sites, favorites, history & transfers stay safe.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: strings.isZh ? '关闭' : 'Close',
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 28),
              child: Center(child: CircularProgressIndicator()),
            )
          else ...[
            _CacheCategoryCheckTile(
              icon: Icons.open_in_new_rounded,
              title: strings.isZh
                  ? '外部打开与预览暂存文件'
                  : 'External-Open & Preview Staging',
              subtitle: strings.isZh
                  ? '${_disk.externalFiles} 个文件 · ${formatFileSize(_disk.externalBytes)}'
                  : '${_disk.externalFiles} files · ${formatFileSize(_disk.externalBytes)}',
              value: _selExternal,
              onChanged: (v) => setState(() => _selExternal = v),
            ),
            const SizedBox(height: 6),
            _CacheCategoryCheckTile(
              icon: Icons.folder_copy_outlined,
              title: strings.isZh ? '目录列表缓存' : 'Directory Listing Cache',
              subtitle: strings.isZh
                  ? '${_coreStats.dirCacheEntries} 个已缓存目录 · ${formatFileSize(_coreStats.dirCacheBytes)}'
                  : '${_coreStats.dirCacheEntries} cached dirs · ${formatFileSize(_coreStats.dirCacheBytes)}',
              value: _selDirCache,
              onChanged: (v) => setState(() => _selDirCache = v),
            ),
            const SizedBox(height: 6),
            _CacheCategoryCheckTile(
              icon: Icons.image_outlined,
              title: strings.isZh
                  ? '图片与封面缩略图缓存'
                  : 'Image & Cover Thumbnail Cache',
              subtitle: strings.isZh
                  ? '内存 $_ramImages 张 (${formatFileSize(imgCacheBytes)}) · 封面索引 $_ramCovers 条 · 磁盘 ${formatFileSize(_disk.thumbnailBytes)}'
                  : 'RAM $_ramImages imgs (${formatFileSize(imgCacheBytes)}) · $_ramCovers covers · Disk ${formatFileSize(_disk.thumbnailBytes)}',
              value: _selArtwork,
              onChanged: (v) => setState(() => _selArtwork = v),
            ),
            const SizedBox(height: 6),
            _CacheCategoryCheckTile(
              icon: Icons.archive_outlined,
              title: strings.isZh ? '压缩包与预读索引缓存' : 'Archive & Index Cache',
              subtitle: strings.isZh
                  ? '${_coreStats.archiveCacheEntries} 个已解析压缩包目录索引'
                  : '${_coreStats.archiveCacheEntries} parsed archive central directories',
              value: _selArchive,
              onChanged: (v) => setState(() => _selArchive = v),
            ),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              TextButton(
                onPressed: _clearing
                    ? null
                    : () => _runClear(
                        clearExternal: true,
                        clearDir: true,
                        clearArtwork: true,
                        clearArchive: true,
                      ),
                child: Text(strings.isZh ? '全部清理' : 'Clear All'),
              ),
              const Spacer(),
              TextButton(
                onPressed: _clearing ? null : () => Navigator.of(context).pop(),
                child: Text(strings.cancel),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: (_clearing || _loading || !hasAnySelected)
                    ? null
                    : () => _runClear(
                        clearExternal: _selExternal,
                        clearDir: _selDirCache,
                        clearArtwork: _selArtwork,
                        clearArchive: _selArchive,
                      ),
                child: Text(
                  _clearing
                      ? (strings.isZh ? '清理中…' : 'Clearing…')
                      : (strings.isZh ? '清理所选' : 'Clear Selected'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _CacheCategoryCheckTile extends StatelessWidget {
  const _CacheCategoryCheckTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: AppTheme.panelSurface(context).withValues(alpha: 0.65),
      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        onTap: () => onChanged(!value),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            border: Border.all(
              color: value
                  ? scheme.primary.withValues(alpha: 0.35)
                  : AppTheme.hairline(context),
            ),
          ),
          child: Row(
            children: [
              Icon(icon, size: 18, color: scheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Checkbox(
                value: value,
                onChanged: (v) => onChanged(v ?? false),
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
