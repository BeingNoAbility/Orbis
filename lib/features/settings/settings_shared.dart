import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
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
        AppTheme.frostedPanel(
          context,
          borderRadius: AppTheme.radiusLg,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppTheme.radiusLg),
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
    return AppTheme.frostedPanel(
      context,
      borderRadius: AppTheme.radiusLg,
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
    );
  }
}

/// Localized labels for customizable desktop keyboard shortcuts.
Map<String, String> shortcutLabels(AppStrings strings) => <String, String>{
  'playPause': strings.isZh ? '播放 / 暂停' : 'Play / Pause',
  'fullscreen': strings.isZh ? '切换全屏' : 'Toggle Fullscreen',
  'seekBack': strings.isZh ? '快退 10 秒' : 'Seek Back 10s',
  'seekForward': strings.isZh ? '快进 10 秒' : 'Seek Forward 10s',
  'volumeUp': strings.isZh ? '增大音量' : 'Volume Up',
  'volumeDown': strings.isZh ? '减小音量' : 'Volume Down',
  'newTab': strings.isZh ? '新建标签页' : 'New Tab',
  'closeTab': strings.isZh ? '关闭标签页' : 'Close Tab',
  'refresh': strings.isZh ? '刷新目录' : 'Refresh Folder',
  'focusSearch': strings.isZh ? '聚焦搜索框' : 'Focus Search',
};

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
    builder: (ctx) {
      return KeyboardListener(
        focusNode: focusNode,
        autofocus: true,
        onKeyEvent: (event) {
          if (event is! KeyDownEvent) return;
          final key = event.logicalKey;
          if (key == LogicalKeyboardKey.controlLeft ||
              key == LogicalKeyboardKey.controlRight ||
              key == LogicalKeyboardKey.shiftLeft ||
              key == LogicalKeyboardKey.shiftRight ||
              key == LogicalKeyboardKey.altLeft ||
              key == LogicalKeyboardKey.altRight ||
              key == LogicalKeyboardKey.metaLeft ||
              key == LogicalKeyboardKey.metaRight) {
            return;
          }
          final pressed = HardwareKeyboard.instance.logicalKeysPressed;
          final parts = <String>[
            if (pressed.contains(LogicalKeyboardKey.controlLeft) ||
                pressed.contains(LogicalKeyboardKey.controlRight))
              'Ctrl',
            if (pressed.contains(LogicalKeyboardKey.altLeft) ||
                pressed.contains(LogicalKeyboardKey.altRight))
              'Alt',
            if (pressed.contains(LogicalKeyboardKey.shiftLeft) ||
                pressed.contains(LogicalKeyboardKey.shiftRight))
              'Shift',
            key == LogicalKeyboardKey.space
                ? 'Space'
                : (key.keyLabel.isEmpty ? key.debugName ?? '' : key.keyLabel),
          ];
          final spec = parts.where((p) => p.isNotEmpty).join('+');
          if (spec.isNotEmpty) {
            Navigator.of(ctx).pop(spec);
          }
        },
        child: AlertDialog(
          title: Text(actionLabel),
          content: Text(prompt),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(cancelLabel),
            ),
          ],
        ),
      );
    },
  );
  focusNode.dispose();
  if (captured != null && captured.isNotEmpty) {
    ref.read(appSettingsProvider.notifier).setShortcut(actionId, captured);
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
