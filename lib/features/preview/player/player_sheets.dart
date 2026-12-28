import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/preview/player/player_chrome.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/preview/sidecar_subtitle_matcher.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Standard playback speed presets shown in the player speed sheet.
const List<double> kPlayerSpeedPresets = <double>[
  0.5,
  0.75,
  1.0,
  1.25,
  1.5,
  2.0,
];

/// Standard seek forward/back step presets shown in the More sheet.
const List<int> kPlayerSeekPresets = <int>[5, 10, 15, 30, 60];

Widget _cinemaSheetShell({
  required Widget child,
  bool isTv = false,
  EdgeInsetsGeometry? padding,
}) {
  return Theme(
    data: AppTheme.dark(),
    child: FocusScope(
      autofocus: true,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: AppTheme.cinemaGlass(
          borderRadius: AppTheme.radiusXl,
          enableBlur: !isTv,
          padding: padding ?? const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: child,
        ),
      ),
    ),
  );
}

/// Formats raw Media3/FFmpeg codec MIME identifiers (`APPLICATION/PGS`,
/// `TEXT/X-SSA`, `AUDIO/VND.DTS`, `AC3`, `EAC3`, `TRUEHD`, etc.) into
/// human-friendly track labels while suppressing polluted release-group titles
/// and preserving codec visibility for long legitimate titles.
String friendlyTrackLabel(
  MediaTrackInfo track,
  AppLocalizations l10n, {
  List<MediaTrackInfo>? siblingTracks,
}) {
  final rawTitle = track.title?.trim() ?? '';
  final polluted = PlayerErrorClassifier.isPollutedTrackTitle(
    track,
    siblingTracks: siblingTracks,
  );
  final String? displayTitle;
  if (rawTitle.isEmpty || polluted) {
    displayTitle = track.isExternal ? l10n.externalSubtitle : null;
  } else if (rawTitle.runes.length > 40) {
    displayTitle = '${String.fromCharCodes(rawTitle.runes.take(40))}…';
  } else {
    displayTitle = rawTitle;
  }

  final lang = track.language?.trim() ?? '';
  final codec = _friendlyCodecToken(track.codec, l10n);
  final parts = <String>[
    if (displayTitle != null)
      displayTitle
    else if (polluted)
      l10n.trackLabel(track.id),
    if (lang.isNotEmpty) lang.toUpperCase(),
    if (codec != null && codec.isNotEmpty) codec,
  ];
  if (parts.isEmpty) {
    return l10n.trackLabel(track.id);
  }
  return parts.join(' · ');
}

String? _friendlyCodecToken(String? rawCodec, AppLocalizations l10n) {
  final trimmed = rawCodec?.trim() ?? '';
  if (trimmed.isEmpty) return null;
  final upper = trimmed.toUpperCase();
  return switch (upper) {
    'APPLICATION/PGS' => l10n.bluRayPgs,
    'APPLICATION/VOBSUB' => l10n.dvdVobsub,
    'TEXT/X-SSA' => l10n.assSsa,
    'APPLICATION/X-SUBRIP' => 'SRT',
    'TEXT/VTT' => 'WebVTT',
    'AUDIO/VND.DTS.HD' => 'DTS-HD',
    'AUDIO/VND.DTS' => 'DTS',
    'AUDIO/TRUE-HD' || 'AUDIO/VND.DOLBY.MLP' || 'MLPA' => 'Dolby TrueHD',
    'AUDIO/EAC3' || 'AUDIO/EAC3-JOC' => 'Dolby Digital+',
    'AUDIO/AC3' => 'Dolby AC-3',
    'AUDIO/MP4A-LATM' => 'AAC',
    'AUDIO/FLAC' => 'FLAC',
    'AUDIO/OPUS' => 'Opus',
    'TRUEHD' || 'MLP' => 'TrueHD',
    'EAC3' || 'EC-3' => 'E-AC-3',
    'AC3' || 'AC-3' => 'AC-3',
    'DTS' || 'DCA' => 'DTS',
    _ => upper,
  };
}

