import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/browser/widgets/local_root_meta.dart';
import 'package:orbis/src/rust/models.dart';

/// Default Android shared internal storage root path.
const String kAndroidInternalStorageRoot = '/storage/emulated/0';

/// Collapses backslashes, redundant slashes, `.` / `..` traversal segments,
/// trailing slashes (except `/`), and Android `/sdcard` / `/storage/self/primary`
/// symlink aliases into canonical `/storage/emulated/0` form.
String normalizeBoundaryPath(String raw) {
  final replaced = raw.trim().replaceAll('\\', '/');
  final stack = <String>[];
  for (final seg in replaced.split('/')) {
    if (seg.isEmpty || seg == '.') continue;
    if (seg == '..') {
      if (stack.isNotEmpty) {
        stack.removeLast();
      }
      continue;
    }
    stack.add(seg);
  }
  if (stack.isEmpty) return '/';
  final joined = '/${stack.join('/')}';
  if (joined == '/sdcard') {
    return kAndroidInternalStorageRoot;
  }
  if (joined.startsWith('/sdcard/')) {
    return '$kAndroidInternalStorageRoot${joined.substring('/sdcard'.length)}';
  }
  if (joined == '/storage/self/primary') {
    return kAndroidInternalStorageRoot;
  }
  if (joined.startsWith('/storage/self/primary/')) {
    return '$kAndroidInternalStorageRoot${joined.substring('/storage/self/primary'.length)}';
  }
  return joined;
}

/// True when [path] equals [root] or sits inside [root] on a path-segment boundary.
bool isPathWithinBoundary(String path, String root) {
  final normPath = normalizeBoundaryPath(path);
  final normRoot = normalizeBoundaryPath(root);
  if (normRoot == '/') return true;
  return normPath == normRoot || normPath.startsWith('$normRoot/');
}

/// Returns Android local volume roots (Internal Storage + removable SD/USB volumes)
/// sorted deepest-first so prefix matching picks the most specific volume.
List<String> androidVolumeRoots(List<LocalRootEntry> localRoots) {
  final set = <String>{kAndroidInternalStorageRoot};
  for (final root in localRoots) {
    if (root.kind == 'drive' || root.kind == 'volume') {
      final norm = normalizeBoundaryPath(root.path);
      if (norm != '/' && norm != '/storage' && norm != '/storage/emulated') {
        set.add(norm);
      }
    }
  }
  final list = set.toList()..sort((a, b) => b.length.compareTo(a.length));
  return list;
}

/// Primary local root entry point when entering host local storage without an explicit path.
String defaultRootPathForServer({
  required String serverId,
  required List<LocalRootEntry> localRoots,
  required bool isAndroid,
}) {
  if (serverId != kLocalServerId) return '/';
  if (isAndroid) {
    for (final root in localRoots) {
      if (root.kind == 'drive') {
        return normalizeBoundaryPath(root.path);
      }
    }
    return kAndroidInternalStorageRoot;
  }
  if (localRoots.isNotEmpty) {
    return normalizeBoundaryPath(localRoots.first.path);
  }
  return '/';
}

/// Resolves the logical root ceiling for `(serverId, currentPath)`.
///
/// - Remote sites (`OpenList` / `WebDAV`) always root at `'/'`.
/// - Non-rooted Android local storage roots at `/storage/emulated/0` (or the
///   active external volume `/storage/<UUID>`) so navigating Up never escapes
///   into unreadable `/storage/emulated`, `/storage`, or `/`.
/// - Desktop local storage keeps `'/'` (drive list on Windows; filesystem root on Unix).
String resolveEffectiveRootPath({
  required String? serverId,
  required String currentPath,
  required List<LocalRootEntry> localRoots,
  required bool isAndroid,
}) {
  if (serverId != kLocalServerId || !isAndroid) {
    return '/';
  }
  final norm = normalizeBoundaryPath(currentPath);
  final volumes = androidVolumeRoots(localRoots);
  for (final vol in volumes) {
    if (isPathWithinBoundary(norm, vol)) {
      return vol;
    }
  }
  if (norm == '/' || norm == '/storage' || norm == '/storage/emulated') {
    return defaultRootPathForServer(
      serverId: kLocalServerId,
      localRoots: localRoots,
      isAndroid: true,
    );
  }
  return '/';
}

