import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/preview/player/player_chrome.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/preview/sidecar_subtitle_matcher.dart';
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

/// Subtitle track, delay stepper, and sidecar file picker modal sheet.
Future<void> showPlayerSubtitleSheet({
  required BuildContext context,
  required AppStrings strings,
  required PlayerBackend backend,
  required PlaybackStatus status,
  required List<SidecarSubtitleCandidate> sidecarSubtitles,
  required String? activeSidecarPath,
  required VoidCallback onClearSidecar,
  required ValueChanged<SidecarSubtitleCandidate> onPickSidecar,
  required ValueChanged<String> onShowHud,
  bool isTv = false,
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) {
      final embedded = status.subtitleTracks
          .where((t) => !t.isExternal)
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
                  )
                else
                  Text(
                    strings.isZh ? '字幕偏移仅 libmpv 支持' : 'Offset requires libmpv',
                    style: const TextStyle(color: Colors.white54, fontSize: 12),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            ListTile(
              visualDensity: VisualDensity.compact,
              autofocus:
                  status.activeSubtitleTrackId == null &&
                  activeSidecarPath == null,
              focusColor: AppTheme.focusRing.withValues(alpha: 0.24),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppTheme.radiusMd),
              ),
              leading: const Icon(
                Icons.subtitles_off_outlined,
                color: Colors.white70,
              ),
              title: Text(
                strings.subtitlesOff,
                style: const TextStyle(color: Colors.white),
              ),
              trailing: status.activeSubtitleTrackId == null
                  ? const Icon(Icons.check, color: AppTheme.focusRing)
                  : null,
              onTap: () {
                unawaited(backend.setSubtitleTrack(null));
                onClearSidecar();
                Navigator.of(sheetCtx).pop();
              },
            ),
            if (embedded.isNotEmpty) ...[
              PlayerSheetSection(strings.embeddedTracks),
              for (final track in embedded)
                ListTile(
                  visualDensity: VisualDensity.compact,
                  autofocus:
                      activeSidecarPath == null &&
                      status.activeSubtitleTrackId == track.id,
                  focusColor: AppTheme.focusRing.withValues(alpha: 0.24),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                  ),
                  leading: const Icon(
                    Icons.closed_caption_outlined,
                    color: Colors.white70,
                  ),
                  title: Text(
                    track.displayLabel,
                    style: const TextStyle(color: Colors.white),
                  ),
                  trailing: status.activeSubtitleTrackId == track.id
                      ? const Icon(Icons.check, color: AppTheme.focusRing)
                      : null,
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
                ListTile(
                  visualDensity: VisualDensity.compact,
                  autofocus: activeSidecarPath == candidate.entry.path,
                  focusColor: AppTheme.focusRing.withValues(alpha: 0.24),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                  ),
                  leading: Icon(
                    Icons.description_outlined,
                    color: candidate.isDirectMatch
                        ? AppTheme.accent
                        : Colors.white60,
                  ),
                  title: Text(
                    candidate.entry.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white),
                  ),
                  trailing: activeSidecarPath == candidate.entry.path
                      ? const Icon(Icons.check, color: AppTheme.focusRing)
                      : null,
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
  required AppStrings strings,
  required PlayerBackend backend,
  required PlaybackStatus status,
  required ValueChanged<String> onShowHud,
  bool isTv = false,
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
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
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  strings.isZh ? '默认音轨' : 'Default audio stream',
                  style: const TextStyle(color: Colors.white60),
                ),
              )
            else
              for (final track in status.audioTracks)
                ListTile(
                  visualDensity: VisualDensity.compact,
                  autofocus:
                      status.activeAudioTrackId == track.id ||
                      (status.activeAudioTrackId == null &&
                          track == status.audioTracks.first),
                  focusColor: AppTheme.focusRing.withValues(alpha: 0.24),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                  ),
                  leading: const Icon(
                    Icons.graphic_eq_rounded,
                    color: Colors.white70,
                  ),
                  title: Text(
                    track.displayLabel,
                    style: const TextStyle(color: Colors.white),
                  ),
                  trailing: status.activeAudioTrackId == track.id
                      ? const Icon(Icons.check, color: AppTheme.focusRing)
                      : null,
                  onTap: () {
                    unawaited(backend.setAudioTrack(track.id));
                    Navigator.of(sheetCtx).pop();
                    onShowHud(track.displayLabel);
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
  required AppStrings strings,
  required PlayerBackend backend,
  required PlaybackStatus status,
  required ValueChanged<String> onShowHud,
  bool isTv = false,
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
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

  final AppStrings strings;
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
  required AppStrings strings,
  required List<FileEntry> playlist,
  required int playlistIndex,
  required bool autoNextEnabled,
  required ValueChanged<bool> onAutoNextChanged,
  required ValueChanged<int> onSelectEpisode,
  bool isTv = false,
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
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
                Text(
                  strings.autoNext,
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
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
            Divider(color: Colors.white.withValues(alpha: 0.10)),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: playlist.length,
                itemBuilder: (_, idx) {
                  final item = playlist[idx];
                  final active = idx == playlistIndex;
                  return Container(
                    margin: const EdgeInsets.symmetric(vertical: 2),
                    decoration: BoxDecoration(
                      color: active
                          ? AppTheme.seed.withValues(alpha: 0.24)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                    ),
                    child: ListTile(
                      visualDensity: VisualDensity.compact,
                      autofocus: active,
                      focusColor: AppTheme.focusRing.withValues(alpha: 0.24),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                      ),
                      leading: Text(
                        '${idx + 1}',
                        style: TextStyle(
                          color: active ? AppTheme.focusRing : Colors.white54,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      title: Text(
                        item.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: active ? Colors.white : Colors.white70,
                          fontWeight: active
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                      ),
                      trailing: active
                          ? const Icon(
                              Icons.play_arrow_rounded,
                              color: AppTheme.focusRing,
                            )
                          : null,
                      onTap: () {
                        Navigator.of(sheetCtx).pop();
                        onSelectEpisode(idx);
                      },
                    ),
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
  required AppStrings strings,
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
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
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

  final AppStrings strings;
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
          title: strings.isZh ? '画面比例' : 'Aspect Ratio',
          trailingLabel: widget.fitLabel,
          onTap: widget.onCycleFitMode,
        ),
      _MoreActionSpec(
        key: 'hwdec',
        icon: Icons.memory_rounded,
        title: strings.isZh ? '硬件解码' : 'Hardware Decoding',
        trailingLabel: widget.hardwareDecode ? 'HW' : 'SW',
        onTap: widget.onToggleHwdec,
      ),
      if (widget.activeEngineLabel != null && widget.onHotSwitchEngine != null)
        _MoreActionSpec(
          key: 'engine',
          icon: Icons.swap_horiz_rounded,
          title: strings.isZh ? '热切播放引擎（保留进度）' : 'Hot-Switch Engine',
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
            strings.isZh ? '播放选项' : 'Playback Options',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            strings.isZh ? '快进 / 快退步进秒数' : 'Seek Forward / Back Step',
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
      borderRadius: AppTheme.radiusMd,
      borderWidth: 2.0,
      backgroundColor: selected ? AppTheme.seed : const Color(0xFF1A2538),
      focusedBackgroundColor: selected
          ? AppTheme.seed
          : const Color(0xFF233856),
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
      backgroundColor: const Color(0xFF131D2E),
      focusedBackgroundColor: const Color(0xFF1D2E49),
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
            color: focused ? AppTheme.focusRing : Colors.white70,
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
          color: Colors.white70,
          icon: const Icon(Icons.remove_circle_outline, size: 18),
          onPressed: () => onChanged(delay - const Duration(milliseconds: 500)),
        ),
        Text(
          '${delay.inMilliseconds >= 0 ? '+' : ''}${sec}s',
          style: const TextStyle(color: Colors.white70, fontSize: 12),
        ),
        IconButton(
          tooltip: '+0.5s',
          visualDensity: VisualDensity.compact,
          color: Colors.white70,
          icon: const Icon(Icons.add_circle_outline, size: 18),
          onPressed: () => onChanged(delay + const Duration(milliseconds: 500)),
        ),
      ],
    );
  }
}
