import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/l10n/app_localizations.dart';

/// Android-only settings tiles for choosing a persistent default external video
/// and audio player (or reverting to "Ask every time" system chooser).
class AndroidExternalPlayersSettingsTiles extends ConsumerWidget {
  /// Creates the video & audio external player tiles.
  const AndroidExternalPlayersSettingsTiles({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(appSettingsProvider);
    final strings = ref.watch(appLocalizationsProvider);
    final videoPref = settings.androidExternalVideoPlayer;
    final audioPref = settings.androidExternalAudioPlayer;
    final videoSubtitle = videoPref != null
        ? videoPref.label
        : strings.externalPlayerAskEveryTime;
    final audioSubtitle = audioPref != null
        ? audioPref.label
        : strings.externalPlayerAskEveryTime;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          leading: const Icon(Icons.smart_display_outlined),
          title: Text(
            strings.defaultExternalVideoPlayer,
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
            strings.defaultExternalAudioPlayer,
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
    for (final node in _tvOptionNodes) {
      node.dispose();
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
    var found = const <ExternalPlayerPreference>[];
    try {
      found = await NativeFileBridge.listAndroidExternalPlayers(
        isAudio: widget.isAudio,
      );
    } on Object catch (error) {
      if (kDebugMode) {
        debugPrint('External player discovery failed: $error');
      }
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
    final strings = ref.watch(appLocalizationsProvider);
    final settings = ref.watch(appSettingsProvider);
    final current = widget.isAudio
        ? settings.androidExternalAudioPlayer
        : settings.androidExternalVideoPlayer;
    final isTv =
        widget.isTvOverride ??
        (const bool.fromEnvironment('ORBIS_FORCE_TV') ||
            ref.watch(nativeAndroidTvProvider));
    final title = widget.isAudio
        ? strings.externalPlayerChooseAudio
        : strings.externalPlayerChooseVideo;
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
          _buildDesktopHeader(
            context,
            theme: theme,
            scheme: scheme,
            title: title,
            headerIcon: headerIcon,
            strings: strings,
          ),
          const SizedBox(height: 14),
          Flexible(
            child: _buildDesktopOptionList(
              theme: theme,
              scheme: scheme,
              strings: strings,
              current: current,
              options: options,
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

  Widget _buildDesktopHeader(
    BuildContext context, {
    required ThemeData theme,
    required ColorScheme scheme,
    required String title,
    required IconData headerIcon,
    required AppLocalizations strings,
  }) {
    return Row(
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
                strings.externalPlayerDetectedApps,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        IconButton(
          tooltip: strings.close,
          onPressed: () => Navigator.of(context).pop(),
          icon: const Icon(Icons.close_rounded, size: 18),
        ),
      ],
    );
  }

  Widget _buildDesktopOptionList({
    required ThemeData theme,
    required ColorScheme scheme,
    required AppLocalizations strings,
    required ExternalPlayerPreference? current,
    required List<ExternalPlayerPreference?> options,
  }) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 28),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    return SingleChildScrollView(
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
                  ? strings.externalPlayerAskEveryTime
                  : options[i]!.label,
              subtitle: options[i]?.packageName,
              selected: options[i] == null
                  ? current == null
                  : current?.packageName == options[i]!.packageName,
              onTap: () => _selectOption(options[i]),
            ),
          ],
          if (_players.isEmpty) ...[
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                strings.externalPlayerNoAppsFound,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTvDialog(
    BuildContext context, {
    required AppLocalizations strings,
    required String title,
    required IconData headerIcon,
    required ExternalPlayerPreference? current,
    required List<ExternalPlayerPreference?> options,
  }) {
    _syncTvOptionNodes(options.length);
    return Theme(
      data: AppTheme.dark(),
      child: Dialog(
        backgroundColor: TvPalette.dialogSurface,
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
                _buildTvHeader(
                  title: title,
                  headerIcon: headerIcon,
                  strings: strings,
                ),
                const SizedBox(height: 14),
                Flexible(
                  child: _buildTvOptionList(
                    strings: strings,
                    current: current,
                    options: options,
                  ),
                ),
                const SizedBox(height: 14),
                Divider(height: 1, color: Colors.white.withValues(alpha: 0.10)),
                const SizedBox(height: 12),
                _buildTvCancelButton(context, strings),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTvHeader({
    required String title,
    required IconData headerIcon,
    required AppLocalizations strings,
  }) {
    return Row(
      children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: AppTheme.focusRing.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(headerIcon, size: 20, color: AppTheme.focusRing),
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
                strings.externalPlayerDetectedApps,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: CinemaPalette.textSecondary,
                  fontSize: 12.5,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTvOptionList({
    required AppLocalizations strings,
    required ExternalPlayerPreference? current,
    required List<ExternalPlayerPreference?> options,
  }) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 32),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    return SingleChildScrollView(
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
                  : current?.packageName == options[i]!.packageName,
              totalCount: options.length,
              strings: strings,
            ),
          ],
          if (_players.isEmpty) ...[
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                strings.externalPlayerNoAppsFound,
                style: const TextStyle(
                  color: TvPalette.textMuted,
                  fontSize: 13,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTvCancelButton(BuildContext context, AppLocalizations strings) {
    return Align(
      alignment: Alignment.centerRight,
      child: TvFocusableSurface(
        focusNode: _tvCancelNode,
        height: 44,
        borderRadius: 12,
        borderWidth: 2.2,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        backgroundColor: Colors.white.withValues(alpha: 0.08),
        focusedBackgroundColor: AppTheme.focusRing.withValues(alpha: 0.28),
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
    );
  }

  Widget _buildTvOptionRow({
    required int index,
    required ExternalPlayerPreference? option,
    required bool selected,
    required int totalCount,
    required AppLocalizations strings,
  }) {
    final label = option == null
        ? strings.externalPlayerAskEveryTime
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
      backgroundColor: TvPalette.fieldSurface,
      focusedBackgroundColor: TvPalette.fieldFocusedSurface,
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
                      color: focused
                          ? TvPalette.textSecondary
                          : TvPalette.textMuted,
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
            color: selected
                ? AppTheme.focusRing
                : Colors.white.withValues(alpha: 0.38),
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
