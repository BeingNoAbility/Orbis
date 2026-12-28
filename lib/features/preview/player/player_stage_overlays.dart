import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/preview/player/media_player_controller.dart';
import 'package:orbis/features/preview/player/media_player_gestures.dart';
import 'package:orbis/features/preview/player/player_sheets.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/l10n/app_localizations.dart';

/// Non-fatal playback anomaly banner surfaced over the video surface with
/// one-tap external player handoff and dismissal controls.
class PlayerAnomalyBanner extends ConsumerWidget {
  /// Creates the anomaly banner.
  const PlayerAnomalyBanner({
    required this.controller,
    required this.gestures,
    required this.warning,
    required this.isTv,
    super.key,
  });

  final MediaPlayerController controller;
  final MediaPlayerGestureController gestures;
  final PlaybackWarning warning;
  final bool isTv;

  static String _anomalyMessageFor(
    PlaybackWarning warning,
    AppLocalizations l10n, {
    List<MediaTrackInfo>? audioTracks,
  }) {
    final codec = warning.codec;
    return switch (warning.code) {
      PlaybackWarningCode.videoUnsupported =>
        codec != null
            ? l10n.anomalyVideoUnsupportedCodec(codec)
            : l10n.anomalyVideoUnsupported,
      PlaybackWarningCode.audioUnsupported =>
        codec != null
            ? l10n.anomalyAudioUnsupportedCodec(codec)
            : l10n.anomalyAudioUnsupported,
      PlaybackWarningCode.videoNoFirstFrame => l10n.anomalyVideoNoFirstFrame,
      PlaybackWarningCode.decoderFallback => _decoderFallbackMessage(
        warning,
        l10n,
        audioTracks: audioTracks,
      ),
      PlaybackWarningCode.generic =>
        warning.message.trim().isNotEmpty
            ? warning.message
            : l10n.anomalyGenericHint,
    };
  }

  static String _decoderFallbackMessage(
    PlaybackWarning warning,
    AppLocalizations l10n, {
    List<MediaTrackInfo>? audioTracks,
  }) {
    final codec = warning.codec?.trim();
    final hasCodec = codec != null && codec.isNotEmpty;
    final fallbackTrack = warning.fallbackTrack;
    if (hasCodec && fallbackTrack != null) {
      final trackLabel = friendlyTrackLabel(
        fallbackTrack,
        l10n,
        siblingTracks: audioTracks,
      );
      return warning.suggestMedia3
          ? l10n.anomalyDecoderFallbackTrackMedia3(codec, trackLabel)
          : l10n.anomalyDecoderFallbackTrack(codec, trackLabel);
    }
    if (hasCodec) {
      return l10n.anomalyDecoderFallbackCodec(codec);
    }
    return l10n.anomalyDecoderFallback;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appLocalizationsProvider);
    final message = _anomalyMessageFor(
      warning,
      strings,
      audioTracks: controller.statusNotifier.value.audioTracks,
    );
    final showExternal = warning.suggestExternal && controller.serverId != null;
    final actions = _buildActions(context, strings, showExternal: showExternal);
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final topOffset =
        (isTv ? 78.0 : 68.0) + ((textScale - 1.0).clamp(0.0, 1.0) * 20.0);