/// Presents a dark cinema picker modal: centered floating dialog on TV (so it
/// never overlaps the bottom transport dock) or modal bottom sheet on touch/desktop.
Future<void> _showCinemaModal({
  required BuildContext context,
  required bool isTv,
  required WidgetBuilder builder,
}) {
  if (isTv) {
    return showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.54),
      builder: (dialogCtx) => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 500),
          child: Material(color: Colors.transparent, child: builder(dialogCtx)),
        ),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: builder,
  );
}

/// High-contrast TV/keyboard focusable option tile used inside player sheets.
class _CinemaOptionTile extends StatelessWidget {
  const _CinemaOptionTile({
    required this.icon,
    required this.title,
    required this.selected,
    required this.onTap,
    this.autofocus = false,
    this.iconColor,
    this.isTv = false,
  });

  final IconData icon;
  final String title;
  final bool selected;
  final VoidCallback onTap;
  final bool autofocus;
  final Color? iconColor;
  final bool isTv;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: TvFocusableSurface(
          autofocus: autofocus,
          selected: selected,
          borderRadius: AppTheme.radiusMd,
          borderWidth: 2,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          backgroundColor: selected
              ? AppTheme.seed.withValues(alpha: 0.22)
              : Colors.white.withValues(alpha: 0.04),
          focusedBackgroundColor: Colors.white.withValues(alpha: 0.16),
          borderColor: selected
              ? AppTheme.focusRing.withValues(alpha: 0.45)
              : Colors.transparent,
          focusedBorderColor: Colors.white,
          onPressed: onTap,
          builder: (context, focused) => Row(
            children: [
              Icon(
                icon,
                size: 20,
                color: focused
                    ? Colors.white
                    : (iconColor ??
                          (selected
                              ? AppTheme.focusRing
                              : CinemaPalette.textSecondary)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: isTv ? 15 : 14,
                    fontWeight: selected || focused
                        ? FontWeight.w700
                        : FontWeight.w500,
                  ),
                ),
              ),
              if (selected)
                const Icon(
                  Icons.check_rounded,
                  color: AppTheme.focusRing,
                  size: 20,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Subtitle track, delay stepper, and sidecar file picker modal sheet.
Future<void> showPlayerSubtitleSheet({
  required BuildContext context,
  required AppLocalizations strings,
  required PlayerBackend backend,
  required PlaybackStatus status,
  required List<SidecarSubtitleCandidate> sidecarSubtitles,
  required String? activeSidecarPath,
  required VoidCallback onClearSidecar,
  required ValueChanged<SidecarSubtitleCandidate> onPickSidecar,
  required ValueChanged<String> onShowHud,
  bool isTv = false,
}) {
  return _showCinemaModal(
    context: context,
    isTv: isTv,
    builder: (sheetCtx) {
      final sidecarNames = sidecarSubtitles
          .map((c) => c.entry.name.trim().toLowerCase())
          .toSet();
      // Exclude external subtitles AND Media3-injected sidecar tracks whose
      // label matches a listed sidecar file so they never duplicate or light up
      // two simultaneous checkmarks.
      final embedded = status.subtitleTracks
          .where((t) {
            if (t.isExternal) return false;
            final label = (t.title ?? '').trim().toLowerCase();
            if (label.isNotEmpty && sidecarNames.contains(label)) return false;
            return true;
          })
          .toList(growable: false);
      return _cinemaSheetShell(
        isTv: isTv,
        child: ListView(
          shrinkWrap: true,
          children: [
            Row(
              children: [
                Text(
                  strings.subtitles,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                if (status.supportsSubtitleDelay)
                  PlayerDelayStepper(
                    delay: status.subtitleDelay,
                    onChanged: (next) {
                      unawaited(backend.setSubtitleDelay(next));
                      Navigator.of(sheetCtx).pop();
                      onShowHud(
                        '${(next.inMilliseconds / 1000).toStringAsFixed(1)}s',
                      );
                    },
                  ),
              ],
            ),
            const SizedBox(height: 10),
            _CinemaOptionTile(
              isTv: isTv,
              autofocus:
                  status.activeSubtitleTrackId == null &&
                  activeSidecarPath == null,
              icon: Icons.subtitles_off_outlined,
              title: strings.subtitlesOff,
              selected:
                  status.activeSubtitleTrackId == null &&
                  activeSidecarPath == null,
              onTap: () {
                unawaited(backend.setSubtitleTrack(null));
                onClearSidecar();
                Navigator.of(sheetCtx).pop();
              },
            ),
            if (embedded.isNotEmpty) ...[
              PlayerSheetSection(strings.embeddedTracks),
              for (final track in embedded)
                _CinemaOptionTile(
                  isTv: isTv,
                  autofocus:
                      activeSidecarPath == null &&
                      status.activeSubtitleTrackId == track.id,
                  icon: Icons.closed_caption_outlined,
                  title: friendlyTrackLabel(track, strings),
                  selected:
                      activeSidecarPath == null &&
                      status.activeSubtitleTrackId == track.id,
                  onTap: () {
                    unawaited(backend.setSubtitleTrack(track.id));
                    onClearSidecar();
                    Navigator.of(sheetCtx).pop();
                  },
                ),
            ],
            if (sidecarSubtitles.isNotEmpty) ...[
              PlayerSheetSection(strings.sidecarSubtitles),
              for (final candidate in sidecarSubtitles)
                _CinemaOptionTile(
                  isTv: isTv,
                  autofocus: activeSidecarPath == candidate.entry.path,
                  icon: Icons.description_outlined,
                  iconColor: candidate.isDirectMatch
                      ? AppTheme.accent
                      : CinemaPalette.textMuted,
                  title: candidate.entry.name,
                  selected: activeSidecarPath == candidate.entry.path,
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    onPickSidecar(candidate);
                  },
                ),
            ],
          ],
        ),
      );
    },
  );
}

/// Embedded audio track picker modal sheet.
Future<void> showPlayerAudioSheet({
  required BuildContext context,
  required AppLocalizations strings,
  required PlayerBackend backend,
  required PlaybackStatus status,
  required ValueChanged<String> onShowHud,
  bool isTv = false,
}) {
  return _showCinemaModal(
    context: context,
    isTv: isTv,
    builder: (sheetCtx) {
      return _cinemaSheetShell(
        isTv: isTv,
        child: ListView(
          shrinkWrap: true,
          children: [
            Text(
              strings.audioTrack,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 10),
            if (status.audioTracks.isEmpty)
              _CinemaOptionTile(
                isTv: isTv,
                autofocus: true,
                icon: Icons.graphic_eq_rounded,
                title: strings.defaultAudioStream,
                selected: true,
                onTap: () => Navigator.of(sheetCtx).pop(),
              )
            else
              for (final track in status.audioTracks)
                _CinemaOptionTile(
                  isTv: isTv,
                  autofocus:
                      status.activeAudioTrackId == track.id ||
                      (status.activeAudioTrackId == null &&
                          track == status.audioTracks.first),
                  icon: Icons.graphic_eq_rounded,
                  title: friendlyTrackLabel(
                    track,
                    strings,
                    siblingTracks: status.audioTracks,
                  ),
                  selected: status.activeAudioTrackId == track.id,
                  onTap: () {
                    unawaited(backend.setAudioTrack(track.id));
                    Navigator.of(sheetCtx).pop();
                    onShowHud(
                      friendlyTrackLabel(
                        track,
                        strings,
                        siblingTracks: status.audioTracks,
                      ),
                    );
                  },
                ),
          ],
        ),
      );
    },
  );
}

/// Playback speed preset selector sheet with dark high-contrast chips and
/// deterministic TV D-pad focus containment.
Future<void> showPlayerSpeedSheet({
  required BuildContext context,
  required AppLocalizations strings,
  required PlayerBackend backend,
  required PlaybackStatus status,
  required ValueChanged<String> onShowHud,
  bool isTv = false,
}) {
  return _showCinemaModal(
    context: context,
    isTv: isTv,
    builder: (sheetCtx) {
      return _cinemaSheetShell(
        isTv: isTv,
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
        child: _PlayerSpeedSheetBody(
          strings: strings,
          currentRate: status.rate,
          onSelect: (speed) {
            unawaited(backend.setRate(speed));
            Navigator.of(sheetCtx).pop();
            onShowHud('${formatPlayerRate(speed)}x');
          },
        ),
      );
    },
  );
}

class _PlayerSpeedSheetBody extends StatefulWidget {
  const _PlayerSpeedSheetBody({
    required this.strings,
    required this.currentRate,
    required this.onSelect,
  });

  final AppLocalizations strings;
  final double currentRate;
  final ValueChanged<double> onSelect;

  @override
  State<_PlayerSpeedSheetBody> createState() => _PlayerSpeedSheetBodyState();
}

class _PlayerSpeedSheetBodyState extends State<_PlayerSpeedSheetBody> {
  late final List<FocusNode> _nodes;

  @override
  void initState() {
    super.initState();
    _nodes = List<FocusNode>.generate(
      kPlayerSpeedPresets.length,
      (i) => FocusNode(debugLabel: 'orbis-speed-chip-$i'),
    );
  }

  @override
  void dispose() {
    for (final n in _nodes) {
      n.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final selectedIdx = kPlayerSpeedPresets.indexWhere(
      (s) => (widget.currentRate - s).abs() < 0.01,
    );
    final autoIdx = selectedIdx >= 0 ? selectedIdx : 2;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          widget.strings.playbackSpeed,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 16,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (var i = 0; i < kPlayerSpeedPresets.length; i++)
              _CinemaOptionChip(
                focusNode: _nodes[i],
                autofocus: i == autoIdx,
                label: '${formatPlayerRate(kPlayerSpeedPresets[i])}x',
                selected:
                    (widget.currentRate - kPlayerSpeedPresets[i]).abs() < 0.01,
                onPressed: () => widget.onSelect(kPlayerSpeedPresets[i]),
                onDirectionalKey: (event) => TvLinearFocusHelper.handleRowKey(
                  event,
                  current: _nodes[i],
                  nodes: _nodes,
                  clampHorizontal: true,
                  clampUp: true,
                  clampDown: true,
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// Sibling-episode playlist drawer/sheet with auto-next toggle.
Future<void> showPlayerPlaylistSheet({
  required BuildContext context,
  required AppLocalizations strings,
  required List<FileEntry> playlist,
  required int playlistIndex,
  required bool autoNextEnabled,
  required ValueChanged<bool> onAutoNextChanged,
  required ValueChanged<int> onSelectEpisode,
  bool isTv = false,
}) {
  return _showCinemaModal(
    context: context,
    isTv: isTv,
    builder: (sheetCtx) {
      return _cinemaSheetShell(
        isTv: isTv,
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.playlist_play_rounded,
                  color: AppTheme.focusRing,
                ),
                const SizedBox(width: 8),
                Text(
                  '${strings.playlist} (${playlist.length})',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                MergeSemantics(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        strings.autoNext,
                        style: const TextStyle(
                          color: CinemaPalette.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                      Switch(
                        value: autoNextEnabled,
                        onChanged: (v) {
                          onAutoNextChanged(v);
                          Navigator.of(sheetCtx).pop();
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),
            Divider(color: Colors.white.withValues(alpha: 0.10)),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: playlist.length,
                itemBuilder: (_, idx) {
                  final item = playlist[idx];
                  final active = idx == playlistIndex;
                  return _CinemaOptionTile(
                    isTv: isTv,
                    autofocus: active,
                    icon: active
                        ? Icons.play_arrow_rounded
                        : Icons.movie_outlined,
                    title: '${idx + 1}. ${item.name}',
                    selected: active,
                    onTap: () {
                      Navigator.of(sheetCtx).pop();
                      onSelectEpisode(idx);
                    },
                  );
                },
              ),
            ),
          ],
        ),
      );
    },
  );
}

/// Overflow "More Options" cinema-glass sheet housing quick seek-step chips,
/// aspect ratio, hardware decode toggle, and (on compact mobile only) Android
/// engine hot-switch. Uses deterministic 2-zone D-pad focus containment so
/// pressing Down never wakes up or leaks focus into background player controls.
Future<void> showPlayerMoreSheet({
  required BuildContext context,
  required AppLocalizations strings,
  required PlaybackStatus status,
  required bool isAudio,
  required int seekSeconds,
  required ValueChanged<int> onSelectSeekSeconds,
  required VoidCallback onCycleFitMode,
  required ValueChanged<bool> onToggleHwdec,
  String? activeEngineLabel,
  bool switchingEngine = false,
  VoidCallback? onHotSwitchEngine,
  bool isTv = false,
}) {
  return _showCinemaModal(
    context: context,
    isTv: isTv,
    builder: (sheetCtx) {
      final fitLabel = switch (status.fitMode) {
        VideoFitMode.contain => strings.fitContain,
        VideoFitMode.cover => strings.fitCover,
        VideoFitMode.fill => strings.fitStretch,
      };
      return _cinemaSheetShell(
        isTv: isTv,
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
        child: _PlayerMoreSheetBody(
          strings: strings,
          seekSeconds: seekSeconds,
          isAudio: isAudio,
          fitLabel: fitLabel,
          hardwareDecode: status.hardwareDecode,
          activeEngineLabel: activeEngineLabel,
          switchingEngine: switchingEngine,
          onSelectSeekSeconds: (sec) {
            onSelectSeekSeconds(sec);
            Navigator.of(sheetCtx).pop();
          },
          onCycleFitMode: () {
            Navigator.of(sheetCtx).pop();
            onCycleFitMode();
          },
          onToggleHwdec: () {
            Navigator.of(sheetCtx).pop();
            onToggleHwdec(!status.hardwareDecode);
          },
          onHotSwitchEngine: onHotSwitchEngine == null
              ? null
              : () {
                  Navigator.of(sheetCtx).pop();
                  onHotSwitchEngine();
                },
        ),
      );
    },
  );
}

class _MoreActionSpec {
  const _MoreActionSpec({
    required this.key,
    required this.icon,
    required this.title,
    required this.trailingLabel,
    required this.onTap,
  });

  final String key;
  final IconData icon;
  final String title;
  final String trailingLabel;
  final VoidCallback? onTap;
}

class _PlayerMoreSheetBody extends StatefulWidget {
  const _PlayerMoreSheetBody({
    required this.strings,
    required this.seekSeconds,
    required this.isAudio,
    required this.fitLabel,
    required this.hardwareDecode,
    required this.onSelectSeekSeconds,
    required this.onCycleFitMode,
    required this.onToggleHwdec,
    this.activeEngineLabel,
    this.switchingEngine = false,
    this.onHotSwitchEngine,
  });

  final AppLocalizations strings;
  final int seekSeconds;
  final bool isAudio;
  final String fitLabel;
  final bool hardwareDecode;
  final ValueChanged<int> onSelectSeekSeconds;
  final VoidCallback onCycleFitMode;
  final VoidCallback onToggleHwdec;
  final String? activeEngineLabel;
  final bool switchingEngine;
  final VoidCallback? onHotSwitchEngine;

  @override
  State<_PlayerMoreSheetBody> createState() => _PlayerMoreSheetBodyState();
}

class _PlayerMoreSheetBodyState extends State<_PlayerMoreSheetBody> {
  late final List<FocusNode> _chipNodes;
  final Map<String, FocusNode> _actionNodes = <String, FocusNode>{};
  int _lastChipIdx = 0;

  @override
  void initState() {
    super.initState();
    _chipNodes = List<FocusNode>.generate(
      kPlayerSeekPresets.length,
      (i) => FocusNode(debugLabel: 'orbis-more-seek-$i'),
    );
    final idx = kPlayerSeekPresets.indexOf(widget.seekSeconds);
    _lastChipIdx = idx >= 0 ? idx : 1;
  }

  FocusNode _actionNodeFor(String key) {
    return _actionNodes.putIfAbsent(
      key,
      () => FocusNode(debugLabel: 'orbis-more-action-$key'),
    );
  }

  @override
  void dispose() {
    for (final n in _chipNodes) {
      n.dispose();
    }
    for (final n in _actionNodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = widget.strings;
    final actions = <_MoreActionSpec>[
      if (!widget.isAudio)
        _MoreActionSpec(
          key: 'fit',
          icon: Icons.aspect_ratio_rounded,
          title: strings.aspectRatio,
          trailingLabel: widget.fitLabel,
          onTap: widget.onCycleFitMode,
        ),
      _MoreActionSpec(
        key: 'hwdec',
        icon: Icons.memory_rounded,
        title: strings.hardwareDecoding,
        trailingLabel: widget.hardwareDecode ? 'HW' : 'SW',
        onTap: widget.onToggleHwdec,
      ),
      if (widget.activeEngineLabel != null && widget.onHotSwitchEngine != null)
        _MoreActionSpec(
          key: 'engine',
          icon: Icons.swap_horiz_rounded,
          title: strings.hotSwitchEngine,
          trailingLabel: widget.switchingEngine
              ? '…'
              : widget.activeEngineLabel!,
          onTap: widget.switchingEngine ? null : widget.onHotSwitchEngine,
        ),
    ];
    final orderedActionNodes = actions
        .map((a) => _actionNodeFor(a.key))
        .toList(growable: false);

    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            strings.playbackOptions,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            strings.seekForwardBackStep,
            style: const TextStyle(
              color: AppTheme.focusRing,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (var i = 0; i < kPlayerSeekPresets.length; i++)
                _CinemaOptionChip(
                  focusNode: _chipNodes[i],
                  autofocus: i == _lastChipIdx,
                  label: '${kPlayerSeekPresets[i]}s',
                  selected: widget.seekSeconds == kPlayerSeekPresets[i],
                  onFocusChange: (focused) {
                    if (focused) _lastChipIdx = i;
                  },
                  onPressed: () =>
                      widget.onSelectSeekSeconds(kPlayerSeekPresets[i]),
                  onDirectionalKey: (event) => TvLinearFocusHelper.handleRowKey(
                    event,
                    current: _chipNodes[i],
                    nodes: _chipNodes,
                    onMoveDown: orderedActionNodes.isNotEmpty
                        ? () => TvLinearFocusHelper.focusAndReveal(
                            orderedActionNodes.first,
                          )
                        : null,
                    clampHorizontal: true,
                    clampUp: true,
                    clampDown: true,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Divider(color: Colors.white.withValues(alpha: 0.12)),
          const SizedBox(height: 6),
          for (var i = 0; i < actions.length; i++)
            Padding(
              padding: EdgeInsets.only(bottom: i == actions.length - 1 ? 0 : 6),
              child: _CinemaSheetActionTile(
                focusNode: orderedActionNodes[i],
                icon: actions[i].icon,
                title: actions[i].title,
                trailingLabel: actions[i].trailingLabel,
                onPressed: actions[i].onTap,
                onDirectionalKey: (event) {
                  if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
                    return KeyEventResult.ignored;
                  }
                  if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
                    if (i > 0) {
                      TvLinearFocusHelper.focusAndReveal(
                        orderedActionNodes[i - 1],
                      );
                    } else {
                      final chipIdx = _lastChipIdx.clamp(
                        0,
                        _chipNodes.length - 1,
                      );
                      TvLinearFocusHelper.focusAndReveal(_chipNodes[chipIdx]);
                    }
                    return KeyEventResult.handled;
                  }
                  if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
                    if (i < orderedActionNodes.length - 1) {
                      TvLinearFocusHelper.focusAndReveal(
                        orderedActionNodes[i + 1],
                      );
                    }
                    // Clamp at bottom so focus NEVER leaks to background player!
                    return KeyEventResult.handled;
                  }
                  if (event.logicalKey == LogicalKeyboardKey.arrowLeft ||
                      event.logicalKey == LogicalKeyboardKey.arrowRight) {
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
              ),
            ),
        ],
      ),
    );
  }
}

/// High-contrast dark cinema pill chip immune to Material 3 light-surface bleed.
class _CinemaOptionChip extends StatelessWidget {
  const _CinemaOptionChip({
    required this.focusNode,
    required this.label,
    required this.selected,
    required this.onPressed,
    this.autofocus = false,
    this.onFocusChange,
    this.onDirectionalKey,
  });

  final FocusNode focusNode;
  final String label;
  final bool selected;
  final VoidCallback onPressed;
  final bool autofocus;
  final ValueChanged<bool>? onFocusChange;
  final KeyEventResult Function(KeyEvent event)? onDirectionalKey;

  @override
  Widget build(BuildContext context) {
    return TvFocusableSurface(
      focusNode: focusNode,
      autofocus: autofocus,
      selected: selected,
      borderRadius: AppTheme.radiusMd,
      borderWidth: 2.0,
      backgroundColor: selected ? OrbisPalettes.brandSeed : TvPalette.card,
      focusedBackgroundColor: selected
          ? OrbisPalettes.brandSeed
          : TvPalette.cardFocused,
      borderColor: selected
          ? AppTheme.focusRing.withValues(alpha: 0.75)
          : Colors.white.withValues(alpha: 0.16),
      focusedBorderColor: AppTheme.focusRing,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      onFocusChange: onFocusChange,
      onDirectionalKey: onDirectionalKey,
      onPressed: onPressed,
      builder: (_, focused) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (selected) ...[
            const Icon(Icons.check_rounded, size: 15, color: Colors.white),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.w700,
              letterSpacing: focused ? 0.1 : 0.0,
            ),
          ),
        ],
      ),
    );
  }
}

/// High-contrast dark cinema action row with zero-jitter focus ring.
class _CinemaSheetActionTile extends StatelessWidget {
  const _CinemaSheetActionTile({
    required this.focusNode,
    required this.icon,
    required this.title,
    required this.trailingLabel,
    required this.onPressed,
    this.onDirectionalKey,
  });

  final FocusNode focusNode;
  final IconData icon;
  final String title;
  final String trailingLabel;
  final VoidCallback? onPressed;
  final KeyEventResult Function(KeyEvent event)? onDirectionalKey;

  @override
  Widget build(BuildContext context) {
    return TvFocusableSurface(
      focusNode: focusNode,
      enabled: onPressed != null,
      borderRadius: AppTheme.radiusMd,
      borderWidth: 2.0,
      backgroundColor: TvPalette.surface,
      focusedBackgroundColor: TvPalette.cardElevated,
      borderColor: Colors.white.withValues(alpha: 0.08),
      focusedBorderColor: AppTheme.focusRing,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      onDirectionalKey: onDirectionalKey,
      onPressed: onPressed,
      builder: (_, focused) => Row(
        children: [
          Icon(
            icon,
            size: 20,
            color: focused ? AppTheme.focusRing : CinemaPalette.textSecondary,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              title,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: focused
                  ? AppTheme.focusRing.withValues(alpha: 0.22)
                  : Colors.white.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(AppTheme.radiusSm),
            ),
            child: Text(
              trailingLabel,
              style: const TextStyle(
                color: AppTheme.focusRing,
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Section header inside player modal sheets.
class PlayerSheetSection extends StatelessWidget {
  /// Creates the section header.
  const PlayerSheetSection(this.title, {super.key});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Text(
        title,
        style: const TextStyle(
          color: AppTheme.focusRing,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// Compact +/- 0.5s subtitle delay stepper control.
class PlayerDelayStepper extends StatelessWidget {
  /// Creates the stepper.
  const PlayerDelayStepper({
    required this.delay,
    required this.onChanged,
    super.key,
  });

  final Duration delay;
  final ValueChanged<Duration> onChanged;

  @override
  Widget build(BuildContext context) {
    final sec = (delay.inMilliseconds / 1000.0).toStringAsFixed(1);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: '-0.5s',
          visualDensity: VisualDensity.compact,
          color: CinemaPalette.textSecondary,
          icon: const Icon(Icons.remove_circle_outline, size: 18),
          onPressed: () => onChanged(delay - const Duration(milliseconds: 500)),
        ),
        Text(
          '${delay.inMilliseconds >= 0 ? '+' : ''}${sec}s',
          style: const TextStyle(
            color: CinemaPalette.textSecondary,
            fontSize: 12,
          ),
        ),
        IconButton(
          tooltip: '+0.5s',
          visualDensity: VisualDensity.compact,
          color: CinemaPalette.textSecondary,
          icon: const Icon(Icons.add_circle_outline, size: 18),
          onPressed: () => onChanged(delay + const Duration(milliseconds: 500)),
        ),
      ],
    );
  }
}