/// True when [currentPath] is already at (or above) its logical root ceiling.
bool isAtEffectiveRootPath({
  required String? serverId,
  required String currentPath,
  required List<LocalRootEntry> localRoots,
  required bool isAndroid,
}) {
  final norm = normalizeBoundaryPath(currentPath);
  if (serverId != kLocalServerId || !isAndroid) {
    return norm == '/';
  }
  if (norm == '/' || norm == '/storage' || norm == '/storage/emulated') {
    return true;
  }
  final effectiveRoot = resolveEffectiveRootPath(
    serverId: serverId,
    currentPath: norm,
    localRoots: localRoots,
    isAndroid: true,
  );
  return norm == effectiveRoot;
}

/// Returns the safe parent directory path, or `null` when already at the logical root.
String? resolveSafeParentPath({
  required String? serverId,
  required String currentPath,
  required List<LocalRootEntry> localRoots,
  required bool isAndroid,
}) {
  if (isAtEffectiveRootPath(
    serverId: serverId,
    currentPath: currentPath,
    localRoots: localRoots,
    isAndroid: isAndroid,
  )) {
    return null;
  }
  final norm = normalizeBoundaryPath(currentPath);
  final effectiveRoot = resolveEffectiveRootPath(
    serverId: serverId,
    currentPath: norm,
    localRoots: localRoots,
    isAndroid: isAndroid,
  );
  final segments = norm
      .split('/')
      .where((s) => s.isNotEmpty)
      .toList(growable: true);
  if (segments.isEmpty) return null;
  segments.removeLast();
  final parent = segments.isEmpty ? '/' : '/${segments.join('/')}';
  if (effectiveRoot != '/' && !isPathWithinBoundary(parent, effectiveRoot)) {
    return effectiveRoot;
  }
  return parent;
}

/// Decomposes [currentPath] into a root chip + relative segments for breadcrumbs,
/// hiding Android `/storage/emulated/0` noise in favor of `内部存储 > Download > ...`.
({String rootPath, String? rootLabel, List<String> relativeSegments})
resolveBreadcrumbParts({
  required String? serverId,
  required String currentPath,
  required List<LocalRootEntry> localRoots,
  required bool isAndroid,
  required bool isZh,
}) {
  final norm = normalizeBoundaryPath(currentPath);
  final rootPath = resolveEffectiveRootPath(
    serverId: serverId,
    currentPath: norm,
    localRoots: localRoots,
    isAndroid: isAndroid,
  );
  String? rootLabel;
  if (serverId == kLocalServerId && isAndroid && rootPath != '/') {
    final matching = localRoots
        .where((r) => normalizeBoundaryPath(r.path) == rootPath)
        .firstOrNull;
    if (matching != null) {
      rootLabel = localRootLabel(matching, isZh: isZh);
    } else if (rootPath == kAndroidInternalStorageRoot) {
      rootLabel = isZh ? '本机内部存储' : 'Internal Storage';
    } else {
      final parts = rootPath.split('/').where((s) => s.isNotEmpty).toList();
      rootLabel = parts.isNotEmpty ? parts.last : rootPath;
    }
  }
  if (norm == rootPath ||
      (serverId == kLocalServerId &&
          isAndroid &&
          (norm == '/' || norm == '/storage' || norm == '/storage/emulated'))) {
    return (
      rootPath: rootPath,
      rootLabel: rootLabel,
      relativeSegments: const <String>[],
    );
  }
  final relativeRaw = rootPath == '/'
      ? norm
      : (norm.startsWith('$rootPath/')
            ? norm.substring(rootPath.length)
            : norm);
  final relativeSegments = relativeRaw
      .split('/')
      .where((s) => s.isNotEmpty)
      .toList(growable: false);
  return (
    rootPath: rootPath,
    rootLabel: rootLabel,
    relativeSegments: relativeSegments,
  );
}

/// Joins [rootPath] and [relativeSegments] cleanly into a normalized absolute path.
String joinBreadcrumbTarget(String rootPath, List<String> relativeSegments) {
  final normRoot = normalizeBoundaryPath(rootPath);
  if (relativeSegments.isEmpty) return normRoot;
  final suffix = relativeSegments.join('/');
  return normRoot == '/' ? '/$suffix' : '$normRoot/$suffix';
}
