import 'dart:async';

import 'package:orbis/core/player/player_backend.dart';

/// Reactive multi-step audio decoder fallback state machine for `libmpv`
/// (`MediaKitBackend`).
///
/// Handles three real-world failure modes cleanly without oscillation:
/// 1. **Error before tracks**: Defers emitting `audioUnsupported` when `libmpv`
///    reports a decoder init failure before `tracks` arrives, cancelling the
///    deferred timer as soon as tracks arrive and switching directly to a
///    compatible fallback without flashing a false warning.
/// 2. **`activeAudioTrackId == null`**: Identifies the failing track via the
///    last attempted track ID or authoritative codec match when `libmpv` drops
///    audio to `'no'` on failure, rather than blindly blaming `tracks.first`.
/// 3. **Multi-step cascade & manual override**: Tracks failed track IDs and
///    normalized failed codec families so cascading fallbacks (`truehd -> dts
///    -> ac3`) never oscillate, while manual user track selection clears
///    pending fallback state and stale warnings.
class AudioFallbackCoordinator {
  /// Creates a reactive audio fallback coordinator.
  AudioFallbackCoordinator({
    required this.onSelectTrack,
    required this.onEmitWarning,
    required this.onClearWarning,
    required this.isPassthroughEnabled,
    required this.suggestMedia3,
    this.deferredUnsupportedTimeout = const Duration(milliseconds: 1200),
  });

  /// Internal track-selection callback (does NOT reset fallback history).
  final void Function(String trackId) onSelectTrack;

  /// Emits a non-fatal [PlaybackWarning] (`decoderFallback` or `audioUnsupported`).
  final void Function(PlaybackWarning warning, String warningMessage)
  onEmitWarning;

  /// Clears an active `audioUnsupported` / `decoderFallback` warning.
  final void Function() onClearWarning;

  /// Returns `true` when HDMI/SPDIF bitstream passthrough is enabled.
  final bool Function() isPassthroughEnabled;

  /// Whether the fallback banner should mention switching to Media3 (Android).
  final bool suggestMedia3;

  /// Wait window before emitting `audioUnsupported` when a decoder error
  /// arrives while `audioTracks` is still empty.
  final Duration deferredUnsupportedTimeout;

  String? _pendingFailedCodec;
  String? _pendingFailedMessage;
  String? _lastAttemptedTrackId;
  Timer? _deferredWarningTimer;
  final Set<String> _failedTrackIds = <String>{};
  final Set<String> _failedCodecs = <String>{};

  /// Resets per-media fallback state (called on every new `open()`).
  void reset() {
    _cancelDeferredTimer();
    _pendingFailedCodec = null;
    _pendingFailedMessage = null;
    _lastAttemptedTrackId = null;
    _failedTrackIds.clear();
    _failedCodecs.clear();
  }

  /// Releases timer resources on backend disposal.
  void dispose() {
    _cancelDeferredTimer();
  }

  /// Clears pending fallback state and stale warnings when the user explicitly
  /// selects an audio track from the picker sheet.
  void onManualTrackSelected(String trackId) {
    _cancelDeferredTimer();
    _pendingFailedCodec = null;
    _pendingFailedMessage = null;
    _lastAttemptedTrackId = trackId;
    _failedTrackIds.remove(trackId);
    onClearWarning();
  }

  /// Handles a non-fatal decoder-init failure carrying [failedCodec].
  ///
  /// Returns `true` when handled (either switched immediately, deferred while
  /// awaiting tracks, or emitted `audioUnsupported` when no candidate exists).
  bool onDecoderError({
    required String failedCodec,
    required String rawMessage,
    required List<MediaTrackInfo> tracks,
    required String? activeAudioTrackId,
  }) {
    final normalized = PlayerErrorClassifier.normalizeCodecFamily(failedCodec);
    final codecKey = normalized.isNotEmpty
        ? normalized
        : failedCodec.trim().toLowerCase();

    if (tracks.isNotEmpty && activeAudioTrackId != null) {
      final active = tracks
          .where((t) => t.id == activeAudioTrackId)
          .firstOrNull;
      if (active != null &&
          !_failedTrackIds.contains(active.id) &&
          PlayerErrorClassifier.hasAuthoritativeCodec(active.codec) &&
          PlayerErrorClassifier.normalizeCodecFamily(active.codec) !=
              codecKey) {
        _failedCodecs.add(codecKey);
        return true;
      }
    }

    _pendingFailedCodec = codecKey;
    _pendingFailedMessage = rawMessage;
    _failedCodecs.add(codecKey);

    if (isPassthroughEnabled()) {
      _cancelDeferredTimer();
      _pendingFailedCodec = null;
      _pendingFailedMessage = null;
      _emitAudioUnsupported(codecKey, rawMessage);
      return true;
    }

    if (tracks.isEmpty) {
      _scheduleDeferredUnsupported(codecKey, rawMessage);
      return true;
    }

    _cancelDeferredTimer();
    if (!_tryFallback(tracks: tracks, activeAudioTrackId: activeAudioTrackId)) {
      _pendingFailedCodec = null;
      _pendingFailedMessage = null;
      _emitAudioUnsupported(codecKey, rawMessage);
    }
    return true;
  }

