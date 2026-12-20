import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/platform/shortcut_matcher.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/orbis_destination_picker_dialog.dart';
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
                maxLines: 2,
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

/// Localized labels for customizable Desktop File Manager shortcuts.
Map<String, String> fileManagerShortcutLabels(AppStrings strings) =>
    <String, String>{
      'newTab': strings.l10n.newTab,
      'closeTab': strings.l10n.closeTab,
      'refresh': strings.l10n.refreshFolder,
      'focusSearch': strings.l10n.focusSearch,
      'goUp': strings.l10n.goToParentFolder,
      'newFolder': strings.l10n.newFolder2,
      'copy': strings.l10n.copySelection,
      'cut': strings.l10n.cutSelection,
      'paste': strings.l10n.pasteHere,
      'rename': strings.l10n.rename,
      'delete': strings.l10n.deleteSelection,
      'selectAll': strings.l10n.selectAll2,
      'undo': strings.l10n.shortcutUndo,
      'redo': strings.l10n.shortcutRedo,
      'toggleViewMode': strings.l10n.toggleListGridView,
      'toggleSplitView': strings.l10n.toggleSplitView2,
      'toggleTransfers': strings.l10n.toggleTransferQueue,
      'toggleInspector': strings.l10n.toggleInspectorPane,
    };

/// Localized labels for customizable Player shortcuts.
Map<String, String> playerShortcutLabels(AppStrings strings) =>
    <String, String>{
      'playPause': strings.l10n.playPause,
      'fullscreen': strings.l10n.toggleFullscreen,
      'seekBack': strings.l10n.seekBackward,
      'seekForward': strings.l10n.seekForward,
      'volumeUp': strings.l10n.volumeUp,
      'volumeDown': strings.l10n.volumeDown,
      'mute': strings.l10n.muteUnmute,
      'prevEpisode': strings.l10n.previousEpisode2,
      'nextEpisode': strings.l10n.nextEpisode2,
      'speedDown': strings.l10n.decreaseSpeed,
      'speedUp': strings.l10n.increaseSpeed,
      'speedReset': strings.l10n.resetSpeed10x,
      'cycleSubtitle': strings.l10n.cycleSubtitleTrack,
      'cycleFitMode': strings.l10n.cycleAspectRatio,
    };

/// Human-readable label for [PlayerVerticalSwipeAction].
String verticalSwipeActionLabel(
  PlayerVerticalSwipeAction action,
  AppStrings strings,
) => switch (action) {
  PlayerVerticalSwipeAction.brightness => strings.l10n.screenBrightness,
  PlayerVerticalSwipeAction.volume => strings.l10n.mediaVolume,
  PlayerVerticalSwipeAction.off => strings.l10n.disabled,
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
    title: strings.l10n.customSeekStepSeconds,
    label: strings.l10n.seconds1300,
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

/// Concise Android Media3 label for [HwdecMode] (`autoSafe` / `disabled`).
String androidHwdecModeLabel(HwdecMode mode, AppStrings strings) =>
    mode == HwdecMode.disabled
    ? strings.l10n.media3HwdecSw
    : strings.l10n.media3HwdecAuto;

/// Concise Android Media3 label for [HdrToneMapping] (`auto` / `force`).
String androidHdrToneMappingLabel(HdrToneMapping mapping, AppStrings strings) =>
    mapping == HdrToneMapping.auto
    ? strings.l10n.media3HdrAuto
    : strings.l10n.media3HdrForce;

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
      HdrToneMapping.auto => strings.l10n.auto2,
      HdrToneMapping.bt2446a => 'BT.2446a',
      HdrToneMapping.hable => 'Hable',
      HdrToneMapping.reinhard => 'Reinhard',
    };

/// Human-readable label for [PlayerEnginePreference].
String playerEngineLabel(PlayerEnginePreference pref, AppStrings strings) =>
    switch (pref) {
      PlayerEnginePreference.auto => strings.l10n.auto2,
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
            strings.l10n.noteIsAlsoAssignedTo(
              captured,
              peerLabels[conflict.key] ?? conflict.key,
            ),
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
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final trailingMaxW = constraints.maxWidth < 460
            ? (constraints.maxWidth * 0.34).clamp(96.0, 138.0)
            : 160.0;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              expanded: _expanded,
              child: ListTile(
                leading: Icon(widget.icon, size: 22),
                title: Text(
                  widget.title,
                  maxLines: 2,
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
                      constraints: BoxConstraints(maxWidth: trailingMaxW),
                      child: Text(
                        widget.currentLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.end,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: _expanded
                              ? scheme.primary
                              : scheme.onSurfaceVariant,
                          fontWeight: _expanded
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    AnimatedRotation(
                      turns: _expanded ? 0.5 : 0.0,
                      duration: reduceMotion
                          ? Duration.zero
                          : const Duration(milliseconds: 160),
                      child: Icon(
                        Icons.expand_more_rounded,
                        size: 20,
                        color: _expanded
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                onTap: () => setState(() => _expanded = !_expanded),
              ),
            ),
            ClipRect(
              child: AnimatedSize(
                duration: reduceMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 180),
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
                          borderRadius: BorderRadius.circular(
                            AppTheme.radiusMd,
                          ),
                          border: Border.all(
                            color: scheme.outlineVariant.withValues(
                              alpha: 0.35,
                            ),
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
      },
    );
  }

  Widget _buildOptionRow(BuildContext context, (T, String, String?) opt) {
    final scheme = Theme.of(context).colorScheme;
    final active = opt.$1 == widget.selectedValue;
    return Semantics(
      button: true,
      selected: active,
      inMutuallyExclusiveGroup: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        onTap: () {
          widget.onSelected(opt.$1);
          setState(() => _expanded = false);
        },
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        opt.$2,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: active
                              ? FontWeight.w600
                              : FontWeight.w400,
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
        ),
      ),
    );
  }
}

