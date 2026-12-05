import 'package:flutter/foundation.dart';
import 'package:orbis/src/rust/models.dart';

/// A subtitle file discovered in the same directory as the playing video.
@immutable
class SidecarSubtitleCandidate {
  /// Creates a candidate.
  const SidecarSubtitleCandidate({
    required this.entry,
    required this.isDirectMatch,
    required this.score,
    this.languageHint,
  });

  /// Directory entry of the subtitle file.
  final FileEntry entry;

  /// True when the subtitle stem matches the playing video's stem.
  final bool isDirectMatch;

  /// Priority score (higher is preferred for auto-loading).
  final int score;

  /// Optional inferred language tag (e.g. "ZH", "EN").
  final String? languageHint;
}

/// Discovers and ranks same-directory external subtitle files and sibling media
/// playlists without any external scraping.
abstract final class SidecarSubtitleMatcher {
  static const Set<String> _subtitleExts = <String>{
    'srt',
    'ass',
    'ssa',
    'vtt',
    'sub',
  };

  static const Set<String> _zhTags = <String>{
    'zh',
    'chs',
    'cht',
    'sc',
    'tc',
    'cn',
    'zh-cn',
    'zh-hans',
    'zh-tw',
    'zh-hant',
    'chinese',
    '简体',
    '繁体',
    '双语',
    '中英',
  };

  static const Set<String> _enTags = <String>{'en', 'eng', 'english'};

  /// Returns whether [fileName] is a supported external subtitle file.
  static bool isSubtitleFile(String fileName) {
    final dot = fileName.lastIndexOf('.');
    if (dot < 0 || dot == fileName.length - 1) return false;
    return _subtitleExts.contains(fileName.substring(dot + 1).toLowerCase());
  }

  /// Strips the final extension from a filename.
  static String stemOf(String fileName) {
    final dot = fileName.lastIndexOf('.');
    return dot > 0 ? fileName.substring(0, dot) : fileName;
  }

  /// Returns all subtitle files in [directoryEntries], ranked so exact/prefix
  /// matches for [videoFileName] (especially Chinese/ASS/SRT) come first.
  static List<SidecarSubtitleCandidate> findCandidates({
    required String videoFileName,
    required List<FileEntry> directoryEntries,
  }) {
    final videoStem = stemOf(videoFileName).toLowerCase();
    final candidates = <SidecarSubtitleCandidate>[];

    for (final entry in directoryEntries) {
      if (entry.isDir || !isSubtitleFile(entry.name)) continue;
      final subStem = stemOf(entry.name).toLowerCase();
      final ext = entry.name.split('.').last.toLowerCase();

      var score = 0;
      var directMatch = false;
      String? langHint;

      if (subStem == videoStem) {
        directMatch = true;
        score += 100;
      } else if (videoStem.isNotEmpty &&
          subStem.startsWith(videoStem) &&
          subStem.length > videoStem.length) {
        final sep = subStem[videoStem.length];
        if (sep == '.' || sep == '_' || sep == '-' || sep == ' ') {
          directMatch = true;
          score += 90;
        }
      }

      // Inspect language tokens after dots/underscores/hyphens.
      final tokens = subStem
          .split(RegExp(r'[._\-\s\[\]()]+'))
          .where((t) => t.isNotEmpty)
          .toList();
      for (final token in tokens) {
        if (_zhTags.contains(token)) {
          langHint = 'ZH';
          score += 20;
          break;
        }
        if (_enTags.contains(token)) {
          langHint = 'EN';
          score += 10;
          break;
        }
      }

      // Slight format preference: ASS > SRT > VTT > SSA > SUB.
      score += switch (ext) {
        'ass' => 5,
        'srt' => 4,
        'vtt' => 3,
        'ssa' => 2,
        _ => 1,
      };

      candidates.add(
        SidecarSubtitleCandidate(
          entry: entry,
          isDirectMatch: directMatch,
          score: score,
          languageHint: langHint,
        ),
      );
    }

    candidates.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      return a.entry.name.compareTo(b.entry.name);
    });
    return candidates;
  }

  /// Returns the single best direct-match subtitle for auto-loading, or `null`
  /// if no subtitle in the directory matches the video stem.
  static SidecarSubtitleCandidate? pickAutoSubtitle({
    required String videoFileName,
    required List<FileEntry> directoryEntries,
  }) {
    final all = findCandidates(
      videoFileName: videoFileName,
      directoryEntries: directoryEntries,
    );
    for (final c in all) {
      if (c.isDirectMatch) return c;
    }
    return null;
  }

  /// Extracts sibling playable items of the same category (video or audio),
  /// preserving the directory's ICU4X natural sort order for auto-next episode.
  static List<FileEntry> siblingMediaPlaylist({
    required List<FileEntry> directoryEntries,
    required bool isAudio,
  }) {
    final targetType = isAudio ? FileType.audio : FileType.video;
    return directoryEntries
        .where((e) => !e.isDir && e.fileType == targetType)
        .toList(growable: false);
  }
}
