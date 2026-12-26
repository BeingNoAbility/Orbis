import 'dart:io';

import 'package:flutter/foundation.dart';

/// Default Android shared internal storage root path.
const String kAndroidInternalStorageRoot = '/storage/emulated/0';

/// Virtual prefix representing Windows UNC network shares (`\\server\share\...`).
const String kUncVirtualPrefix = '/__unc__/';

/// Returns `true` when [name] is a valid single-segment file or folder basename.
bool isValidEntryName(String name) {
  if (name.isEmpty ||
      name == '.' ||
      name == '..' ||
      name.contains('/') ||
      name.contains('\\') ||
      name.contains('\u0000')) {
    return false;
  }
  return true;
}

/// Validates a single-segment file or folder basename, throwing [ArgumentError]
/// on `""`, `"."`, `".."`, path separators (`/` or `\`), or embedded NUL bytes.
String validateEntryName(String name) {
  if (!isValidEntryName(name)) {
    throw ArgumentError.value(name, 'name', 'Invalid file or folder name');
  }
  return name;
}

String _trimOuterAroundSeparators(String raw) {
  final leadingTrimmed = raw.trimLeft();
  final afterLead =
      (leadingTrimmed.startsWith('/') || leadingTrimmed.startsWith('\\'))
      ? leadingTrimmed
      : raw;
  final trailingTrimmed = afterLead.trimRight();
  if (trailingTrimmed.endsWith('/') || trailingTrimmed.endsWith('\\')) {
    return trailingTrimmed;
  }
  return afterLead;
}

/// Layer-1 protocol-agnostic virtual path validator & normalizer.
///
/// Mirrors `rust/src/models/paths.rs::validate_virtual_path`:
/// - Rejects embedded NUL (`\u0000`) bytes with [ArgumentError].
/// - Normalizes `\` to `/`, collapses repeated slashes, resolves `.` and `..`
///   clamped at `/`.
/// - Strips outer whitespace ONLY outside leading/trailing slashes, preserving
///   intentional edge spaces inside filename segments.
/// - Never rewrites Android aliases (`/sdcard`, `/storage/self/primary`), since
///   remote servers may legitimately contain those directory names.
String normalizeVirtualPath(String raw) {
  if (raw.contains('\u0000')) {
    throw ArgumentError.value(
      raw,
      'raw',
      'Virtual path must not contain NUL bytes',
    );
  }
  final replaced = raw.replaceAll('\\', '/');
  if (replaced.trim().isEmpty) return '/';

  var slice = replaced;
  final trimmedStart = slice.trimLeft();
  if (trimmedStart.startsWith('/')) {
    slice = trimmedStart;
  }
  final trimmedEnd = slice.trimRight();
  if (trimmedEnd.endsWith('/')) {
    slice = trimmedEnd;
  }

  final stack = <String>[];
  for (final seg in slice.split('/')) {
    if (seg.isEmpty || seg == '.') continue;
    if (seg == '..') {
      if (stack.isNotEmpty) stack.removeLast();
      continue;
    }
    stack.add(seg);
  }
  return stack.isEmpty ? '/' : '/${stack.join('/')}';
}

bool _isWindowsDriveSegment(String segment) {
  if (segment.length != 2) return false;
  final code = segment.codeUnitAt(0);
  final isAlpha =
      (code >= 0x41 && code <= 0x5A) || (code >= 0x61 && code <= 0x7A);
  return isAlpha && segment.codeUnitAt(1) == 0x3A;
}

String? _stripUncDevicePrefix(String raw) {
  const prefix = r'\\?\UNC\';
  if (raw.length >= prefix.length &&
      raw.substring(0, prefix.length).toUpperCase() == prefix) {
    return raw.substring(prefix.length);
  }
  return null;
}

String _stripLeadingSeparators(String raw) {
  var i = 0;
  while (i < raw.length && (raw[i] == '\\' || raw[i] == '/')) {
    i += 1;
  }
  return raw.substring(i);
}

