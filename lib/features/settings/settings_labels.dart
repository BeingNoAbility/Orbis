import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/shortcut_matcher.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/orbis_dialogs.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/l10n/app_localizations.dart';

/// Localized labels for customizable Desktop File Manager shortcuts.
Map<String, String> fileManagerShortcutLabels(AppLocalizations strings) =>
    <String, String>{
      'newTab': strings.newTab,
      'closeTab': strings.closeTab,
      'refresh': strings.refreshFolder,
      'focusSearch': strings.focusSearch,
      'goUp': strings.goToParentFolder,
      'newFolder': strings.newFolderButton,
      'copy': strings.copySelection,
      'cut': strings.cutSelection,
      'paste': strings.pasteHere,
      'rename': strings.rename,
      'delete': strings.deleteSelection,
      'selectAll': strings.selectAllInFolder,
      'undo': strings.shortcutUndo,
      'redo': strings.shortcutRedo,
      'toggleViewMode': strings.toggleListGridView,
      'toggleSplitView': strings.toggleSplitViewTooltip,
      'toggleTransfers': strings.toggleTransferQueue,
      'toggleInspector': strings.toggleInspectorPane,
    };

/// Localized labels for customizable Player shortcuts.
Map<String, String> playerShortcutLabels(AppLocalizations strings) =>
    <String, String>{
      'playPause': strings.playPause,
      'fullscreen': strings.toggleFullscreen,
      'seekBack': strings.seekBackward,
      'seekForward': strings.seekForward,
      'volumeUp': strings.volumeUp,
      'volumeDown': strings.volumeDown,
      'mute': strings.muteUnmute,
      'prevEpisode': strings.previousEpisodeShortcut,
      'nextEpisode': strings.nextEpisodeShortcut,
      'speedDown': strings.decreaseSpeed,
      'speedUp': strings.increaseSpeed,
      'speedReset': strings.resetSpeed10x,
      'cycleSubtitle': strings.cycleSubtitleTrack,
      'cycleFitMode': strings.cycleAspectRatio,
    };

/// Human-readable label for [PlayerVerticalSwipeAction].
String verticalSwipeActionLabel(
  PlayerVerticalSwipeAction action,
  AppLocalizations strings,
) => switch (action) {
  PlayerVerticalSwipeAction.brightness => strings.screenBrightness,
  PlayerVerticalSwipeAction.volume => strings.mediaVolume,
  PlayerVerticalSwipeAction.off => strings.disabled,
};

/// Prompts for a custom player seek step in seconds (`1..300`).
Future<void> promptCustomSeekSecondsDialog(
  BuildContext context,
  WidgetRef ref,
  AppLocalizations strings,
  int currentSeconds,
) async {
  final raw = await showOrbisTextDialog(
    context: context,
    strings: strings,
    title: strings.customSeekStepSeconds,
    label: strings.secondsRangeHint,
    initial: '$currentSeconds',
  );
  if (!context.mounted || raw == null) return;
  final parsed = int.tryParse(raw.trim());
  if (parsed == null || parsed <= 0) return;
  ref.read(appSettingsProvider.notifier).setPlayerSeekSeconds(parsed);
}

/// Human-readable label for [HwdecMode].
String hwdecModeLabel(HwdecMode mode, AppLocalizations strings) =>
    switch (mode) {
      HwdecMode.autoSafe => strings.hwdecAutoSafe,
      HwdecMode.autoCopy => strings.hwdecAutoCopy,
      HwdecMode.disabled => strings.hwdecDisabled,
    };

/// Concise Android Media3 label for [HwdecMode] (`autoSafe` / `disabled`).
String androidHwdecModeLabel(HwdecMode mode, AppLocalizations strings) =>
    mode == HwdecMode.disabled
    ? strings.media3HwdecSw
    : strings.media3HwdecAuto;

/// Concise Android Media3 label for [HdrToneMapping] (`auto` / `force`).
String androidHdrToneMappingLabel(
  HdrToneMapping mapping,
  AppLocalizations strings,
) => mapping == HdrToneMapping.auto
    ? strings.media3HdrAuto
    : strings.media3HdrForce;

/// Human-readable label for [VideoQualityProfile].
String videoQualityLabel(
  VideoQualityProfile profile,
  AppLocalizations strings,
) => switch (profile) {
  VideoQualityProfile.fast => strings.qualityFast,
  VideoQualityProfile.balanced => strings.qualityBalanced,
  VideoQualityProfile.high => strings.qualityHigh,
};

/// Human-readable label for [HdrToneMapping].
String hdrToneMappingLabel(HdrToneMapping mapping, AppLocalizations strings) =>
    switch (mapping) {
      HdrToneMapping.auto => strings.autoShort,
      HdrToneMapping.bt2446a => 'BT.2446a',
      HdrToneMapping.hable => 'Hable',
      HdrToneMapping.reinhard => 'Reinhard',
    };

/// Human-readable label for [PlayerEnginePreference].
String playerEngineLabel(
  PlayerEnginePreference pref,
  AppLocalizations strings,
) => switch (pref) {
  PlayerEnginePreference.auto => strings.autoShort,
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
  final captured = await showDialog<String>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.42),
    builder: (ctx) => _ShortcutCaptureDialog(
      actionLabel: actionLabel,
      prompt: prompt,
      cancelLabel: cancelLabel,
    ),
  );
  if (!context.mounted || captured == null || captured.isEmpty) return;
  final existing = ref.read(appSettingsProvider).shortcuts;
  final strings = ref.read(appLocalizationsProvider);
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
  if (conflict != null) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          strings.noteIsAlsoAssignedTo(
            captured,
            peerLabels[conflict.key] ?? conflict.key,
          ),
        ),
      ),
    );
  }
}

class _ShortcutCaptureDialog extends StatefulWidget {
  const _ShortcutCaptureDialog({
    required this.actionLabel,
    required this.prompt,
    required this.cancelLabel,
  });

  final String actionLabel;
  final String prompt;
  final String cancelLabel;

  @override
  State<_ShortcutCaptureDialog> createState() => _ShortcutCaptureDialogState();
}

class _ShortcutCaptureDialogState extends State<_ShortcutCaptureDialog> {
  final FocusNode _focusNode = FocusNode(debugLabel: 'shortcut-capture-dialog');

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return KeyboardListener(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: (event) {
        if (event is! KeyDownEvent) return;
        if (event.logicalKey == LogicalKeyboardKey.escape) {
          Navigator.of(context).pop();
          return;
        }
        final spec = ShortcutMatcher.formatKeyEvent(event);
        if (spec != null && spec.isNotEmpty) {
          Navigator.of(context).pop(spec);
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
                    widget.actionLabel,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                border: Border.all(
                  color: scheme.primary.withValues(alpha: 0.28),
                ),
              ),
              child: Text(
                widget.prompt,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium,
              ),
            ),
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(widget.cancelLabel),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