/// Shared advanced video/audio/buffer tuning rows reused by Desktop and Mobile
/// Settings views so both shells stay behaviorally identical with minimal duplication.
///
/// When [isMedia3Only] is true (Android phones/tablets unified onto Media3 + NextLib),
/// `libmpv`-specific options (`videoQualityProfile`, `audioDownmixStereo`,
/// `audioNightMode`, `subtitleAssOverride`, `customMpvOptions`) are hidden so
/// every visible setting has a real effect.
List<Widget> buildCommonPlaybackTuningTiles({
  required BuildContext context,
  required WidgetRef ref,
  required AppStrings strings,
  required AppSettingsState settings,
  required AppSettingsNotifier settingsNotifier,
  bool showSubtitles = true,
  bool isMedia3Only = false,
  bool includeAudioPassthrough = false,
  bool includeAssOverride = false,
  bool includeCustomMpv = true,
  List<int> bufferChoices = const <int>[32, 128, 256],
}) {
  if (isMedia3Only) {
    final normalizedHdr = settings.hdrToneMapping == HdrToneMapping.auto
        ? HdrToneMapping.auto
        : HdrToneMapping.bt2446a;
    const media3Buffers = <int>[16, 32, 48];
    final effectiveBufferMb = media3Buffers.reduce(
      (a, b) =>
          (a - settings.playerBufferMb.clamp(16, 48)).abs() <=
              (b - settings.playerBufferMb.clamp(16, 48)).abs()
          ? a
          : b,
    );
    return <Widget>[
      InlineAccordionSelector<HdrToneMapping>(
        icon: Icons.hdr_on_outlined,
        title: strings.hdrToneMappingTitle,
        subtitle: showSubtitles ? strings.l10n.media3HdrSubtitle : null,
        currentLabel: androidHdrToneMappingLabel(normalizedHdr, strings),
        selectedValue: normalizedHdr,
        options: <(HdrToneMapping, String, String?)>[
          (HdrToneMapping.auto, strings.l10n.media3HdrAuto, null),
          (HdrToneMapping.bt2446a, strings.l10n.media3HdrForce, null),
        ],
        onSelected: settingsNotifier.setHdrToneMapping,
      ),
      const Divider(height: 1),
      InlineAccordionSelector<int>(
        icon: Icons.storage_outlined,
        title: strings.bufferSizeTitle,
        subtitle: showSubtitles ? strings.l10n.media3BufferSubtitle : null,
        currentLabel: '$effectiveBufferMb MB',
        selectedValue: effectiveBufferMb,
        options: media3Buffers
            .map((mb) => (mb, '$mb MB', null))
            .toList(growable: false),
        onSelected: settingsNotifier.setPlayerBufferMb,
      ),
    ];
  }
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

/// Shared configurable Default Download Directory & mode tile (Desktop + Mobile).
///
/// Renders as a clean single-row summary tile that expands inline on tap
/// (matching [InlineAccordionSelector]) to switch between "Ask every time" and
/// "Save to default directory", pick a custom folder, or reset to platform default.
class DefaultDownloadDirSettingsTile extends ConsumerStatefulWidget {
  /// Creates the tile.
  const DefaultDownloadDirSettingsTile({super.key});

  @override
  ConsumerState<DefaultDownloadDirSettingsTile> createState() =>
      _DefaultDownloadDirSettingsTileState();
}

class _DefaultDownloadDirSettingsTileState
    extends ConsumerState<DefaultDownloadDirSettingsTile> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(appSettingsProvider);
    final notifier = ref.read(appSettingsProvider.notifier);
    final strings = ref.watch(appStringsProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final platform = theme.platform;
    final isMobileOs =
        !kIsWeb &&
        (platform == TargetPlatform.android || platform == TargetPlatform.iOS);
    final effectiveMode = settings.effectiveDownloadMode(isMobile: isMobileOs);
    final localRoots = ref.watch(localRootsProvider);
    final hasAllFiles =
        ref.watch(allFilesPermissionProvider).value ?? !isMobileOs;

    final platformDefaultLabel = () {
      if (platform == TargetPlatform.android) {
        return hasAllFiles
            ? '$kAndroidInternalStorageRoot/Download/Orbis'
            : 'Android/data/.../Downloads';
      }
      for (final r in localRoots) {
        if (r.kind == 'downloads' && r.path.trim().isNotEmpty) {
          return BrowserEntryActions.localVirtualPathToOs(r.path.trim());
        }
      }
      return '~/Downloads';
    }();
    final configuredDir = BrowserEntryActions.localVirtualPathToOs(
      settings.defaultDownloadDir.trim(),
    );
    final displayDir = configuredDir.isNotEmpty
        ? configuredDir
        : strings.l10n.downloadDirPlatformDefault(platformDefaultLabel);

    Future<void> pickDownloadDir() async {
      if (isMobileOs) {
        final resolved = await BrowserEntryActions.resolveDownloadDirectory(
          ref,
          isAndroidOverride: platform == TargetPlatform.android,
        );
        if (!context.mounted) return;
        final choice = await showOrbisDestinationPickerDialog(
          context: context,
          ref: ref,
          currentServerId: kLocalServerId,
          currentPath: configuredDir.isNotEmpty
              ? BrowserEntryActions.localOsPathToVirtual(configuredDir)
              : BrowserEntryActions.localOsPathToVirtual(resolved.dirPath),
          isMove: false,
          localOnly: true,
          titleOverride: strings.l10n.chooseDefaultDownloadFolder,
          confirmLabelOverride: strings.l10n.useThisFolder,
        );
        if (choice == null || choice.dirPath.trim().isEmpty) return;
        notifier.setDownloadDestination(
          mode: settings.downloadDestinationMode == DownloadDestinationMode.auto
              ? DownloadDestinationMode.defaultDirectory
              : null,
          directory: BrowserEntryActions.localVirtualPathToOs(
            choice.dirPath.trim(),
          ),
        );
        return;
      }

      final outcome = await NativeFileBridge.pickDirectoryOutcome(
        title: strings.l10n.chooseDefaultDownloadFolder,
        initialDirectory: configuredDir.isNotEmpty ? configuredDir : null,
      );
      if (outcome.status == NativePickerStatus.cancelled) return;
      var picked = outcome.singlePath;
      if (outcome.status == NativePickerStatus.unavailable && context.mounted) {
        picked = await showOrbisTextDialog(
          context: context,
          strings: strings,
          title: strings.l10n.chooseDefaultDownloadFolder,
          label: strings.l10n.localFolderPath,
          initial: configuredDir.isNotEmpty
              ? configuredDir
              : platformDefaultLabel,
        );
      }
      if (picked != null && picked.trim().isNotEmpty) {
        notifier.setDownloadDestination(
          mode: settings.downloadDestinationMode == DownloadDestinationMode.auto
              ? DownloadDestinationMode.defaultDirectory
              : null,
          directory: picked.trim(),
        );
      }
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          leading: const Icon(Icons.download_for_offline_outlined),
          title: Text(
            strings.l10n.downloadDirectoryTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            effectiveMode == DownloadDestinationMode.askEveryTime
                ? strings.l10n.downloadDirectorySubtitleAsk
                : strings.l10n.downloadDirectorySubtitleAuto(displayDir),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: Icon(
            _expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
            size: 20,
            color: scheme.onSurfaceVariant,
          ),
          onTap: () => setState(() => _expanded = !_expanded),
        ),
        if (_expanded)
          LayoutBuilder(
            builder: (context, constraints) {
              final leftPad = (isMobileOs || constraints.maxWidth < 460)
                  ? 16.0
                  : 56.0;
              return Padding(
                padding: EdgeInsets.fromLTRB(leftPad, 0, 16, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    OrbisSegmentedPill<DownloadDestinationMode>(
                      expand: true,
                      selected: effectiveMode,
                      compact: !isMobileOs,
                      options: <OrbisSegmentOption<DownloadDestinationMode>>[
                        OrbisSegmentOption<DownloadDestinationMode>(
                          value: DownloadDestinationMode.askEveryTime,
                          label: strings.l10n.downloadModeAskEveryTime,
                        ),
                        OrbisSegmentOption<DownloadDestinationMode>(
                          value: DownloadDestinationMode.defaultDirectory,
                          label: strings.l10n.downloadModeDirectSave,
                        ),
                      ],
                      onChanged: notifier.setDownloadDestinationMode,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      displayDir,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        OutlinedButton.icon(
                          onPressed: () => unawaited(pickDownloadDir()),
                          icon: const Icon(Icons.folder_open_rounded, size: 16),
                          label: Text(strings.l10n.downloadDirChange),
                        ),
                        if (configuredDir.isNotEmpty)
                          TextButton.icon(
                            onPressed: () => notifier.setDefaultDownloadDir(''),
                            icon: const Icon(Icons.restore_rounded, size: 16),
                            label: Text(strings.l10n.downloadDirResetDefault),
                          ),
                      ],
                    ),
                  ],
                ),
              );
            },
          ),
      ],
    );
  }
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
    final platform = Theme.of(context).platform;
    final isMobileOs =
        !kIsWeb &&
        (platform == TargetPlatform.android || platform == TargetPlatform.iOS);

    Future<void> pickCacheDir() async {
      final outcome = await NativeFileBridge.pickDirectoryOutcome(
        title: strings.l10n.chooseAppCacheDirectory,
        initialDirectory: currentPath,
      );
      if (outcome.status == NativePickerStatus.cancelled) return;
      var picked = outcome.singlePath;
      if (outcome.status == NativePickerStatus.unavailable && context.mounted) {
        picked = await showOrbisTextDialog(
          context: context,
          strings: strings,
          title: strings.l10n.setAppCacheDirectory,
          label: strings.l10n.localFolderPath,
          initial: currentPath,
        );
      }
      if (picked != null && picked.trim().isNotEmpty) {
        ref.read(appSettingsProvider.notifier).setTempCacheDir(picked);
      }
    }

    List<Widget> buildActionButtons() => <Widget>[
      if (!isMobileOs) ...[
        TextButton(onPressed: pickCacheDir, child: Text(strings.l10n.change)),
        if (tempCacheDir.isNotEmpty)
          IconButton(
            tooltip: strings.l10n.resetToDefault,
            icon: const Icon(Icons.restore_rounded, size: 18),
            onPressed: () =>
                ref.read(appSettingsProvider.notifier).setTempCacheDir(''),
          ),
      ],
      FilledButton.tonalIcon(
        onPressed: () => showGranularCacheManagerDialog(context, ref),
        icon: const Icon(Icons.cleaning_services_outlined, size: 16),
        label: Text(strings.l10n.manageCache),
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 520;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              leading: const Icon(Icons.folder_special_outlined),
              title: Text(
                isMobileOs
                    ? strings.l10n.appCacheTitle
                    : strings.l10n.appCacheDirectory,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                isMobileOs
                    ? strings.l10n.appCacheMobileSubtitle
                    : strings.l10n.unifiedCacheForExternalApp(currentPath),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: isCompact
                  ? null
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: buildActionButtons(),
                    ),
            ),
            if (isCompact)
              Padding(
                padding: const EdgeInsets.fromLTRB(56, 0, 16, 12),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: buildActionButtons(),
                ),
              ),
          ],
        );
      },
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
  BuildContext context, [
  WidgetRef? ref,
]) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) => const _GranularCacheManagerDialog(),
  );
}

