import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/breadcrumb_bar.dart';
import 'package:orbis/features/browser/widgets/local_root_meta.dart';
import 'package:orbis/features/browser/widgets/orbis_dialogs.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/src/rust/models.dart';

/// Selected target storage and directory returned by [showOrbisDestinationPickerDialog].
class OrbisDestinationChoice {
  /// Creates a choice.
  const OrbisDestinationChoice({
    required this.serverId,
    required this.serverName,
    required this.dirPath,
  });

  /// Target server ID (`kLocalServerId` for local storage, or configured remote ID).
  final String serverId;

  /// Friendly display name of the target storage.
  final String serverName;

  /// Normalized target virtual directory path.
  final String dirPath;
}

/// Unified Orbis 2B frosted-glass folder-tree picker for Copy to… / Move to…
/// across **Local Storage**, **Current Site**, and **Other Configured Sites**.
///
/// Uses a scrollable 2-pane source rail + folder tree on wide Desktop screens
/// (supporting unlimited cloud sites and local drives without clipping), and a
/// compact frosted segmented + dropdown layout on Mobile screens.
Future<OrbisDestinationChoice?> showOrbisDestinationPickerDialog({
  required BuildContext context,
  required WidgetRef ref,
  required String currentServerId,
  required String currentPath,
  required bool isMove,
  bool pickAnyLocation = false,
  bool localOnly = false,
  String? titleOverride,
  String? confirmLabelOverride,
}) {
  return showDialog<OrbisDestinationChoice>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.42),
    builder: (_) => _OrbisDestinationPickerDialog(
      currentServerId: currentServerId,
      currentPath: currentPath,
      isMove: isMove,
      pickAnyLocation: pickAnyLocation,
      localOnly: localOnly,
      titleOverride: titleOverride,
      confirmLabelOverride: confirmLabelOverride,
    ),
  );
}

class _OrbisDestinationPickerDialog extends ConsumerStatefulWidget {
  const _OrbisDestinationPickerDialog({
    required this.currentServerId,
    required this.currentPath,
    required this.isMove,
    required this.pickAnyLocation,
    this.localOnly = false,
    this.titleOverride,
    this.confirmLabelOverride,
  });

  final String currentServerId;
  final String currentPath;
  final bool isMove;
  final bool pickAnyLocation;
  final bool localOnly;
  final String? titleOverride;
  final String? confirmLabelOverride;

  @override
  ConsumerState<_OrbisDestinationPickerDialog> createState() =>
      _OrbisDestinationPickerDialogState();
}