    return Positioned(
      top: topOffset,
      left: 16,
      right: 16,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = !isTv && constraints.maxWidth < 520;
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 700),
              child: Semantics(
                container: true,
                liveRegion: true,
                child: AppTheme.cinemaGlass(
                  enableBlur: !isTv,
                  borderRadius: 14,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  child: compact
                      ? _buildCompactBody(message, actions)
                      : _buildWideBody(message, actions),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildActions(
    BuildContext context,
    AppLocalizations strings, {
    required bool showExternal,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showExternal) ...[
          FilledButton.icon(
            focusNode: controller.focusNodes.anomalyExternalFocus,
            style: ButtonStyle(
              minimumSize: WidgetStatePropertyAll<Size>(
                Size(0, isTv ? 42 : 48),
              ),
              padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
                EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              ),
              side: WidgetStateProperty.resolveWith<BorderSide?>(
                (states) => states.contains(WidgetState.focused)
                    ? const BorderSide(color: Colors.white, width: 2.2)
                    : null,
              ),
            ),
            onPressed: () => unawaited(gestures.openExternally(context)),
            icon: const Icon(Icons.open_in_new_rounded, size: 16),
            label: Text(strings.openExternalApp),
          ),
          const SizedBox(width: 8),
        ],
        TextButton(
          focusNode: controller.focusNodes.anomalyDismissFocus,
          style: ButtonStyle(
            foregroundColor: const WidgetStatePropertyAll<Color>(
              CinemaPalette.textSecondary,
            ),
            minimumSize: WidgetStatePropertyAll<Size>(Size(0, isTv ? 42 : 48)),
            padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
              EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            ),
            side: WidgetStateProperty.resolveWith<BorderSide?>(
              (states) => states.contains(WidgetState.focused)
                  ? const BorderSide(color: Colors.white, width: 2.0)
                  : null,
            ),
          ),
          onPressed: controller.dismissAnomalyBanner,
          child: Text(strings.dismissAction),
        ),
      ],
    );
  }

  Widget _buildCompactBody(String message, Widget actions) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.only(top: 1),
              child: Icon(
                Icons.warning_amber_rounded,
                color: OrbisPalettes.warningDark,
                size: 20,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Align(alignment: Alignment.centerRight, child: actions),
      ],
    );
  }

  Widget _buildWideBody(String message, Widget actions) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(
          Icons.warning_amber_rounded,
          color: OrbisPalettes.warningDark,
          size: 20,
        ),
        const SizedBox(width: 10),
        Flexible(
          child: Text(
            message,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13,
              fontWeight: FontWeight.w500,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: 12),
        actions,
      ],
    );
  }
}

/// Fatal playback error screen prioritizing external player handoff for
/// unsupported formats/codecs and retry for transient network errors.
class PlayerErrorStage extends ConsumerWidget {
  /// Creates the error stage view.
  const PlayerErrorStage({
    required this.controller,
    required this.gestures,
    required this.stageStatus,
    super.key,
  });

  final MediaPlayerController controller;
  final MediaPlayerGestureController gestures;
  final PlayerStageSnapshot stageStatus;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = ref.watch(appLocalizationsProvider);
    final isLocal = controller.serverId == kLocalServerId;
    final rawMessage = stageStatus.errorMessage?.trim();
    final httpStatus = rawMessage != null
        ? extractHttpStatusCode(rawMessage)
        : null;
    final preferExternal =
        stageStatus.errorCategory == PlaybackErrorCategory.formatUnsupported;
    final isNetwork =
        stageStatus.errorCategory == PlaybackErrorCategory.networkOrIo &&
        httpStatus != 403 &&
        httpStatus != 423 &&
        httpStatus != 404 &&
        httpStatus != 401;
    final detail = formatRuntimePlayerError(rawMessage, l10n, isLocal: isLocal);
    final headline = preferExternal
        ? l10n.playbackErrorFormatTitle
        : isNetwork
        ? l10n.playbackErrorNetworkTitle
        : l10n.playbackError;
    final hint = preferExternal
        ? l10n.playbackErrorFormatHint
        : isNetwork
        ? l10n.playbackErrorNetworkHint
        : null;