class _GranularCacheManagerDialog extends ConsumerStatefulWidget {
  const _GranularCacheManagerDialog();

  @override
  ConsumerState<_GranularCacheManagerDialog> createState() =>
      _GranularCacheManagerDialogState();
}

class _GranularCacheManagerDialogState
    extends ConsumerState<_GranularCacheManagerDialog> {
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

  // Deterministic 10-foot TV focus graph (rows 0..3 + footer buttons).
  late final List<FocusNode> _tvRowNodes = List<FocusNode>.generate(
    4,
    (i) => FocusNode(debugLabel: 'tv-cache-row-$i'),
    growable: false,
  );
  final FocusNode _tvClearAllNode = FocusNode(debugLabel: 'tv-cache-clear-all');
  final FocusNode _tvCancelNode = FocusNode(debugLabel: 'tv-cache-cancel');
  final FocusNode _tvClearSelNode = FocusNode(debugLabel: 'tv-cache-clear-sel');
  bool _tvInitialFocused = false;

  @override
  void initState() {
    super.initState();
    _refreshStats();
  }

  @override
  void dispose() {
    for (final n in _tvRowNodes) {
      n.dispose();
    }
    _tvClearAllNode.dispose();
    _tvCancelNode.dispose();
    _tvClearSelNode.dispose();
    super.dispose();
  }

  Future<void> _refreshStats() async {
    setState(() => _loading = true);
    final customDir = ref.read(appSettingsProvider).tempCacheDir;
    final repo = ref.read(coreRepositoryProvider);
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
    if (!_tvInitialFocused) {
      _tvInitialFocused = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _tvRowNodes.first.context != null) {
          TvLinearFocusHelper.focusAndReveal(_tvRowNodes.first);
        }
      });
    }
  }

  Future<void> _runClear({
    required bool clearExternal,
    required bool clearDir,
    required bool clearArtwork,
    required bool clearArchive,
  }) async {
    if (_clearing) return;
    setState(() => _clearing = true);
    final customDir = ref.read(appSettingsProvider).tempCacheDir;
    final repo = ref.read(coreRepositoryProvider);
    final strings = ref.read(appStringsProvider);
    final clearedParts = <String>[];

    if (clearExternal) {
      final n = await NativeFileBridge.clearExternalOpenCache(customDir);
      clearedParts.add(strings.l10n.stagedFiles(n));
    }
    if (clearDir) {
      try {
        final n = await repo.clearDirCache();
        clearedParts.add(strings.l10n.dirCaches(n));
      } catch (_) {}
    }
    if (clearArtwork) {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      ref.read(artworkCacheEpochProvider.notifier).invalidate();
      await NativeFileBridge.clearThumbnailDiskCache(customDir);
      clearedParts.add(strings.l10n.artworkCache);
    }
    if (clearArchive) {
      try {
        final n = await repo.clearArchiveCache();
        clearedParts.add(strings.l10n.archiveIndexes(n));
      } catch (_) {}
    }

    await _refreshStats();
    if (!mounted) return;
    setState(() => _clearing = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(strings.l10n.cleared(clearedParts.join(' · ')))),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    final isTv =
        const bool.fromEnvironment('ORBIS_FORCE_TV') ||
        ref.watch(nativeAndroidTvProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final imgCacheBytes = PaintingBinding.instance.imageCache.currentSizeBytes;
    final hasAnySelected =
        _selExternal || _selDirCache || _selArtwork || _selArchive;

    if (isTv) {
      return _buildTvDialog(
        context,
        strings: strings,
        imgCacheBytes: imgCacheBytes,
        hasAnySelected: hasAnySelected,
      );
    }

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
                      strings.l10n.manageAppCache,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      strings.l10n.chooseCacheTypesToClear,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: strings.l10n.close,
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Flexible(
            child: _loading
                ? const Padding(
                    padding: EdgeInsets.symmetric(vertical: 28),
                    child: Center(child: CircularProgressIndicator()),
                  )
                : SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _CacheCategoryCheckTile(
                          icon: Icons.open_in_new_rounded,
                          title: strings.l10n.externalOpenPreviewStaging,
                          subtitle: strings.l10n.files3(
                            _disk.externalFiles,
                            formatFileSize(_disk.externalBytes),
                          ),
                          value: _selExternal,
                          onChanged: (v) => setState(() => _selExternal = v),
                        ),
                        const SizedBox(height: 6),
                        _CacheCategoryCheckTile(
                          icon: Icons.folder_copy_outlined,
                          title: strings.l10n.directoryListingCache,
                          subtitle: strings.l10n.cachedDirs(
                            _coreStats.dirCacheEntries,
                            formatFileSize(_coreStats.dirCacheBytes),
                          ),
                          value: _selDirCache,
                          onChanged: (v) => setState(() => _selDirCache = v),
                        ),
                        const SizedBox(height: 6),
                        _CacheCategoryCheckTile(
                          icon: Icons.image_outlined,
                          title: strings.l10n.imageCoverThumbnailCache,
                          subtitle: strings.l10n.ramImgsCoversDisk(
                            _ramImages,
                            formatFileSize(imgCacheBytes),
                            _ramCovers,
                            formatFileSize(_disk.thumbnailBytes),
                          ),
                          value: _selArtwork,
                          onChanged: (v) => setState(() => _selArtwork = v),
                        ),
                        const SizedBox(height: 6),
                        _CacheCategoryCheckTile(
                          icon: Icons.archive_outlined,
                          title: strings.l10n.archiveIndexCache,
                          subtitle: strings.l10n
                              .parsedArchiveCentralDirectories(
                                _coreStats.archiveCacheEntries,
                              ),
                          value: _selArchive,
                          onChanged: (v) => setState(() => _selArchive = v),
                        ),
                      ],
                    ),
                  ),
          ),
          const SizedBox(height: 16),
          Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              TextButton(
                onPressed: (_clearing || _loading)
                    ? null
                    : () => _runClear(
                        clearExternal: true,
                        clearDir: true,
                        clearArtwork: true,
                        clearArchive: true,
                      ),
                child: Text(strings.l10n.clearAll),
              ),
              TextButton(
                onPressed: _clearing ? null : () => Navigator.of(context).pop(),
                child: Text(strings.cancel),
              ),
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
                      ? (strings.l10n.clearing)
                      : (strings.l10n.clearSelected),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTvDialog(
    BuildContext context, {
    required AppStrings strings,
    required int imgCacheBytes,
    required bool hasAnySelected,
  }) {
    final rows = <(IconData, String, String, bool, VoidCallback)>[
      (
        Icons.open_in_new_rounded,
        strings.l10n.externalOpenPreviewStaging,
        strings.l10n.files3(
          _disk.externalFiles,
          formatFileSize(_disk.externalBytes),
        ),
        _selExternal,
        () => setState(() => _selExternal = !_selExternal),
      ),
      (
        Icons.folder_copy_outlined,
        strings.l10n.directoryListingCache,
        strings.l10n.cachedDirs(
          _coreStats.dirCacheEntries,
          formatFileSize(_coreStats.dirCacheBytes),
        ),
        _selDirCache,
        () => setState(() => _selDirCache = !_selDirCache),
      ),
      (
        Icons.image_outlined,
        strings.l10n.imageCoverThumbnailCache,
        strings.l10n.ramImgsCoversDisk(
          _ramImages,
          formatFileSize(imgCacheBytes),
          _ramCovers,
          formatFileSize(_disk.thumbnailBytes),
        ),
        _selArtwork,
        () => setState(() => _selArtwork = !_selArtwork),
      ),
      (
        Icons.archive_outlined,
        strings.l10n.archiveIndexCache,
        strings.l10n.parsedArchiveCentralDirectories(
          _coreStats.archiveCacheEntries,
        ),
        _selArchive,
        () => setState(() => _selArchive = !_selArchive),
      ),
    ];
    final canClearSelected = !_clearing && !_loading && hasAnySelected;
    final footerNodes = <FocusNode>[
      if (!_clearing && !_loading) _tvClearAllNode,
      if (!_clearing) _tvCancelNode,
      if (canClearSelected) _tvClearSelNode,
    ];

    void focusFooter(int preferredIndex) {
      if (footerNodes.isEmpty) return;
      final idx = preferredIndex.clamp(0, footerNodes.length - 1);
      TvLinearFocusHelper.focusAndReveal(footerNodes[idx]);
    }

    return Theme(
      data: AppTheme.dark(),
      child: Dialog(
        backgroundColor: const Color(0xFF141B29),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.16)),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620, maxHeight: 500),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: AppTheme.focusRing.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.cleaning_services_outlined,
                        size: 20,
                        color: AppTheme.focusRing,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            strings.l10n.manageAppCache,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 19,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            strings.l10n.chooseCacheTypesToClear,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Color(0xFFCBD5E1),
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Flexible(
                  child: _loading
                      ? const Padding(
                          padding: EdgeInsets.symmetric(vertical: 32),
                          child: Center(child: CircularProgressIndicator()),
                        )
                      : SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (var i = 0; i < rows.length; i++) ...[
                                if (i > 0) const SizedBox(height: 8),
                                TvFocusableSurface(
                                  focusNode: _tvRowNodes[i],
                                  autofocus: i == 0,
                                  checked: rows[i].$4,
                                  borderRadius: 14,
                                  borderWidth: 2.2,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 11,
                                  ),
                                  backgroundColor: const Color(0xFF0B1220),
                                  focusedBackgroundColor: const Color(
                                    0xFF1A2B49,
                                  ),
                                  borderColor: rows[i].$4
                                      ? AppTheme.focusRing.withValues(
                                          alpha: 0.35,
                                        )
                                      : Colors.white.withValues(alpha: 0.14),
                                  focusedBorderColor: Colors.white,
                                  focusedGlow: true,
                                  clampLeft: true,
                                  clampRight: true,
                                  clampUp: i == 0,
                                  onMoveUp: i > 0
                                      ? () =>
                                            TvLinearFocusHelper.focusAndReveal(
                                              _tvRowNodes[i - 1],
                                            )
                                      : null,
                                  onMoveDown: () {
                                    if (i < rows.length - 1) {
                                      TvLinearFocusHelper.focusAndReveal(
                                        _tvRowNodes[i + 1],
                                      );
                                    } else {
                                      focusFooter(footerNodes.length - 1);
                                    }
                                  },
                                  onPressed: rows[i].$5,
                                  builder: (context, focused) => Row(
                                    children: [
                                      Icon(
                                        rows[i].$1,
                                        size: 20,
                                        color: focused
                                            ? Colors.white
                                            : AppTheme.focusRing,
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              rows[i].$2,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontSize: 15,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              rows[i].$3,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: focused
                                                    ? Colors.white70
                                                    : const Color(0xFF94A3B8),
                                                fontSize: 12.5,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Icon(
                                        rows[i].$4
                                            ? Icons.check_box_rounded
                                            : Icons
                                                  .check_box_outline_blank_rounded,
                                        size: 24,
                                        color: rows[i].$4
                                            ? AppTheme.focusRing
                                            : Colors.white38,
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                ),
                const SizedBox(height: 14),
                Divider(height: 1, color: Colors.white.withValues(alpha: 0.10)),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Flexible(
                      child: TvFocusableSurface(
                        focusNode: _tvClearAllNode,
                        enabled: !_clearing && !_loading,
                        height: 44,
                        borderRadius: 12,
                        borderWidth: 2.2,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        backgroundColor: const Color(0xFF7F1D1D)
                            .withValues(alpha: 0.35),
                        focusedBackgroundColor: const Color(0xFFDC2626),
                        borderColor: const Color(0xFFF87171)
                            .withValues(alpha: 0.45),
                        focusedBorderColor: Colors.white,
                        onDirectionalKey: (e) =>
                            TvLinearFocusHelper.handleRowKey(
                              e,
                              current: _tvClearAllNode,
                              nodes: footerNodes,
                              onMoveUp: () =>
                                  TvLinearFocusHelper.focusAndReveal(
                                    _tvRowNodes.last,
                                  ),
                              clampHorizontal: true,
                              clampUp: true,
                              clampDown: true,
                            ),
                        onPressed: (_clearing || _loading)
                            ? null
                            : () => _runClear(
                                clearExternal: true,
                                clearDir: true,
                                clearArtwork: true,
                                clearArchive: true,
                              ),
                        builder: (context, focused) => Center(
                          widthFactor: 1.0,
                          child: Text(
                            strings.l10n.clearAll,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: focused
                                  ? Colors.white
                                  : const Color(0xFFFCA5A5),
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 2,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Flexible(
                            child: TvFocusableSurface(
                              focusNode: _tvCancelNode,
                              enabled: !_clearing,
                              height: 44,
                              borderRadius: 12,
                              borderWidth: 2.2,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                              ),
                              backgroundColor: Colors.white.withValues(
                                alpha: 0.08,
                              ),
                              focusedBackgroundColor: AppTheme.focusRing
                                  .withValues(alpha: 0.28),
                              borderColor: Colors.white.withValues(alpha: 0.16),
                              focusedBorderColor: Colors.white,
                              onDirectionalKey: (e) =>
                                  TvLinearFocusHelper.handleRowKey(
                                    e,
                                    current: _tvCancelNode,
                                    nodes: footerNodes,
                                    onMoveUp: () =>
                                        TvLinearFocusHelper.focusAndReveal(
                                          _tvRowNodes.last,
                                        ),
                                    clampHorizontal: true,
                                    clampUp: true,
                                    clampDown: true,
                                  ),
                              onPressed: _clearing
                                  ? null
                                  : () => Navigator.of(context).pop(),
                              builder: (context, focused) => Center(
                                widthFactor: 1.0,
                                child: Text(
                                  strings.cancel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Flexible(
                            flex: 2,
                            child: TvFocusableSurface(
                              focusNode: _tvClearSelNode,
                              enabled: canClearSelected,
                              height: 44,
                              borderRadius: 12,
                              borderWidth: 2.2,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 18,
                              ),
                              backgroundColor: AppTheme.focusRing.withValues(
                                alpha: 0.22,
                              ),
                              focusedBackgroundColor: AppTheme.focusRing,
                              borderColor: AppTheme.focusRing.withValues(
                                alpha: 0.55,
                              ),
                              focusedBorderColor: Colors.white,
                              onDirectionalKey: (e) =>
                                  TvLinearFocusHelper.handleRowKey(
                                    e,
                                    current: _tvClearSelNode,
                                    nodes: footerNodes,
                                    onMoveUp: () =>
                                        TvLinearFocusHelper.focusAndReveal(
                                          _tvRowNodes.last,
                                        ),
                                    clampHorizontal: true,
                                    clampUp: true,
                                    clampDown: true,
                                  ),
                              onPressed: canClearSelected
                                  ? () => _runClear(
                                      clearExternal: _selExternal,
                                      clearDir: _selDirCache,
                                      clearArtwork: _selArtwork,
                                      clearArchive: _selArchive,
                                    )
                                  : null,
                              builder: (context, focused) => Center(
                                widthFactor: 1.0,
                                child: Text(
                                  _clearing
                                      ? strings.l10n.clearing
                                      : strings.l10n.clearSelected,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: !canClearSelected
                                        ? Colors.white38
                                        : focused
                                        ? const Color(0xFF07111F)
                                        : Colors.white,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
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
    return MergeSemantics(
      child: Semantics(
        checked: value,
        button: true,
        child: Material(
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
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  ExcludeFocus(
                    child: ExcludeSemantics(
                      child: Checkbox(
                        value: value,
                        onChanged: (v) => onChanged(v ?? false),
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Android-only settings tiles for choosing a persistent default external video
/// and audio player (or reverting to "Ask every time" system chooser).
class AndroidExternalPlayersSettingsTiles extends ConsumerWidget {
  /// Creates the video & audio external player tiles.
  const AndroidExternalPlayersSettingsTiles({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(appSettingsProvider);
    final strings = ref.watch(appStringsProvider);
    final videoPref = settings.androidExternalVideoPlayer;
    final audioPref = settings.androidExternalAudioPlayer;
    final videoSubtitle = videoPref != null
        ? videoPref.label
        : strings.l10n.externalPlayerAskEveryTime;
    final audioSubtitle = audioPref != null
        ? audioPref.label
        : strings.l10n.externalPlayerAskEveryTime;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          leading: const Icon(Icons.smart_display_outlined),
          title: Text(
            strings.l10n.defaultExternalVideoPlayer,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            videoSubtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: const Icon(Icons.chevron_right_rounded, size: 20),
          onTap: () => unawaited(
            showAndroidExternalPlayerPickerDialog(context, ref, isAudio: false),
          ),
        ),
        const Divider(height: 1),
        ListTile(
          leading: const Icon(Icons.music_note_outlined),
          title: Text(
            strings.l10n.defaultExternalAudioPlayer,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            audioSubtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: const Icon(Icons.chevron_right_rounded, size: 20),
          onTap: () => unawaited(
            showAndroidExternalPlayerPickerDialog(context, ref, isAudio: true),
          ),
        ),
      ],
    );
  }
}

/// Opens a picker dialog listing installed compatible Android external video or
/// audio players alongside "Ask every time (System chooser)".
///
/// Automatically renders a 10-foot D-pad modal when on Android TV (or when
/// [isTvOverride] is `true`), and a frosted dialog on Android phones/tablets.
Future<void> showAndroidExternalPlayerPickerDialog(
  BuildContext context,
  WidgetRef ref, {
  required bool isAudio,
  bool? isTvOverride,
}) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) => _AndroidExternalPlayerPickerDialog(
      isAudio: isAudio,
      isTvOverride: isTvOverride,
    ),
  );
}

class _AndroidExternalPlayerPickerDialog extends ConsumerStatefulWidget {
  const _AndroidExternalPlayerPickerDialog({
    required this.isAudio,
    this.isTvOverride,
  });

  final bool isAudio;
  final bool? isTvOverride;

  @override
  ConsumerState<_AndroidExternalPlayerPickerDialog> createState() =>
      _AndroidExternalPlayerPickerDialogState();
}

class _AndroidExternalPlayerPickerDialogState
    extends ConsumerState<_AndroidExternalPlayerPickerDialog> {
  bool _loading = true;
  List<ExternalPlayerPreference> _players = const <ExternalPlayerPreference>[];
  final List<FocusNode> _tvOptionNodes = <FocusNode>[];
  final FocusNode _tvCancelNode = FocusNode(debugLabel: 'tv-ext-player-cancel');
  bool _tvInitialFocused = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadPlayers());
  }

  @override
  void dispose() {
    for (final n in _tvOptionNodes) {
      n.dispose();
    }
    _tvCancelNode.dispose();
    super.dispose();
  }

  void _syncTvOptionNodes(int count) {
    while (_tvOptionNodes.length < count) {
      _tvOptionNodes.add(
        FocusNode(debugLabel: 'tv-ext-player-opt-${_tvOptionNodes.length}'),
      );
    }
    while (_tvOptionNodes.length > count) {
      _tvOptionNodes.removeLast().dispose();
    }
  }

  Future<void> _loadPlayers() async {
    List<ExternalPlayerPreference> found = const <ExternalPlayerPreference>[];
    try {
      found = await NativeFileBridge.listAndroidExternalPlayers(
        isAudio: widget.isAudio,
      );
    } catch (_) {
      found = const <ExternalPlayerPreference>[];
    }
    if (!mounted) return;
    setState(() {
      _players = found;
      _loading = false;
    });
    _focusInitialTvOption();
  }

  void _focusInitialTvOption() {
    if (_tvInitialFocused) return;
    _tvInitialFocused = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _tvOptionNodes.isEmpty) return;
      final current = _currentPreference();
      final options = _resolvedOptions(current);
      var targetIdx = 0;
      if (current != null) {
        final idx = options.indexWhere(
          (p) => p != null && p.packageName == current.packageName,
        );
        if (idx >= 0) targetIdx = idx;
      }
      final safe = targetIdx.clamp(0, _tvOptionNodes.length - 1);
      if (_tvOptionNodes[safe].context != null) {
        TvLinearFocusHelper.focusAndReveal(_tvOptionNodes[safe]);
      }
    });
  }

  ExternalPlayerPreference? _currentPreference() {
    final settings = ref.read(appSettingsProvider);
    return widget.isAudio
        ? settings.androidExternalAudioPlayer
        : settings.androidExternalVideoPlayer;
  }

  /// Option index 0 is always `null` ("Ask every time"), followed by detected
  /// installed players (plus any currently saved preference not in the query
  /// result so the user can always see and clear it).
  List<ExternalPlayerPreference?> _resolvedOptions(
    ExternalPlayerPreference? current,
  ) {
    final items = <ExternalPlayerPreference?>[null, ..._players];
    if (current != null &&
        !_players.any((p) => p.packageName == current.packageName)) {
      items.add(current);
    }
    return items;
  }

  void _selectOption(ExternalPlayerPreference? choice) {
    final notifier = ref.read(appSettingsProvider.notifier);
    if (choice == null) {
      notifier.clearAndroidExternalPlayer(isAudio: widget.isAudio);
    } else {
      notifier.setAndroidExternalPlayer(isAudio: widget.isAudio, pref: choice);
    }
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    final settings = ref.watch(appSettingsProvider);
    final current = widget.isAudio
        ? settings.androidExternalAudioPlayer
        : settings.androidExternalVideoPlayer;
    final isTv =
        widget.isTvOverride ??
        (const bool.fromEnvironment('ORBIS_FORCE_TV') ||
            ref.watch(nativeAndroidTvProvider));
    final title = widget.isAudio
        ? strings.l10n.externalPlayerChooseAudio
        : strings.l10n.externalPlayerChooseVideo;
    final headerIcon = widget.isAudio
        ? Icons.music_note_rounded
        : Icons.smart_display_rounded;
    final options = _resolvedOptions(current);

    if (isTv) {
      return _buildTvDialog(
        context,
        strings: strings,
        title: title,
        headerIcon: headerIcon,
        current: current,
        options: options,
      );
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return OrbisFrostedDialog(
      maxWidth: 480,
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
                child: Icon(headerIcon, size: 19, color: scheme.primary),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      strings.l10n.externalPlayerDetectedApps,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: strings.l10n.close,
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Flexible(
            child: _loading
                ? const Padding(
                    padding: EdgeInsets.symmetric(vertical: 28),
                    child: Center(child: CircularProgressIndicator()),
                  )
                : SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 0; i < options.length; i++) ...[
                          if (i > 0) const SizedBox(height: 6),
                          _ExternalPlayerOptionTile(
                            icon: options[i] == null
                                ? Icons.apps_outlined
                                : (widget.isAudio
                                      ? Icons.audiotrack_rounded
                                      : Icons.play_circle_outline_rounded),
                            title: options[i] == null
                                ? strings.l10n.externalPlayerAskEveryTime
                                : options[i]!.label,
                            subtitle: options[i]?.packageName,
                            selected: options[i] == null
                                ? current == null
                                : current?.packageName ==
                                      options[i]!.packageName,
                            onTap: () => _selectOption(options[i]),
                          ),
                        ],
                        if (_players.isEmpty) ...[
                          const SizedBox(height: 10),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Text(
                              strings.l10n.externalPlayerNoAppsFound,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
          ),
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(strings.cancel),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTvDialog(
    BuildContext context, {
    required AppStrings strings,
    required String title,
    required IconData headerIcon,
    required ExternalPlayerPreference? current,
    required List<ExternalPlayerPreference?> options,
  }) {
    _syncTvOptionNodes(options.length);
    return Theme(
      data: AppTheme.dark(),
      child: Dialog(
        backgroundColor: const Color(0xFF141B29),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.16)),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600, maxHeight: 490),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: AppTheme.focusRing.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        headerIcon,
                        size: 20,
                        color: AppTheme.focusRing,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 19,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            strings.l10n.externalPlayerDetectedApps,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Color(0xFFCBD5E1),
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Flexible(
                  child: _loading
                      ? const Padding(
                          padding: EdgeInsets.symmetric(vertical: 32),
                          child: Center(child: CircularProgressIndicator()),
                        )
                      : SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (var i = 0; i < options.length; i++) ...[
                                if (i > 0) const SizedBox(height: 8),
                                _buildTvOptionRow(
                                  index: i,
                                  option: options[i],
                                  selected: options[i] == null
                                      ? current == null
                                      : current?.packageName ==
                                            options[i]!.packageName,
                                  totalCount: options.length,
                                  strings: strings,
                                ),
                              ],
                              if (_players.isEmpty) ...[
                                const SizedBox(height: 10),
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                  ),
                                  child: Text(
                                    strings.l10n.externalPlayerNoAppsFound,
                                    style: const TextStyle(
                                      color: Color(0xFF94A3B8),
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                ),
                const SizedBox(height: 14),
                Divider(height: 1, color: Colors.white.withValues(alpha: 0.10)),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerRight,
                  child: TvFocusableSurface(
                    focusNode: _tvCancelNode,
                    height: 44,
                    borderRadius: 12,
                    borderWidth: 2.2,
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    backgroundColor: Colors.white.withValues(alpha: 0.08),
                    focusedBackgroundColor: AppTheme.focusRing.withValues(
                      alpha: 0.28,
                    ),
                    borderColor: Colors.white.withValues(alpha: 0.16),
                    focusedBorderColor: Colors.white,
                    clampLeft: true,
                    clampRight: true,
                    clampDown: true,
                    onMoveUp: () {
                      if (!_loading &&
                          _tvOptionNodes.isNotEmpty &&
                          _tvOptionNodes.last.context != null) {
                        TvLinearFocusHelper.focusAndReveal(_tvOptionNodes.last);
                      }
                    },
                    onPressed: () => Navigator.of(context).pop(),
                    builder: (context, focused) => Center(
                      widthFactor: 1.0,
                      child: Text(
                        strings.cancel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTvOptionRow({
    required int index,
    required ExternalPlayerPreference? option,
    required bool selected,
    required int totalCount,
    required AppStrings strings,
  }) {
    final label = option == null
        ? strings.l10n.externalPlayerAskEveryTime
        : option.label;
    final sub = option?.packageName;
    final icon = option == null
        ? Icons.apps_outlined
        : (widget.isAudio
              ? Icons.audiotrack_rounded
              : Icons.play_circle_outline_rounded);

    return TvFocusableSurface(
      focusNode: _tvOptionNodes[index],
      autofocus: index == 0,
      selected: selected,
      checked: selected,
      borderRadius: 14,
      borderWidth: 2.2,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      backgroundColor: const Color(0xFF0B1220),
      focusedBackgroundColor: const Color(0xFF1A2B49),
      borderColor: selected
          ? AppTheme.focusRing.withValues(alpha: 0.45)
          : Colors.white.withValues(alpha: 0.14),
      focusedBorderColor: Colors.white,
      focusedGlow: true,
      clampLeft: true,
      clampRight: true,
      clampUp: index == 0,
      onMoveUp: index > 0
          ? () => TvLinearFocusHelper.focusAndReveal(_tvOptionNodes[index - 1])
          : null,
      onMoveDown: () {
        if (index < totalCount - 1) {
          TvLinearFocusHelper.focusAndReveal(_tvOptionNodes[index + 1]);
        } else {
          TvLinearFocusHelper.focusAndReveal(_tvCancelNode);
        }
      },
      onPressed: () => _selectOption(option),
      builder: (context, focused) => Row(
        children: [
          Icon(
            icon,
            size: 20,
            color: focused ? Colors.white : AppTheme.focusRing,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (sub != null && sub.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: focused ? Colors.white70 : const Color(0xFF94A3B8),
                      fontSize: 12,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          Icon(
            selected
                ? Icons.radio_button_checked_rounded
                : Icons.radio_button_off_rounded,
            size: 22,
            color: selected ? AppTheme.focusRing : Colors.white38,
          ),
        ],
      ),
    );
  }
}

class _ExternalPlayerOptionTile extends StatelessWidget {
  const _ExternalPlayerOptionTile({
    required this.icon,
    required this.title,
    required this.selected,
    required this.onTap,
    this.subtitle,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return MergeSemantics(
      child: Semantics(
        button: true,
        selected: selected,
        checked: selected,
        child: Material(
          color: selected
              ? scheme.primary.withValues(alpha: 0.12)
              : AppTheme.panelSurface(context).withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                border: Border.all(
                  color: selected
                      ? scheme.primary.withValues(alpha: 0.45)
                      : AppTheme.hairline(context),
                ),
              ),
              child: Row(
                children: [
                  Icon(icon, size: 19, color: scheme.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (subtitle != null && subtitle!.isNotEmpty) ...[
                          const SizedBox(height: 1),
                          Text(
                            subtitle!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    selected
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: 20,
                    color: selected
                        ? scheme.primary
                        : scheme.onSurfaceVariant.withValues(alpha: 0.5),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
