import 'package:orbis/src/rust/models.dart';

/// Quick-filter / jump buckets displayed in the TV large-directory index strip.
const List<String> kTvJumpBuckets = <String>[
  'ALL',
  '#',
  'A',
  'B',
  'C',
  'D',
  'E',
  'F',
  'G',
  'H',
  'I',
  'J',
  'K',
  'L',
  'M',
  'N',
  'O',
  'P',
  'Q',
  'R',
  'S',
  'T',
  'U',
  'V',
  'W',
  'X',
  'Y',
  'Z',
  'CJK',
];

/// Resolves the ideal initial focus index when entering a directory on TV:
/// - In pure-file media directories (no subfolders, e.g. `/Movies/1917` holding
///   `.ass`, `.mkv`, and `folder.jpg`), automatically focuses the **largest
///   video file** so one D-pad OK press starts playback immediately instead of
///   opening a subtitle file.
/// - Otherwise returns `0`.
int resolveTvInitialFocusIndex(List<FileEntry> entries) {
  if (entries.isEmpty) return 0;
  final hasSubDirs = entries.any((e) => e.isDir);
  if (hasSubDirs) return 0;

  var bestIdx = -1;
  var bestSize = -1;
  for (var i = 0; i < entries.length; i++) {
    final entry = entries[i];
    if (entry.fileType == FileType.video && entry.size >= bestSize) {
      bestSize = entry.size;
      bestIdx = i;
    }
  }
  return bestIdx >= 0 ? bestIdx : 0;
}

/// Strips leading fansub/release tags (`[ANi] `, `【字幕组】`, `(2024) `) and
/// decorative brackets/punctuation before classifying a title's index bucket.
String stripLeadingDecorations(String raw) {
  var s = raw.trim();
  final tagPrefix = RegExp(
    r'^(?:\[[^\]]+\]|【[^】]+】|「[^」]+」|『[^』]+』|\([^)]+\))\s*',
  );
  while (true) {
    final match = tagPrefix.firstMatch(s);
    if (match == null) break;
    final remainder = s.substring(match.end).trim();
    if (remainder.isEmpty) break;
    s = remainder;
  }
  var i = 0;
  const ignored = ' \t\r\n「」『』【】[]()《》〈〉"\'·•-+_~!@#\$%^&*.,:;';
  while (i < s.length && ignored.contains(s[i])) {
    i += 1;
  }
  return i < s.length ? s.substring(i) : s;
}

/// Classifies an entry name into a quick-index bucket:
/// - `'A'`..`'Z'` for Latin letters
/// - `'#'` for digits and symbols
/// - `'CJK'` for Chinese / Japanese / Korean titles
String initialBucketForName(String rawName) {
  final cleaned = stripLeadingDecorations(rawName);
  if (cleaned.isEmpty) return '#';
  final code = cleaned.codeUnitAt(0);
  if (code >= 0x41 && code <= 0x5A) {
    return String.fromCharCode(code);
  }
  if (code >= 0x61 && code <= 0x7A) {
    return String.fromCharCode(code - 32);
  }
  if (code >= 0x30 && code <= 0x39) {
    return '#';
  }
  // CJK Unified Ideographs, Hiragana, Katakana, Hangul Syllables.
  final isCjk =
      (code >= 0x4E00 && code <= 0x9FFF) ||
      (code >= 0x3400 && code <= 0x4DBF) ||
      (code >= 0x3040 && code <= 0x30FF) ||
      (code >= 0xAC00 && code <= 0xD7AF);
  return isCjk ? 'CJK' : '#';
}

/// Filters [entries] to those matching [bucket] (`'ALL'` returns all entries).
List<FileEntry> filterEntriesByBucket(List<FileEntry> entries, String bucket) {
  if (bucket == 'ALL' || bucket.isEmpty) return entries;
  return entries
      .where((e) => initialBucketForName(e.name) == bucket)
      .toList(growable: false);
}
