import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/settings/settings_labels.dart';
import 'package:orbis/features/settings/settings_mpv_options_dialog.dart';
import 'package:orbis/l10n/app_localizations.dart';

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
    final isDark = theme.brightness == Brightness.dark;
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
            color: isDark
                ? MicaPalette.darkPanelBase.withValues(alpha: 0.88)
                : Colors.white.withValues(alpha: 0.88),
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppTheme.radiusLg),
              side: BorderSide(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.10)
                    : theme.colorScheme.outlineVariant.withValues(alpha: 0.65),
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
    final isDark = theme.brightness == Brightness.dark;
    return RepaintBoundary(
      child: Material(
        color: isDark
            ? MicaPalette.darkPanelBase.withValues(alpha: 0.88)
            : Colors.white.withValues(alpha: 0.88),
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusLg),
          side: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.10)
                : theme.colorScheme.outlineVariant.withValues(alpha: 0.65),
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
            _buildHeaderTile(theme, scheme, reduceMotion, trailingMaxW),
            _buildExpandedPanel(context, scheme, reduceMotion),
          ],
        );
      },
    );
  }

  Widget _buildHeaderTile(
    ThemeData theme,
    ColorScheme scheme,
    bool reduceMotion,
    double trailingMaxW,
  ) {
    return Semantics(
      expanded: _expanded,
      child: ListTile(
        leading: Icon(widget.icon, size: 22),
        title: Text(widget.title, maxLines: 2, overflow: TextOverflow.ellipsis),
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
                  color: _expanded ? scheme.primary : scheme.onSurfaceVariant,
                  fontWeight: _expanded ? FontWeight.w600 : FontWeight.w400,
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
                color: _expanded ? scheme.primary : scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        onTap: () => setState(() => _expanded = !_expanded),
      ),
    );
  }

  Widget _buildExpandedPanel(
    BuildContext context,
    ColorScheme scheme,
    bool reduceMotion,
  ) {
    return ClipRect(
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
                  color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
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
                          color: scheme.outlineVariant.withValues(alpha: 0.25),
                        ),
                      _buildOptionRow(context, widget.options[i]),
                    ],
                  ],
                ),
              )
            : const SizedBox.shrink(),
      ),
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
  required AppLocalizations strings,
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
    return _buildMedia3PlaybackTuningTiles(
      strings: strings,
      settings: settings,
      settingsNotifier: settingsNotifier,
      showSubtitles: showSubtitles,
    );
  }
  return _buildMpvPlaybackTuningTiles(
    context: context,
    ref: ref,
    strings: strings,
    settings: settings,
    settingsNotifier: settingsNotifier,
    showSubtitles: showSubtitles,
    includeAudioPassthrough: includeAudioPassthrough,
    includeAssOverride: includeAssOverride,
    includeCustomMpv: includeCustomMpv,
    bufferChoices: bufferChoices,
  );
}

List<Widget> _buildMedia3PlaybackTuningTiles({
  required AppLocalizations strings,
  required AppSettingsState settings,
  required AppSettingsNotifier settingsNotifier,
  required bool showSubtitles,
}) {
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
      subtitle: showSubtitles ? strings.media3HdrSubtitle : null,
      currentLabel: androidHdrToneMappingLabel(normalizedHdr, strings),
      selectedValue: normalizedHdr,
      options: <(HdrToneMapping, String, String?)>[
        (HdrToneMapping.auto, strings.media3HdrAuto, null),
        (HdrToneMapping.bt2446a, strings.media3HdrForce, null),
      ],
      onSelected: settingsNotifier.setHdrToneMapping,
    ),
    const Divider(height: 1),
    InlineAccordionSelector<int>(
      icon: Icons.storage_outlined,
      title: strings.bufferSizeTitle,
      subtitle: showSubtitles ? strings.media3BufferSubtitle : null,
      currentLabel: '$effectiveBufferMb MB',
      selectedValue: effectiveBufferMb,
      options: media3Buffers
          .map((mb) => (mb, '$mb MB', null))
          .toList(growable: false),
      onSelected: settingsNotifier.setPlayerBufferMb,
    ),
  ];
}

List<Widget> _buildMpvPlaybackTuningTiles({
  required BuildContext context,
  required WidgetRef ref,
  required AppLocalizations strings,
  required AppSettingsState settings,
  required AppSettingsNotifier settingsNotifier,
  required bool showSubtitles,
  required bool includeAudioPassthrough,
  required bool includeAssOverride,
  required bool includeCustomMpv,
  required List<int> bufferChoices,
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
        onTap: () => unawaited(
          editCustomMpvOptionsDialog(
            context,
            ref,
            strings,
            settings.customMpvOptions,
          ),
        ),
      ),
    ],
  ];
}
