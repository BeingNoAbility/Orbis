import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/platform/shortcut_matcher.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/orbis_dialogs.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/features/preview/player_backend.dart';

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

/// Localized labels for all customizable desktop keyboard shortcuts.
Map<String, String> shortcutLabels(AppStrings strings) => <String, String>{
  ...fileManagerShortcutLabels(strings),
  ...playerShortcutLabels(strings),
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

/// Supported ICU4X natural sort locale options (`''` = system auto).
List<(String, String)> sortLocaleOptions(AppStrings strings) =>
    <(String, String)>[
      ('', strings.isZh ? '自动跟随系统' : 'Auto (System)'),
      ('zh-u-co-pinyin', strings.isZh ? '中文拼音' : 'Chinese (Pinyin)'),
      ('zh-u-co-stroke', strings.isZh ? '中文笔画' : 'Chinese (Stroke)'),
      ('en', 'English (US)'),
      ('ja', '日本語'),
      ('ko', '한국어'),
    ];

/// Human-readable label for an ICU4X sort locale tag (`null` or `''` = auto).
String sortLocaleLabel(String? tag, AppStrings strings) {
  final key = tag ?? '';
  for (final (id, label) in sortLocaleOptions(strings)) {
    if (id == key) return label;
  }
  return strings.isZh ? '自动跟随系统' : 'Auto (System)';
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

/// Native mobile bottom-sheet single-choice picker (eliminates cramped wrapping controls).
Future<T?> showOptionBottomSheet<T>({
  required BuildContext context,
  required String title,
  required List<(T, String, String?)> options,
  required T selected,
}) {
  return showModalBottomSheet<T>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) {
      final theme = Theme.of(ctx);
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: Text(
                  title,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const Divider(height: 1),
              for (final (value, label, subtitle) in options)
                ListTile(
                  title: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: subtitle == null
                      ? null
                      : Text(
                          subtitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                  trailing: value == selected
                      ? Icon(
                          Icons.check_rounded,
                          color: theme.colorScheme.primary,
                        )
                      : null,
                  onTap: () => Navigator.of(ctx).pop(value),
                ),
            ],
          ),
        ),
      );
    },
  );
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
                      fontSize: 14,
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
                        fontSize: 12,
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

/// Shared temp cache directory selector & cleaner (Desktop + Mobile).
class TempCacheDirSettingsTile extends ConsumerWidget {
  /// Creates the tile.
  const TempCacheDirSettingsTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(appSettingsProvider);
    final strings = ref.watch(appStringsProvider);
    final currentPath = NativeFileBridge.effectiveCacheDir(
      settings.tempCacheDir,
    ).path;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          leading: const Icon(Icons.folder_special_outlined),
          title: Text(
            strings.isZh ? '临时缓存目录' : 'Temp Cache Directory',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            strings.isZh
                ? '外部打开与复制到电脑剪贴板时暂存文件的目录：$currentPath'
                : 'Used for external open & OS clipboard copy: $currentPath',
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
                        ? '选择临时缓存目录'
                        : 'Choose Temp Cache Directory',
                  );
                  if (picked == null && context.mounted) {
                    final ctrl = TextEditingController(text: currentPath);
                    picked = await showDialog<String>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: Text(
                          strings.isZh
                              ? '设置临时缓存目录'
                              : 'Set Temp Cache Directory',
                        ),
                        content: TextField(
                          controller: ctrl,
                          autofocus: true,
                          decoration: InputDecoration(
                            labelText: strings.isZh
                                ? '本地目录路径'
                                : 'Local folder path',
                          ),
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.of(ctx).pop(),
                            child: Text(strings.cancel),
                          ),
                          FilledButton(
                            onPressed: () =>
                                Navigator.of(ctx).pop(ctrl.text.trim()),
                            child: Text(strings.ok),
                          ),
                        ],
                      ),
                    );
                    ctrl.dispose();
                  }
                  if (picked != null && picked.trim().isNotEmpty) {
                    ref
                        .read(appSettingsProvider.notifier)
                        .setTempCacheDir(picked);
                  }
                },
                child: Text(strings.isZh ? '更改' : 'Change'),
              ),
              if (settings.tempCacheDir.isNotEmpty)
                IconButton(
                  tooltip: strings.isZh ? '恢复默认' : 'Reset to default',
                  icon: const Icon(Icons.restore_rounded, size: 18),
                  onPressed: () => ref
                      .read(appSettingsProvider.notifier)
                      .setTempCacheDir(''),
                ),
              IconButton(
                tooltip: strings.isZh ? '清理临时缓存' : 'Clear temp cache',
                icon: const Icon(Icons.cleaning_services_outlined, size: 18),
                onPressed: () async {
                  final count = await NativeFileBridge.clearTempCache(
                    settings.tempCacheDir,
                  );
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          strings.isZh
                              ? '已清理 $count 个临时缓存文件'
                              : 'Cleared $count cached files',
                        ),
                      ),
                    );
                  }
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}