  /// Re-evaluates pending decoder failure whenever `tracks` arrives or changes.
  void onTracksUpdated({
    required List<MediaTrackInfo> tracks,
    required String? activeAudioTrackId,
  }) {
    final pendingCodec = _pendingFailedCodec;
    if (pendingCodec == null || tracks.isEmpty) return;
    _cancelDeferredTimer();
    if (isPassthroughEnabled()) {
      final rawMsg = _pendingFailedMessage ?? pendingCodec;
      _pendingFailedCodec = null;
      _pendingFailedMessage = null;
      _emitAudioUnsupported(pendingCodec, rawMsg);
      return;
    }
    if (!_tryFallback(tracks: tracks, activeAudioTrackId: activeAudioTrackId)) {
      final rawMsg = _pendingFailedMessage ?? pendingCodec;
      _pendingFailedCodec = null;
      _pendingFailedMessage = null;
      _emitAudioUnsupported(pendingCodec, rawMsg);
    }
  }

  /// Re-evaluates pending decoder failure when the active audio track changes.
  void onActiveTrackUpdated({
    required List<MediaTrackInfo> tracks,
    required String? activeAudioTrackId,
  }) {
    if (_pendingFailedCodec == null || tracks.isEmpty) return;
    onTracksUpdated(tracks: tracks, activeAudioTrackId: activeAudioTrackId);
  }

  bool _tryFallback({
    required List<MediaTrackInfo> tracks,
    required String? activeAudioTrackId,
  }) {
    final failedCodec = _pendingFailedCodec;
    if (failedCodec == null || tracks.isEmpty) return false;

    final failingTrack = _identifyFailingTrack(
      tracks: tracks,
      activeAudioTrackId: activeAudioTrackId,
      failedCodec: failedCodec,
    );
    if (failingTrack != null) {
      _failedTrackIds.add(failingTrack.id);
    }

    final fallback = PlayerErrorClassifier.pickFallbackAudioTrack(
      tracks,
      failedCodec,
      preferredLanguage: failingTrack?.language,
      excludeTrackIds: _failedTrackIds,
      blockedCodecs: _failedCodecs,
    );
    if (fallback == null) return false;

    _pendingFailedCodec = null;
    _pendingFailedMessage = null;
    _lastAttemptedTrackId = fallback.id;
    onSelectTrack(fallback.id);

    final codecName =
        PlayerErrorClassifier.formatCodecDisplayName(failedCodec) ??
        failedCodec;
    onEmitWarning(
      PlaybackWarning(
        code: PlaybackWarningCode.decoderFallback,
        codec: codecName,
        fallbackTrack: fallback,
        suggestMedia3: suggestMedia3,
        suggestExternal: false,
      ),
      codecName,
    );
    return true;
  }

  MediaTrackInfo? _identifyFailingTrack({
    required List<MediaTrackInfo> tracks,
    required String? activeAudioTrackId,
    required String failedCodec,
  }) {
    bool matchesFailed(MediaTrackInfo track) =>
        !PlayerErrorClassifier.hasAuthoritativeCodec(track.codec) ||
        PlayerErrorClassifier.normalizeCodecFamily(track.codec) == failedCodec;

    if (activeAudioTrackId != null) {
      final active = tracks
          .where((t) => t.id == activeAudioTrackId)
          .firstOrNull;
      if (active != null && matchesFailed(active)) return active;
    }
    if (_lastAttemptedTrackId != null) {
      final attempted = tracks
          .where((t) => t.id == _lastAttemptedTrackId)
          .firstOrNull;
      if (attempted != null && matchesFailed(attempted)) return attempted;
    }
    final failedSet = <String>{failedCodec};
    for (final track in tracks) {
      if (_failedTrackIds.contains(track.id)) continue;
      if (PlayerErrorClassifier.trackMatchesAnyCodecFamily(track, failedSet)) {
        return track;
      }
    }
    return null;
  }

  void _scheduleDeferredUnsupported(String codecKey, String rawMessage) {
    _cancelDeferredTimer();
    _deferredWarningTimer = Timer(deferredUnsupportedTimeout, () {
      if (_pendingFailedCodec != codecKey) return;
      _pendingFailedCodec = null;
      _pendingFailedMessage = null;
      _emitAudioUnsupported(codecKey, rawMessage);
    });
  }

  void _emitAudioUnsupported(String codecKey, String rawMessage) {
    final cleanedCodec = PlayerErrorClassifier.formatCodecDisplayName(codecKey);
    onEmitWarning(
      PlaybackWarning(
        code: PlaybackWarningCode.audioUnsupported,
        codec: cleanedCodec,
        message: rawMessage,
        suggestExternal: true,
      ),
      rawMessage,
    );
  }

  void _cancelDeferredTimer() {
    _deferredWarningTimer?.cancel();
    _deferredWarningTimer = null;
  }
}
