import 'package:orbis/core/platform/local_root_meta.dart';
import 'package:orbis/core/platform/path_normalizer.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

export 'package:orbis/core/platform/path_normalizer.dart';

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
/// hiding Android `/storage/emulated/0` noise in favor of a localized storage label.
({String rootPath, String? rootLabel, List<String> relativeSegments})
resolveBreadcrumbParts({
  required String? serverId,
  required String currentPath,
  required List<LocalRootEntry> localRoots,
  required bool isAndroid,
  required AppLocalizations l10n,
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
      rootLabel = localRootLabel(matching, l10n);
    } else if (rootPath == kAndroidInternalStorageRoot) {
      rootLabel = l10n.localRootInternalStorage;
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

/// If [currentPath] equals or resides inside any directory in [removedDirs]
/// (strictly excluding `'/'`), returns the safe parent directory clamped to
/// the effective root for [serverId]; otherwise returns `null`.
String? resolveClampedParentIfInsideRemovedDirs({
  required String serverId,
  required String currentPath,
  required Iterable<String> removedDirs,
  required List<LocalRootEntry> localRoots,
  required bool isAndroid,
  required bool caseInsensitive,
}) {
  if (removedDirs.isEmpty) return null;
  final matchingRemoved = findShallowestRemovedDir(
    currentPath,
    removedDirs,
    caseInsensitive: caseInsensitive,
  );
  if (matchingRemoved == null) return null;
  return resolveSafeParentPath(
        serverId: serverId,
        currentPath: matchingRemoved,
        localRoots: localRoots,
        isAndroid: isAndroid,
      ) ??
      resolveEffectiveRootPath(
        serverId: serverId,
        currentPath: matchingRemoved,
        localRoots: localRoots,
        isAndroid: isAndroid,
      );
}