class _OrbisDestinationPickerDialogState
    extends ConsumerState<_OrbisDestinationPickerDialog> {
  final ScrollController _sourceScrollController = ScrollController();
  final ScrollController _folderScrollController = ScrollController();

  // Used on compact mobile layout: 0 = Local, 1 = Current Site, 2 = Cross-Site
  late int _scopeTab;
  late String _targetServerId;
  late String _targetPath;
  List<FileEntry> _folders = const <FileEntry>[];
  bool _hasLoadedLocation = false;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.localOnly) {
      final visibleRoots = ref.read(visibleLocalRootsProvider);
      final roots = visibleRoots.isNotEmpty
          ? visibleRoots.map((e) => e.root).toList(growable: false)
          : ref.read(localRootsProvider);
      _scopeTab = 0;
      _targetServerId = kLocalServerId;
      _targetPath = normalizeBoundaryPath(
        widget.currentServerId == kLocalServerId &&
                widget.currentPath.trim().isNotEmpty
            ? widget.currentPath.trim()
            : defaultRootPathForServer(
                serverId: kLocalServerId,
                localRoots: roots,
                isAndroid: ref.read(isAndroidHostProvider),
              ),
      );
      unawaited(
        _navigateTo(
          _targetServerId,
          _targetPath,
          isServerSwitch: true,
          notifyBeforeFetch: false,
        ),
      );
      return;
    }
    final isCurrentLocal = widget.currentServerId == kLocalServerId;
    final currentPerms = isCurrentLocal
        ? (ref
                  .read(
                    pathPermissionsProvider((
                      serverId: kLocalServerId,
                      path: widget.currentPath,
                    )),
                  )
                  .value ??
              defaultAccountPermissions)
        : (ref.read(serverPermissionsProvider(widget.currentServerId)).value ??
              defaultAccountPermissions);
    final canUseCurrent =
        widget.pickAnyLocation ||
        canAcceptTransferInto(
          srcServerId: widget.currentServerId,
          dstServerId: widget.currentServerId,
          isMove: widget.isMove,
          dstPerms: currentPerms,
        );
    if (isCurrentLocal) {
      _scopeTab = 0;
      _targetServerId = kLocalServerId;
      _targetPath = normalizeBoundaryPath(widget.currentPath);
    } else if (canUseCurrent) {
      _scopeTab = 1;
      _targetServerId = widget.currentServerId;
      _targetPath = normalizeBoundaryPath(widget.currentPath);
    } else {
      // Read-only source site (or no same-site copy/move permission): land
      // directly on Local Storage so the user can copy out without friction.
      final visibleRoots = ref.read(visibleLocalRootsProvider);
      final roots = visibleRoots.isNotEmpty
          ? visibleRoots.map((e) => e.root).toList(growable: false)
          : ref.read(localRootsProvider);
      _scopeTab = 0;
      _targetServerId = kLocalServerId;
      _targetPath = normalizeBoundaryPath(
        roots.isNotEmpty ? roots.first.path : '/',
      );
    }
    unawaited(
      _navigateTo(
        _targetServerId,
        _targetPath,
        isServerSwitch: true,
        notifyBeforeFetch: false,
      ),
    );
  }

  @override
  void dispose() {
    _sourceScrollController.dispose();
    _folderScrollController.dispose();
    super.dispose();
  }

  List<ServerConfig> _otherRemoteSites(List<ServerConfig> all) {
    return all
        .where((s) => s.id != widget.currentServerId)
        .toList(growable: false);
  }

  String _serverLabel(List<ServerConfig> servers, bool isZh) {
    if (_targetServerId == kLocalServerId) {
      return AppStrings.l10nFor(isZh).localStorage;
    }
    for (final s in servers) {
      if (s.id == _targetServerId) return s.name;
    }
    return _targetServerId;
  }

  int _loadGeneration = 0;

  int _scopeTabForServer(String serverId) {
    if (serverId == kLocalServerId) return 0;
    if (serverId == widget.currentServerId) return 1;
    return 2;
  }

  ServerType? _serverTypeFor(String serverId) {
    if (serverId == kLocalServerId) return null;
    final servers =
        ref.read(serverListProvider).value ?? const <ServerConfig>[];
    for (final s in servers) {
      if (s.id == serverId) return s.serverType;
    }
    return null;
  }

  Future<void> _navigateTo(
    String serverId,
    String path, {
    bool isServerSwitch = false,
    bool refresh = false,
    bool notifyBeforeFetch = true,
  }) async {
    final gen = ++_loadGeneration;
    final normTarget = normalizeBoundaryPath(path);
    final sameServer = serverId == _targetServerId;
    final keepCurrentListing =
        !isServerSwitch && sameServer && _hasLoadedLocation;

    if (notifyBeforeFetch) {
      setState(() {
        _loading = true;
        _error = null;
        if (!keepCurrentListing) {
          _targetServerId = serverId;
          _targetPath = normTarget;
          _folders = const <FileEntry>[];
          _hasLoadedLocation = false;
          _scopeTab = _scopeTabForServer(serverId);
        }
      });
    } else {
      _loading = true;
      _error = null;
      if (!keepCurrentListing) {
        _targetServerId = serverId;
        _targetPath = normTarget;
        _folders = const <FileEntry>[];
        _hasLoadedLocation = false;
        _scopeTab = _scopeTabForServer(serverId);
      }
    }

    try {
      final page = await ref
          .read(coreRepositoryProvider)
          .listDirectory(
            serverId: serverId,
            path: normTarget,
            page: 1,
            perPage: 200,
            refresh: refresh,
          );
      if (!mounted || gen != _loadGeneration) return;
      final dirs = page.entries.where((e) => e.isDir).toList(growable: false);
      final committedPath = normalizeBoundaryPath(page.path);
      final locationChanged =
          !keepCurrentListing ||
          committedPath != normalizeBoundaryPath(_targetPath);
      setState(() {
        _targetServerId = serverId;
        _targetPath = committedPath;
        _folders = dirs;
        _hasLoadedLocation = true;
        _loading = false;
        _error = null;
        _scopeTab = _scopeTabForServer(serverId);
      });
      if (locationChanged &&
          _folderScrollController.hasClients &&
          _folderScrollController.positions.length == 1) {
        _folderScrollController.jumpTo(0);
      }
    } catch (err) {
      if (!mounted || gen != _loadGeneration) return;
      final strings = ref.read(appStringsProvider);
      final baseError = formatCoreError(
        err,
        strings,
        serverType: _serverTypeFor(serverId),
      );
      final displayError =
          keepCurrentListing && normTarget != normalizeBoundaryPath(_targetPath)
          ? '${formatFailedTargetLabel(normTarget)}: $baseError'
          : baseError;
      setState(() {
        _error = displayError;
        if (!keepCurrentListing) {
          _folders = const <FileEntry>[];
          _hasLoadedLocation = false;
        }
        _loading = false;
      });
    }
  }

  void _selectLocation(String serverId, String path) {
    unawaited(
      _navigateTo(serverId, path, isServerSwitch: serverId != _targetServerId),
    );
  }

  void _switchTab(
    int tab,
    List<ServerConfig> servers,
    List<LocalRootEntry> roots,
  ) {
    if (tab == _scopeTab) return;
    if (tab == 0) {
      _selectLocation(
        kLocalServerId,
        roots.isNotEmpty ? roots.first.path : '/',
      );
    } else if (tab == 1) {
      _selectLocation(widget.currentServerId, widget.currentPath);
    } else {
      final others = _otherRemoteSites(servers);
      if (others.isEmpty) return;
      final preferred = others.firstWhere(
        (s) =>
            (ref.read(serverPermissionsProvider(s.id)).value ??
                    defaultAccountPermissions)
                .canWrite,
        orElse: () => others.first,
      );
      _selectLocation(preferred.id, '/');
    }
  }

  void _goUp() {
    final parent = resolveSafeParentPath(
      serverId: _targetServerId,
      currentPath: _targetPath,
      localRoots: ref.read(localRootsProvider),
      isAndroid: ref.read(isAndroidHostProvider),
    );
    if (parent == null) return;
    unawaited(_navigateTo(_targetServerId, parent));
  }

  Future<void> _createSubfolder() async {
    final strings = ref.read(appStringsProvider);
    final name = await showOrbisTextDialog(
      context: context,
      strings: strings,
      title: strings.newFolder,
      label: strings.l10n.newFolderName,
    );
    final trimmed = name?.trim() ?? '';
    if (trimmed.isEmpty || !mounted) return;
    final fullPath = _targetPath == '/' ? '/$trimmed' : '$_targetPath/$trimmed';
    try {
      await ref
          .read(coreRepositoryProvider)
          .createFolder(serverId: _targetServerId, path: fullPath);
      if (!mounted) return;
      await _navigateTo(_targetServerId, fullPath, refresh: true);
    } catch (err) {
      if (!mounted) return;
      setState(
        () => _error = formatCoreError(
          err,
          strings,
          serverType: _serverTypeFor(_targetServerId),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appStringsProvider);
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];
    final visibleRoots = ref.watch(visibleLocalRootsProvider);
    final roots = visibleRoots.isNotEmpty
        ? visibleRoots.map((e) => e.root).toList(growable: false)
        : ref.watch(localRootsProvider);
    final others = _otherRemoteSites(servers);
    final isCurrentLocal = widget.currentServerId == kLocalServerId;
    final serverName = _serverLabel(servers, strings.isZh);
    final targetPerms =
        ref
            .watch(
              pathPermissionsProvider((
                serverId: _targetServerId,
                path: _targetPath,
              )),
            )
            .value ??
        loadingReadOnlyPermissions;
    final hasTargetPermission = widget.localOnly
        ? targetPerms.canWrite
        : (widget.pickAnyLocation ||
              canAcceptTransferInto(
                srcServerId: widget.currentServerId,
                dstServerId: _targetServerId,
                isMove: widget.isMove,
                dstPerms: targetPerms,
              ));
    final canConfirm = hasTargetPermission && _hasLoadedLocation && !_loading;
    final canCreateSubfolder =
        targetPerms.canWrite && _hasLoadedLocation && !_loading;
    final sameSite = widget.currentServerId == _targetServerId;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isWide = screenWidth >= 680;

    return OrbisFrostedDialog(
      maxWidth: isWide ? 740 : 480,
      maxHeight: isWide ? 548 : 560,
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header
          Container(
            padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
            decoration: BoxDecoration(
              color: AppTheme.chromeSurface(
                context,
                lightAlpha: 0.62,
                darkAlpha: 0.58,
              ),
              border: Border(
                bottom: BorderSide(color: AppTheme.hairline(context)),
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    widget.localOnly
                        ? Icons.folder_copy_outlined
                        : widget.pickAnyLocation
                        ? Icons.home_outlined
                        : widget.isMove
                        ? Icons.drive_file_move_rounded
                        : Icons.file_copy_rounded,
                    size: 19,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.titleOverride ??
                            (widget.isMove
                                ? strings.l10n.moveToDestination
                                : strings.l10n.copyToDestination),
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        '$serverName · $_targetPath',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: strings.cancel,
                  visualDensity: VisualDensity.compact,
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded, size: 19),
                ),
              ],
            ),
          ),

          // Body
          Expanded(
            child: isWide
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        width: 232,
                        child: _buildWideSourceRail(
                          context,
                          strings,
                          servers,
                          roots,
                        ),
                      ),
                      VerticalDivider(
                        width: 1,
                        thickness: 1,
                        color: AppTheme.hairline(context),
                      ),
                      Expanded(
                        child: _buildFolderBrowserPane(
                          context,
                          strings: strings,
                          serverName: serverName,
                          targetPerms: targetPerms,
                          hasTargetPermission: hasTargetPermission,
                          canCreateSubfolder: canCreateSubfolder,
                          sameSite: sameSite,
                        ),
                      ),
                    ],
                  )
                : Padding(
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildCompactScopeHeader(
                          context,
                          strings: strings,
                          servers: servers,
                          others: others,
                          roots: roots,
                          isCurrentLocal: isCurrentLocal,
                        ),
                        const SizedBox(height: 8),
                        Expanded(
                          child: _buildFolderBrowserPane(
                            context,
                            strings: strings,
                            serverName: serverName,
                            targetPerms: targetPerms,
                            hasTargetPermission: hasTargetPermission,
                            canCreateSubfolder: canCreateSubfolder,
                            sameSite: sameSite,
                            padHorizontal: 0,
                          ),
                        ),
                      ],
                    ),
                  ),
          ),

          // Footer
          Container(
            padding: const EdgeInsets.fromLTRB(18, 12, 16, 14),
            decoration: BoxDecoration(
              color: AppTheme.chromeSurface(
                context,
                lightAlpha: 0.54,
                darkAlpha: 0.54,
              ),
              border: Border(
                top: BorderSide(color: AppTheme.hairline(context)),
              ),
            ),
            child: Row(
              children: [
                if (isWide)
                  Expanded(
                    child: Row(
                      children: [
                        Icon(
                          _targetServerId == kLocalServerId
                              ? Icons.storage_rounded
                              : Icons.cloud_outlined,
                          size: 15,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '${strings.l10n.target}: $serverName · $_targetPath',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  const Spacer(),
                const SizedBox(width: 10),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(strings.cancel),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: canConfirm
                      ? () => Navigator.of(context).pop(
                          OrbisDestinationChoice(
                            serverId: _targetServerId,
                            serverName: serverName,
                            dirPath: _targetPath,
                          ),
                        )
                      : null,
                  icon: Icon(
                    widget.localOnly || widget.pickAnyLocation
                        ? Icons.check_rounded
                        : widget.isMove
                        ? Icons.drive_file_move_rounded
                        : Icons.file_copy_rounded,
                    size: 16,
                  ),
                  label: Text(
                    widget.confirmLabelOverride ??
                        (widget.isMove
                            ? strings.l10n.moveHere
                            : strings.l10n.copyHere),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWideSourceRail(
    BuildContext context,
    AppStrings strings,
    List<ServerConfig> servers,
    List<LocalRootEntry> roots,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      color: AppTheme.chromeSurface(context, lightAlpha: 0.38, darkAlpha: 0.36),
      child: Scrollbar(
        controller: _sourceScrollController,
        thumbVisibility: true,
        child: ListView(
          controller: _sourceScrollController,
          padding: const EdgeInsets.fromLTRB(10, 12, 10, 12),
          children: [
            if (!widget.localOnly && servers.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
                child: Text(
                  strings.l10n.cloudSites,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              for (final s in servers) _buildSiteRailTile(context, strings, s),
            ],
            if (roots.isNotEmpty) ...[
              if (!widget.localOnly && servers.isNotEmpty)
                const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
                child: Text(
                  strings.l10n.localDrives,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              for (final root in roots)
                _buildLocalRailTile(context, strings, root),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSiteRailTile(
    BuildContext context,
    AppStrings strings,
    ServerConfig server,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final selected = _targetServerId == server.id;
    final isCurrent = server.id == widget.currentServerId;
    final perms =
        ref.watch(serverPermissionsProvider(server.id)).value ??
        defaultAccountPermissions;
    final proto = server.serverType == ServerType.openList
        ? 'OpenList'
        : 'WebDAV';
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Material(
        color: selected
            ? scheme.primary.withValues(alpha: 0.14)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          onTap: () =>
              _selectLocation(server.id, isCurrent ? widget.currentPath : '/'),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: selected
                ? BoxDecoration(
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                    border: Border.all(
                      color: scheme.primary.withValues(alpha: 0.3),
                    ),
                  )
                : null,
            child: Row(
              children: [
                Icon(
                  server.serverType == ServerType.openList
                      ? Icons.cloud_outlined
                      : Icons.dns_outlined,
                  size: 17,
                  color: selected ? scheme.primary : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              server.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontWeight: selected
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                              ),
                            ),
                          ),
                          if (isCurrent) ...[
                            const SizedBox(width: 4),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: scheme.primary.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                strings.l10n.here,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  fontSize: 10.5,
                                  color: scheme.primary,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 1),
                      Text(
                        !perms.canWrite
                            ? '$proto · ${strings.l10n.readOnly}'
                            : proto,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: !perms.canWrite
                              ? scheme.error.withValues(alpha: 0.85)
                              : scheme.onSurfaceVariant,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLocalRailTile(
    BuildContext context,
    AppStrings strings,
    LocalRootEntry root,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final normRoot = root.path.length > 1 && root.path.endsWith('/')
        ? root.path.substring(0, root.path.length - 1)
        : root.path;
    final selected =
        _targetServerId == kLocalServerId &&
        (normRoot == '/'
            ? _targetPath == '/'
            : (_targetPath == normRoot ||
                  _targetPath.startsWith('$normRoot/')));
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Material(
        color: selected
            ? scheme.primary.withValues(alpha: 0.14)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          onTap: () => _selectLocation(kLocalServerId, root.path),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: selected
                ? BoxDecoration(
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                    border: Border.all(
                      color: scheme.primary.withValues(alpha: 0.3),
                    ),
                  )
                : null,
            child: Row(
              children: [
                Icon(
                  localRootIcon(root.kind),
                  size: 17,
                  color: selected ? scheme.primary : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    localRootLabel(root, isZh: strings.isZh),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCompactScopeHeader(
    BuildContext context, {
    required AppStrings strings,
    required List<ServerConfig> servers,
    required List<ServerConfig> others,
    required List<LocalRootEntry> roots,
    required bool isCurrentLocal,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final options = widget.localOnly
        ? const <OrbisSegmentOption<int>>[]
        : <OrbisSegmentOption<int>>[
            OrbisSegmentOption<int>(
              value: 0,
              icon: Icons.storage_rounded,
              label: strings.l10n.local2,
            ),
            if (!isCurrentLocal)
              OrbisSegmentOption<int>(
                value: 1,
                icon: Icons.cloud_outlined,
                label: strings.l10n.current,
              ),
            if (others.isNotEmpty)
              OrbisSegmentOption<int>(
                value: 2,
                icon: Icons.swap_horiz_rounded,
                label: strings.l10n.crossSite,
              ),
          ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (options.length > 1)
          OrbisSegmentedPill<int>(
            options: options,
            selected: _scopeTab,
            compact: true,
            onChanged: (tab) => _switchTab(tab, servers, roots),
          ),
        if (_scopeTab == 0 && roots.isNotEmpty) ...[
          const SizedBox(height: 8),
          SizedBox(
            height:
                (40 *
                        MediaQuery.textScalerOf(context)
                            .scale(1.0)
                            .clamp(1.0, 2.0))
                    .clamp(40.0, 64.0),
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: roots.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (_, idx) {
                final r = roots[idx];
                final normRoot = r.path.length > 1 && r.path.endsWith('/')
                    ? r.path.substring(0, r.path.length - 1)
                    : r.path;
                final active =
                    _targetServerId == kLocalServerId &&
                    (normRoot == '/'
                        ? _targetPath == '/'
                        : (_targetPath == normRoot ||
                              _targetPath.startsWith('$normRoot/')));
                return Semantics(
                  button: true,
                  selected: active,
                  child: Material(
                    color: active
                        ? scheme.primary.withValues(alpha: 0.16)
                        : AppTheme.panelSurface(context),
                    borderRadius: BorderRadius.circular(999),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(999),
                      onTap: () => _selectLocation(kLocalServerId, r.path),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: active
                                ? scheme.primary.withValues(alpha: 0.45)
                                : AppTheme.hairline(context),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              localRootIcon(r.kind),
                              size: 14,
                              color: active
                                  ? scheme.primary
                                  : scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              localRootLabel(r, isZh: strings.isZh),
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(
                                    color: active
                                        ? scheme.primary
                                        : scheme.onSurface,
                                    fontWeight: active
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                  ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
        if (_scopeTab == 2 && others.isNotEmpty) ...[
          const SizedBox(height: 8),
          OrbisFrostedDropdown<String>(
            expand: true,
            value: others.any((s) => s.id == _targetServerId)
                ? _targetServerId
                : others.first.id,
            items: [
              for (final s in others)
                OrbisDropdownItem<String>(
                  value: s.id,
                  label: s.name,
                  subtitle: () {
                    final p =
                        ref.watch(serverPermissionsProvider(s.id)).value ??
                        defaultAccountPermissions;
                    final proto = s.serverType == ServerType.openList
                        ? 'OpenList'
                        : 'WebDAV';
                    return !p.canWrite
                        ? '$proto · ${strings.l10n.readOnly}'
                        : proto;
                  }(),
                  icon: s.serverType == ServerType.openList
                      ? Icons.cloud_outlined
                      : Icons.dns_outlined,
                ),
            ],
            onChanged: (id) => _selectLocation(id, '/'),
          ),
        ],
      ],
    );
  }

  Widget _buildFolderBrowserPane(
    BuildContext context, {
    required AppStrings strings,
    required String serverName,
    required AccountPermissions targetPerms,
    required bool hasTargetPermission,
    required bool canCreateSubfolder,
    required bool sameSite,
    double padHorizontal = 14,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final needsAndroidAllFiles =
        widget.localOnly &&
        ref.watch(isAndroidHostProvider) &&
        ref.watch(allFilesPermissionProvider).value == false;
    return Padding(
      padding: EdgeInsets.fromLTRB(padHorizontal, 12, padHorizontal, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: AppTheme.panelSurface(context).withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(AppTheme.radiusMd),
              border: Border.all(color: AppTheme.hairline(context)),
            ),
            child: Row(
              children: [
                IconButton(
                  tooltip: strings.backToParent,
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  onPressed:
                      isAtEffectiveRootPath(
                        serverId: _targetServerId,
                        currentPath: _targetPath,
                        localRoots: ref.watch(localRootsProvider),
                        isAndroid: ref.watch(isAndroidHostProvider),
                      )
                      ? null
                      : _goUp,
                  icon: const Icon(Icons.arrow_upward_rounded),
                ),
                Expanded(
                  child: () {
                    final crumbParts = resolveBreadcrumbParts(
                      serverId: _targetServerId,
                      currentPath: _targetPath,
                      localRoots: ref.watch(localRootsProvider),
                      isAndroid: ref.watch(isAndroidHostProvider),
                      isZh: strings.isZh,
                    );
                    final displayPath = crumbParts.relativeSegments.isEmpty
                        ? '/'
                        : '/${crumbParts.relativeSegments.join('/')}';
                    return BreadcrumbBar(
                      path: displayPath,
                      rootLabel: crumbParts.rootLabel ?? serverName,
                      compact: true,
                      allowEdit: false,
                      onNavigate: (nextRelPath) {
                        final relSegs = nextRelPath
                            .split('/')
                            .where((s) => s.isNotEmpty)
                            .toList(growable: false);
                        final nextPath = joinBreadcrumbTarget(
                          crumbParts.rootPath,
                          relSegs,
                        );
                        unawaited(_navigateTo(_targetServerId, nextPath));
                      },
                    );
                  }(),
                ),
                IconButton(
                  tooltip: strings.refresh,
                  visualDensity: VisualDensity.compact,
                  iconSize: 17,
                  onPressed: () => unawaited(
                    _navigateTo(
                      _targetServerId,
                      _targetPath,
                      isServerSwitch: !_hasLoadedLocation,
                      refresh: true,
                    ),
                  ),
                  icon: const Icon(Icons.refresh_rounded),
                ),
                if (!widget.pickAnyLocation)
                  IconButton(
                    tooltip: (!_hasLoadedLocation || targetPerms.canWrite)
                        ? strings.newFolder
                        : (strings.l10n.readOnlyDestination),
                    visualDensity: VisualDensity.compact,
                    iconSize: 18,
                    onPressed: canCreateSubfolder ? _createSubfolder : null,
                    icon: const Icon(Icons.create_new_folder_outlined),
                  ),
              ],
            ),
          ),
          if (needsAndroidAllFiles ||
              (_hasLoadedLocation && !hasTargetPermission)) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: scheme.errorContainer.withValues(alpha: 0.78),
                borderRadius: BorderRadius.circular(AppTheme.radiusMd),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.lock_outline_rounded,
                    size: 16,
                    color: scheme.onErrorContainer,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      needsAndroidAllFiles
                          ? strings.l10n.downloadDirNeedAllFilesNotice
                          : sameSite && !widget.isMove && !targetPerms.canCopy
                          ? (strings.l10n.noSameSiteCopyPermission)
                          : (strings.l10n.destinationIsReadOnlyChoose),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onErrorContainer,
                      ),
                    ),
                  ),
                  if (needsAndroidAllFiles) ...[
                    const SizedBox(width: 8),
                    TextButton(
                      onPressed: () async {
                        final granted = await ref
                            .read(allFilesPermissionProvider.notifier)
                            .request();
                        if (granted && mounted) {
                          await _navigateTo(
                            _targetServerId,
                            _targetPath,
                            isServerSwitch: true,
                            refresh: true,
                          );
                        }
                      },
                      child: Text(
                        strings.l10n.grantAllFilesAccess,
                        style: TextStyle(color: scheme.onErrorContainer),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
          if (_hasLoadedLocation && _error != null) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
              decoration: BoxDecoration(
                color: scheme.errorContainer.withValues(alpha: 0.85),
                borderRadius: BorderRadius.circular(AppTheme.radiusMd),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.error_outline_rounded,
                    size: 16,
                    color: scheme.onErrorContainer,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _error!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onErrorContainer,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: strings.cancel,
                    visualDensity: VisualDensity.compact,
                    iconSize: 16,
                    onPressed: () => setState(() => _error = null),
                    icon: Icon(
                      Icons.close_rounded,
                      color: scheme.onErrorContainer,
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 8),
          Expanded(
            child: !_hasLoadedLocation
                ? (_loading
                      ? const Center(child: CircularProgressIndicator())
                      : _error != null
                      ? Center(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.error_outline_rounded,
                                  size: 34,
                                  color: scheme.error,
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  _error!,
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: scheme.error,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                OutlinedButton.icon(
                                  onPressed: () => unawaited(
                                    _navigateTo(
                                      _targetServerId,
                                      _targetPath,
                                      isServerSwitch: true,
                                      refresh: true,
                                    ),
                                  ),
                                  icon: const Icon(
                                    Icons.refresh_rounded,
                                    size: 16,
                                  ),
                                  label: Text(strings.l10n.retry),
                                ),
                              ],
                            ),
                          ),
                        )
                      : const SizedBox.shrink())
                : Stack(
                    fit: StackFit.expand,
                    children: [
                      _folders.isEmpty
                          ? Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.folder_open_rounded,
                                    size: 36,
                                    color: scheme.onSurfaceVariant.withValues(
                                      alpha: 0.5,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    strings.l10n.noSubfoldersHereYouCan,
                                    textAlign: TextAlign.center,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : Scrollbar(
                              controller: _folderScrollController,
                              thumbVisibility: true,
                              child: ListView.builder(
                                controller: _folderScrollController,
                                itemCount: _folders.length,
                                itemExtent: 46,
                                itemBuilder: (ctx, index) {
                                  final dir = _folders[index];
                                  return Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 2,
                                    ),
                                    child: Material(
                                      color: Colors.transparent,
                                      borderRadius: BorderRadius.circular(
                                        AppTheme.radiusMd,
                                      ),
                                      child: InkWell(
                                        borderRadius: BorderRadius.circular(
                                          AppTheme.radiusMd,
                                        ),
                                        hoverColor: scheme.primary.withValues(
                                          alpha: 0.07,
                                        ),
                                        onTap: () => unawaited(
                                          _navigateTo(
                                            _targetServerId,
                                            dir.path,
                                          ),
                                        ),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                          ),
                                          child: Row(
                                            children: [
                                              Container(
                                                width: 28,
                                                height: 28,
                                                decoration: BoxDecoration(
                                                  color: const Color(0xFFE5A42B)
                                                      .withValues(alpha: 0.14),
                                                  borderRadius:
                                                      BorderRadius.circular(8),
                                                ),
                                                child: const Icon(
                                                  Icons.folder_rounded,
                                                  size: 17,
                                                  color: Color(0xFFE5A42B),
                                                ),
                                              ),
                                              const SizedBox(width: 10),
                                              Expanded(
                                                child: Text(
                                                  dir.name,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: theme
                                                      .textTheme
                                                      .bodyMedium
                                                      ?.copyWith(
                                                        fontWeight:
                                                            FontWeight.w500,
                                                      ),
                                                ),
                                              ),
                                              Icon(
                                                Icons.chevron_right_rounded,
                                                size: 18,
                                                color: scheme.onSurfaceVariant,
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                      if (_loading)
                        const Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: IgnorePointer(
                            child: LinearProgressIndicator(minHeight: 2),
                          ),
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
