import 'package:orbis/src/rust/models.dart';
import 'package:orbis/core/l10n/app_strings.dart';

/// Quick-filter / jump buckets displayed in the TV large-directory index strip.
///
/// Chinese Hanzi and Japanese Kana are mapped to their natural `A`..`Z`
/// Pinyin / Hepburn Romaji buckets in Rust (`classifyEntryBuckets`), so only
/// digits and unclassifiable symbols remain in `#`.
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
];

const Set<String> _kSidecarArtworkNames = <String>{
  'folder.jpg',
  'folder.jpeg',
  'folder.png',
  'folder.webp',
  'folder.avif',
  'poster.jpg',
  'poster.jpeg',
  'poster.png',
  'poster.webp',
  'poster.avif',
  'cover.jpg',
  'cover.jpeg',
  'cover.png',
  'cover.webp',
  'cover.avif',
  'backdrop.jpg',
  'backdrop.jpeg',
  'backdrop.png',
  'backdrop.webp',
  'fanart.jpg',
  'fanart.jpeg',
  'fanart.png',
  'fanart.webp',
  'thumb.jpg',
  'thumb.jpeg',
  'thumb.png',
  'thumb.webp',
};

/// Returns `true` when [name] is a conventional folder/poster/backdrop sidecar
/// artwork image that should be hidden alongside video files in TV media-only
/// mode (while remaining visible in pure photo directories).
bool isTvSidecarArtworkName(String name) =>
    _kSidecarArtworkNames.contains(name.trim().toLowerCase());

/// Returns `true` when [entry] belongs to the TV media whitelist
/// (folders, video, audio, and images).
bool isTvMediaEntry(FileEntry entry) {
  if (entry.isDir) return true;
  return switch (entry.fileType) {
    FileType.directory ||
    FileType.video ||
    FileType.audio ||
    FileType.image => true,
    _ => false,
  };
}

/// Filters directory [entries] according to the TV media-only whitelist.
///
/// When [mediaOnly] is `true`:
/// - Keeps folders, video, audio, and image files.
/// - Hides non-media clutter (`.nfo`, `.ass`, `.srt`, `.txt`, `.xml`, archives).
/// - When the directory already contains at least one video file, hides
///   sidecar cover artwork (`folder.jpg`, `poster.jpg`, `fanart.jpg`, etc.) so
///   the TV grid stays focused on playable videos; pure photo directories keep
///   all images untouched.
List<FileEntry> filterTvMediaEntries(
  List<FileEntry> entries, {
  required bool mediaOnly,
}) {
  if (!mediaOnly || entries.isEmpty) return entries;
  final hasVideo = entries.any((e) => !e.isDir && e.fileType == FileType.video);
  return entries
      .where((e) {
        if (!isTvMediaEntry(e)) return false;
        if (hasVideo &&
            !e.isDir &&
            e.fileType == FileType.image &&
            isTvSidecarArtworkName(e.name)) {
          return false;
        }
        return true;
      })
      .toList(growable: false);
}

/// Appends the UI language query parameter (`?lang=zh` or `?lang=en`) to a
/// pairing URL so mobile browsers immediately match the TV's language.
String localizedTvPairingUrl(String rawUrl, {required bool isZh}) {
  final uri = Uri.tryParse(rawUrl);
  if (uri == null || !uri.hasScheme) return rawUrl;
  final params = Map<String, String>.from(uri.queryParameters);
  params['lang'] = AppStrings.l10nFor(isZh).en;
  return uri.replace(queryParameters: params).toString();
}

final RegExp _reTvTagPrefix = RegExp(
  r'^(?:\[[^\]]+\]|【[^】]+】|「[^」]+」|『[^』]+』|\([^)]+\))\s*',
);

/// Strips leading fansub/release tags (`[ANi] `, `【字幕组】`, `(2024) `) and
/// decorative brackets/punctuation before classifying a title's index bucket.
String stripLeadingDecorations(String raw) {
  var s = raw.trim();
  while (true) {
    final match = _reTvTagPrefix.firstMatch(s);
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

/// Lightweight Latin/digit fallback bucket classifier (used only when native
/// Pinyin/Romaji classification buckets are unavailable).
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
  return '#';
}

/// Filters [entries] using precomputed natural buckets from Rust
/// (`classifyEntryBuckets`). Falls back to [initialBucketForName] if
/// [buckets] length does not match [entries].
List<FileEntry> filterEntriesByNaturalBuckets(
  List<FileEntry> entries,
  List<String> buckets,
  String selectedBucket,
) {
  if (selectedBucket == 'ALL' || selectedBucket.isEmpty) return entries;
  if (buckets.length != entries.length) {
    return entries
        .where((e) => initialBucketForName(e.name) == selectedBucket)
        .toList(growable: false);
  }
  final out = <FileEntry>[];
  for (var i = 0; i < entries.length; i++) {
    if (buckets[i] == selectedBucket) {
      out.add(entries[i]);
    }
  }
  return out;
}

/// Formats a deep virtual path with middle-segment ellipsis so 10-foot TV
/// headers always keep the top root segment AND the full trailing folder name
/// visible (e.g. `/动画/…/Season 02`).
String formatMiddleEllipsisPath(String path, {int maxChars = 36}) {
  if (path.length <= maxChars) return path;
  final segments = path.split('/').where((s) => s.isNotEmpty).toList();
  if (segments.length <= 2) return path;
  final first = segments.first;
  final last = segments.last;
  final candidate = '/$first/…/$last';
  if (candidate.length <= maxChars || segments.length == 3) {
    return candidate;
  }
  return '/…/$last';
}
