import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/theme/app_theme.dart';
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
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) {
      final embedded = status.subtitleTracks
          .where((t) => !t.isExternal)
          .toList(growable: false);
      return Padding(
        padding: const EdgeInsets.all(12),
        child: AppTheme.cinemaGlass(
          borderRadius: AppTheme.radiusXl,
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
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
              ListTile(
                dense: true,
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
                    dense: true,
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
                    dense: true,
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
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: AppTheme.cinemaGlass(
          borderRadius: AppTheme.radiusXl,
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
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
                    dense: true,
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
        ),
      );
    },
  );
}

/// Playback speed preset selector sheet.
Future<void> showPlayerSpeedSheet({
  required BuildContext context,
  required AppStrings strings,
  required PlayerBackend backend,
  required PlaybackStatus status,
  required ValueChanged<String> onShowHud,
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: AppTheme.cinemaGlass(
          borderRadius: AppTheme.radiusXl,
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                strings.playbackSpeed,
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
                  for (final speed in kPlayerSpeedPresets)
                    ChoiceChip(
                      autofocus: (status.rate - speed).abs() < 0.01,
                      label: Text('${formatPlayerRate(speed)}x'),
                      selected: (status.rate - speed).abs() < 0.01,
                      selectedColor: AppTheme.seed,
                      backgroundColor: Colors.white.withValues(alpha: 0.08),
                      labelStyle: const TextStyle(color: Colors.white),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                      ),
                      onSelected: (_) {
                        unawaited(backend.setRate(speed));
                        Navigator.of(sheetCtx).pop();
                        onShowHud('${formatPlayerRate(speed)}x');
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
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
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: AppTheme.cinemaGlass(
          borderRadius: AppTheme.radiusXl,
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
                        dense: true,
                        autofocus: active,
                        focusColor: AppTheme.focusRing.withValues(alpha: 0.24),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            AppTheme.radiusMd,
                          ),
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
        ),
      );
    },
  );
}

/// Overflow "More Options" cinema-glass sheet housing aspect ratio, hardware
/// decode toggle, Android engine hot-switch, and quick seek-step selector so
/// the main player dock stays uncluttered across all screen sizes.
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
}) {
  const seekPresets = <int>[5, 10, 15, 30, 60];
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) {
      final fitLabel = switch (status.fitMode) {
        VideoFitMode.contain => strings.fitContain,
        VideoFitMode.cover => strings.fitCover,
        VideoFitMode.fill => strings.fitStretch,
      };
      return Padding(
        padding: const EdgeInsets.all(12),
        child: AppTheme.cinemaGlass(
          borderRadius: AppTheme.radiusXl,
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
          child: ListView(
            shrinkWrap: true,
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
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final sec in seekPresets)
                    ChoiceChip(
                      label: Text('${sec}s'),
                      selected: seekSeconds == sec,
                      selectedColor: AppTheme.seed,
                      backgroundColor: Colors.white.withValues(alpha: 0.08),
                      labelStyle: const TextStyle(color: Colors.white),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                      ),
                      onSelected: (_) {
                        onSelectSeekSeconds(sec);
                        Navigator.of(sheetCtx).pop();
                      },
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Divider(color: Colors.white.withValues(alpha: 0.10)),
              if (!isAudio)
                ListTile(
                  dense: true,
                  leading: const Icon(
                    Icons.aspect_ratio_rounded,
                    color: Colors.white70,
                  ),
                  title: Text(
                    strings.isZh ? '画面比例' : 'Aspect Ratio',
                    style: const TextStyle(color: Colors.white),
                  ),
                  trailing: Text(
                    fitLabel,
                    style: const TextStyle(
                      color: AppTheme.focusRing,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    onCycleFitMode();
                  },
                ),
              ListTile(
                dense: true,
                leading: const Icon(
                  Icons.memory_rounded,
                  color: Colors.white70,
                ),
                title: Text(
                  strings.isZh ? '硬件解码' : 'Hardware Decoding',
                  style: const TextStyle(color: Colors.white),
                ),
                trailing: Text(
                  status.hardwareDecode ? 'HW' : 'SW',
                  style: const TextStyle(
                    color: AppTheme.focusRing,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  onToggleHwdec(!status.hardwareDecode);
                },
              ),
              if (activeEngineLabel != null && onHotSwitchEngine != null)
                ListTile(
                  dense: true,
                  leading: const Icon(
                    Icons.swap_horiz_rounded,
                    color: Colors.white70,
                  ),
                  title: Text(
                    strings.isZh ? '热切播放引擎（保留进度）' : 'Hot-Switch Engine',
                    style: const TextStyle(color: Colors.white),
                  ),
                  trailing: Text(
                    switchingEngine ? '…' : activeEngineLabel,
                    style: const TextStyle(
                      color: AppTheme.focusRing,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  onTap: switchingEngine
                      ? null
                      : () {
                          Navigator.of(sheetCtx).pop();
                          onHotSwitchEngine();
                        },
                ),
            ],
          ),
        ),
      );
    },
  );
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
          fontSize: 11,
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