String _normalizeUncTail(String tail) {
  final unified = tail.replaceAll('\\', '/');
  final segments = unified
      .split('/')
      .where((s) => s.isNotEmpty)
      .toList(growable: false);
  if (segments.isEmpty) return '/';
  final host = segments.first;
  if (host == '.' || host == '..') return '/';
  if (segments.length == 1) return '$kUncVirtualPrefix$host';
  final share = segments[1];
  if (share == '.' || share == '..') return '$kUncVirtualPrefix$host';

  final rel = <String>[];
  for (var i = 2; i < segments.length; i++) {
    final seg = segments[i];
    if (seg.isEmpty || seg == '.') continue;
    if (seg == '..') {
      if (rel.isNotEmpty) rel.removeLast();
      continue;
    }
    rel.add(seg);
  }
  if (rel.isEmpty) return '$kUncVirtualPrefix$host/$share';
  return '$kUncVirtualPrefix$host/$share/${rel.join('/')}';
}

String _normalizeNonUncLocal(String candidate, {required bool isAndroid}) {
  if (candidate.trim().isEmpty) return '/';
  final unified = _trimOuterAroundSeparators(candidate).replaceAll('\\', '/');
  final parts = unified
      .split('/')
      .where((s) => s.isNotEmpty)
      .toList(growable: false);
  if (parts.isNotEmpty && _isWindowsDriveSegment(parts.first)) {
    final drive = parts.first;
    final rel = <String>[];
    for (var i = 1; i < parts.length; i++) {
      final seg = parts[i];
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (rel.isNotEmpty) rel.removeLast();
        continue;
      }
      rel.add(seg);
    }
    return rel.isEmpty ? '/$drive' : '/$drive/${rel.join('/')}';
  }

  final norm = normalizeVirtualPath(unified);
  if (isAndroid) {
    if (norm == '/sdcard') return kAndroidInternalStorageRoot;
    if (norm.startsWith('/sdcard/')) {
      return '$kAndroidInternalStorageRoot${norm.substring('/sdcard'.length)}';
    }
    if (norm == '/storage/self/primary') return kAndroidInternalStorageRoot;
    if (norm.startsWith('/storage/self/primary/')) {
      return '$kAndroidInternalStorageRoot'
          '${norm.substring('/storage/self/primary'.length)}';
    }
  }
  return norm;
}