    final primaryFocusStyle = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll<Size>(Size(0, 48)),
      side: WidgetStateProperty.resolveWith<BorderSide?>(
        (states) => states.contains(WidgetState.focused)
            ? const BorderSide(color: Colors.white, width: 2.4)
            : null,
      ),
    );
    final secondaryFocusStyle = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll<Size>(Size(0, 48)),
      side: WidgetStateProperty.resolveWith<BorderSide?>(
        (states) => states.contains(WidgetState.focused)
            ? const BorderSide(color: Colors.white, width: 2.4)
            : BorderSide(color: Colors.white.withValues(alpha: 0.36)),
      ),
    );

    final externalBtn = preferExternal
        ? FilledButton.icon(
            focusNode: controller.focusNodes.errorPrimaryFocus,
            autofocus: true,
            style: primaryFocusStyle,
            onPressed: () => unawaited(gestures.openExternally(context)),
            icon: const Icon(Icons.open_in_new_rounded, size: 18),
            label: Text(l10n.openExternalApp),
          )
        : OutlinedButton.icon(
            style: secondaryFocusStyle,
            onPressed: () => unawaited(gestures.openExternally(context)),
            icon: const Icon(Icons.open_in_new_rounded, size: 18),
            label: Text(l10n.openExternalApp),
          );
    final retryBtn = preferExternal
        ? OutlinedButton.icon(
            style: secondaryFocusStyle,
            onPressed: () => unawaited(controller.prepare()),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: Text(l10n.retryPlayback),
          )
        : FilledButton.icon(
            focusNode: controller.focusNodes.errorPrimaryFocus,
            autofocus: true,
            style: primaryFocusStyle,
            onPressed: () => unawaited(controller.prepare()),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: Text(l10n.retryPlayback),
          );

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 540),
          child: Semantics(
            container: true,
            liveRegion: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  preferExternal
                      ? Icons.video_settings_rounded
                      : Icons.error_outline_rounded,
                  color: preferExternal
                      ? OrbisPalettes.warningDark
                      : CinemaPalette.textSecondary,
                  size: 42,
                ),
                const SizedBox(height: 12),
                Text(
                  headline,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                  textAlign: TextAlign.center,
                ),
                if (hint != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    hint,
                    style: const TextStyle(
                      color: CinemaPalette.textSecondary,
                      fontSize: 13.5,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ],
                if (detail != null && detail.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    detail,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.56),
                      fontSize: 11.5,
                    ),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                  ),
                ],
                const SizedBox(height: 18),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: preferExternal
                      ? <Widget>[externalBtn, retryBtn]
                      : <Widget>[retryBtn, externalBtn],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Subscribes to [listenable] only while [active] is true so auto-hidden player
/// HUD widgets perform zero rebuilds during steady-state playback.
class VisibilityGatedStatusBuilder extends StatefulWidget {
  /// Creates a visibility-gated listenable builder.
  const VisibilityGatedStatusBuilder({
    required this.listenable,
    required this.active,
    required this.builder,
    super.key,
  });

  final ValueListenable<PlaybackStatus> listenable;
  final bool active;
  final Widget Function(BuildContext context, PlaybackStatus status) builder;

  @override
  State<VisibilityGatedStatusBuilder> createState() =>
      _VisibilityGatedStatusBuilderState();
}

class _VisibilityGatedStatusBuilderState
    extends State<VisibilityGatedStatusBuilder> {
  late PlaybackStatus _value;

  @override
  void initState() {
    super.initState();
    _value = widget.listenable.value;
    if (widget.active) {
      widget.listenable.addListener(_onChanged);
    }
  }

  @override
  void didUpdateWidget(covariant VisibilityGatedStatusBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    final listenableChanged = oldWidget.listenable != widget.listenable;
    final activeChanged = oldWidget.active != widget.active;
    if (listenableChanged) {
      if (oldWidget.active) {
        oldWidget.listenable.removeListener(_onChanged);
      }
      _value = widget.listenable.value;
      if (widget.active) {
        widget.listenable.addListener(_onChanged);
      }
    } else if (activeChanged) {
      if (widget.active) {
        _value = widget.listenable.value;
        widget.listenable.addListener(_onChanged);
      } else {
        widget.listenable.removeListener(_onChanged);
      }
    }
  }

  @override
  void dispose() {
    if (widget.active) {
      widget.listenable.removeListener(_onChanged);
    }
    super.dispose();
  }

  void _onChanged() {
    final next = widget.listenable.value;
    if (!identical(next, _value)) {
      setState(() => _value = next);
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _value);
}