/// Layer-2 canonical local filesystem path normalizer.
///
/// Mirrors `rust/src/storage/local/paths.rs::validate_local_virtual_path_for_platform`:
/// - Rejects embedded NUL (`\u0000`) bytes with [ArgumentError].
/// - Preserves Windows UNC (`\\server\share\...`, `\\?\UNC\...`, `/__unc__/...`)
///   with `..` clamped at the share root (`/__unc__/server/share`).
/// - Preserves Windows drive-letter casing (`C:\...`, `\\?\C:\...`, `/C:/...`)
///   with `..` clamped at the drive root (`/[A-Za-z]:`).
/// - On Android (`isAndroid == true`), maps `/sdcard` and `/storage/self/primary`
///   to `/storage/emulated/0` on segment boundaries only.
String normalizeLocalVirtualPath(String raw, {bool? isAndroid}) {
  if (raw.contains('\u0000')) {
    throw ArgumentError.value(
      raw,
      'raw',
      'Local path must not contain NUL bytes',
    );
  }
  if (raw.trim().isEmpty) return '/';

  final android = isAndroid ?? (!kIsWeb && Platform.isAndroid);
  final cleaned = _trimOuterAroundSeparators(raw);

  final uncDeviceTail = _stripUncDevicePrefix(cleaned);
  if (uncDeviceTail != null) {
    return _normalizeUncTail(_stripLeadingSeparators(uncDeviceTail));
  }
  if (cleaned.startsWith(r'\\?\')) {
    return _normalizeNonUncLocal(cleaned.substring(4), isAndroid: android);
  }
  if (cleaned.startsWith(r'\\')) {
    return _normalizeUncTail(_stripLeadingSeparators(cleaned.substring(2)));
  }
  final unified = cleaned.replaceAll('\\', '/');
  if (unified.startsWith(kUncVirtualPrefix)) {
    return _normalizeUncTail(unified.substring(kUncVirtualPrefix.length));
  }
  if (unified == '/__unc__') {
    return '/';
  }
  return _normalizeNonUncLocal(cleaned, isAndroid: android);
}

/// Lossless UI boundary normalizer built on [normalizeLocalVirtualPath].
///
/// Always maps Android `/sdcard` and `/storage/self/primary` aliases so boundary
/// comparisons stay consistent across host platforms and headless tests.
String normalizeBoundaryPath(String raw) {
  final safeRaw = raw.contains('\u0000') ? raw.replaceAll('\u0000', '') : raw;
  return normalizeLocalVirtualPath(safeRaw, isAndroid: true);
}

/// Optional test hook overriding Windows/macOS/iOS/Android local
/// case-insensitivity detection across core notifiers and undo controllers.
bool? caseInsensitiveLocalPathOverride;

/// True when the host OS uses case-insensitive local storage volumes
/// (Windows NTFS, macOS/iOS APFS, Android `/storage/`).
bool isCaseInsensitiveLocalPlatform() {
  final override = caseInsensitiveLocalPathOverride;
  if (override != null) return override;
  return !kIsWeb &&
      (Platform.isWindows ||
          Platform.isMacOS ||
          Platform.isIOS ||
          Platform.isAndroid);
}

/// True when [path] equals [root] or sits inside [root] on a path-segment boundary.
bool isPathWithinBoundary(String path, String root) {
  final normPath = normalizeBoundaryPath(path);
  final normRoot = normalizeBoundaryPath(root);
  if (normRoot == '/') return true;
  return normPath == normRoot || normPath.startsWith('$normRoot/');
}

/// True when [path] equals [targetDir] or resides inside [targetDir] on a
/// path-segment boundary. Strictly returns `false` when [targetDir] is `'/'`
/// so root-level mutations never treat the entire filesystem as removed or
/// relocated.
bool isSameOrInsideStrictDir(
  String path,
  String targetDir, {
  required bool caseInsensitive,
}) {
  final normPath = normalizeBoundaryPath(path);
  final normTarget = normalizeBoundaryPath(targetDir);
  if (normTarget == '/') return false;
  final pathSegs = normPath.split('/').where((s) => s.isNotEmpty).toList();
  final targetSegs = normTarget.split('/').where((s) => s.isNotEmpty).toList();
  if (targetSegs.isEmpty || pathSegs.length < targetSegs.length) return false;
  for (var i = 0; i < targetSegs.length; i += 1) {
    final matches = caseInsensitive
        ? pathSegs[i].toLowerCase() == targetSegs[i].toLowerCase()
        : pathSegs[i] == targetSegs[i];
    if (!matches) return false;
  }
  return true;
}

/// Returns the shallowest directory in [removedDirs] containing [path] (strictly
/// excluding `'/'`), preserving the prefix casing from [path] so case-insensitive
/// Windows paths like `/C:/Foo/Bar` matched by `/c:/foo` clamp cleanly to `/C:`.
String? findShallowestRemovedDir(
  String path,
  Iterable<String> removedDirs, {
  required bool caseInsensitive,
}) {
  final normPath = normalizeBoundaryPath(path);
  String? shallowest;
  var shallowestSegCount = 0;
  for (final removed in removedDirs) {
    final normRemoved = normalizeBoundaryPath(removed);
    if (!isSameOrInsideStrictDir(
      normPath,
      normRemoved,
      caseInsensitive: caseInsensitive,
    )) {
      continue;
    }
    final segCount = normRemoved.split('/').where((s) => s.isNotEmpty).length;
    if (shallowest == null || segCount < shallowestSegCount) {
      shallowest = normRemoved;
      shallowestSegCount = segCount;
    }
  }
  if (shallowest == null) return null;
  if (!caseInsensitive) return shallowest;
  final pathSegs = normPath.split('/').where((s) => s.isNotEmpty).toList();
  if (pathSegs.length < shallowestSegCount || shallowestSegCount <= 0) {
    return shallowest;
  }
  return '/${pathSegs.sublist(0, shallowestSegCount).join('/')}';
}
