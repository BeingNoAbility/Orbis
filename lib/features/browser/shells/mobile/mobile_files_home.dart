import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/local_root_meta.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/features/browser/widgets/storage_capacity_bar.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/src/rust/models.dart';

/// True root Home view of the Mobile **Files** bottom tab:
/// - Always surfaces **Local Storage** (with real-time disk capacity, quick
///   folder pills on Android, and any mounted external SD/USB volumes).
/// - Surfaces **Cloud Sites** directly beneath Local Storage (prominent
///   "Add Your First Site" CTA when empty; inline Edit, Delete, Drag-Reorder,
///   Set as Startup Location, and OpenList/WebDAV capacity bars when populated).
class MobileFilesHomeView extends ConsumerWidget {
  /// Creates the mobile Files Home overview.
  const MobileFilesHomeView({
    required this.strings,
    required this.servers,
    required this.reordering,
    required this.onToggleReordering,
    required this.onOpenLocal,
    required this.onOpenServer,
    required this.onAddSite,
    required this.onRefreshCapacities,
    super.key,
  });

  /// Active localized strings.
  final AppStrings strings;

  /// Configured remote sites in persisted display order.
  final List<ServerConfig> servers;

  /// Whether drag-and-drop site reorder mode is active.
  final bool reordering;

  /// Toggles reorder mode.
  final ValueChanged<bool> onToggleReordering;

  /// Opens local storage at [path].
  final ValueChanged<String> onOpenLocal;

  /// Opens a configured remote [server] at `/`.
  final ValueChanged<ServerConfig> onOpenServer;

  /// Launches the Add Site dialog.
  final VoidCallback onAddSite;

  /// Pull-to-refresh callback invalidating cached storage capacities.
  final Future<void> Function() onRefreshCapacities;

  static String _displayHost(String rawUrl) {
    final uri = Uri.tryParse(rawUrl);
    if (uri != null && uri.host.isNotEmpty) {
      return uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
    }
    return rawUrl;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasAllFiles = ref.watch(allFilesPermissionProvider).value ?? true;
    final roots = ref.watch(localRootsProvider);
    final isAndroid = ref.watch(isAndroidHostProvider);
    final settings = ref.watch(appSettingsProvider);

    final primaryLocalPath = defaultRootPathForServer(
      serverId: kLocalServerId,
      localRoots: roots,
      isAndroid: isAndroid,
    );
    final primaryRoot = roots
        .where((r) => normalizeBoundaryPath(r.path) == primaryLocalPath)
        .firstOrNull;
    final primaryTitle = primaryRoot != null
        ? localRootLabel(primaryRoot, isZh: strings.isZh)
        : strings.l10n.localStorage;

    final quickLocalDirs = <LocalRootEntry>[
      if (isAndroid)
        for (final r in roots)
          if (r.kind != 'drive' &&
              r.kind != 'volume' &&
              normalizeBoundaryPath(r.path) != primaryLocalPath &&
              isPathWithinBoundary(r.path, primaryLocalPath))
            r,
    ];
    final externalVolumes = <LocalRootEntry>[
      for (final r in roots)
        if (r.kind == 'volume' &&
            normalizeBoundaryPath(r.path) != primaryLocalPath)
          r,
    ];

    final isLocalStartup =
        settings.startupLocationMode == StartupLocationMode.specific &&
        settings.startupServerId == kLocalServerId;

    return RefreshIndicator(
      onRefresh: onRefreshCapacities,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: <Widget>[
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 1. Local Storage Section
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
                    child: Text(
                      strings.l10n.thisDevice,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: scheme.primary,
                      ),
                    ),
                  ),
                  _LocalStorageHomeCard(
                    title: primaryTitle,
                    path: primaryLocalPath,
                    icon: Icons.smartphone_rounded,
                    strings: strings,
                    hasAllFiles: hasAllFiles,
                    isStartup:
                        isLocalStartup &&
                        normalizeBoundaryPath(settings.startupPath) ==
                            primaryLocalPath,
                    quickDirs: hasAllFiles
                        ? quickLocalDirs
                        : const <LocalRootEntry>[],
                    onOpenPath: onOpenLocal,
                    onSetStartup: () => _setStartupLocation(
                      context,
                      ref,
                      serverId: kLocalServerId,
                      path: primaryLocalPath,
                      displayName: primaryTitle,
                    ),
                  ),
                  for (final vol in externalVolumes) ...[
                    const SizedBox(height: 10),
                    _LocalStorageHomeCard(
                      title: localRootLabel(vol, isZh: strings.isZh),
                      path: normalizeBoundaryPath(vol.path),
                      subtitleOverride: strings.l10n.externalVolume,
                      icon: Icons.sd_storage_rounded,
                      strings: strings,
                      hasAllFiles: hasAllFiles,
                      isStartup:
                          isLocalStartup &&
                          normalizeBoundaryPath(settings.startupPath) ==
                              normalizeBoundaryPath(vol.path),
                      quickDirs: const <LocalRootEntry>[],
                      onOpenPath: onOpenLocal,
                      onSetStartup: () => _setStartupLocation(
                        context,
                        ref,
                        serverId: kLocalServerId,
                        path: normalizeBoundaryPath(vol.path),
                        displayName: localRootLabel(vol, isZh: strings.isZh),
                      ),
                    ),
                  ],

                  // 2. Cloud Sites Section Header
                  const SizedBox(height: 18),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 2, 0, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Row(
                            children: [
                              Flexible(
                                child: Text(
                                  strings.l10n.cloudSites,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                    color: scheme.primary,
                                  ),
                                ),
                              ),
                              if (servers.isNotEmpty) ...[
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 1.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: theme.brightness == Brightness.dark
                                        ? scheme.primary.withValues(alpha: 0.16)
                                        : const Color(0xFFDBEAFE),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    '${servers.length}',
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: theme.brightness == Brightness.dark
                                          ? scheme.primary
                                          : const Color(0xFF1D4ED8),
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (servers.length > 1)
                          reordering
                              ? FilledButton.tonalIcon(
                                  style: FilledButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 6,
                                    ),
                                  ),
                                  onPressed: () => onToggleReordering(false),
                                  icon: const Icon(
                                    Icons.check_rounded,
                                    size: 16,
                                  ),
                                  label: Text(strings.l10n.doneReordering),
                                )
                              : TextButton.icon(
                                  style: TextButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 6,
                                    ),
                                  ),
                                  onPressed: () => onToggleReordering(true),
                                  icon: const Icon(
                                    Icons.swap_vert_rounded,
                                    size: 17,
                                  ),
                                  label: Text(strings.l10n.reorderSites),
                                ),
                      ],
                    ),
                  ),
                  if (reordering && servers.length > 1)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                      child: Text(
                        strings.l10n.dragToReorderSites,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (servers.isEmpty)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 96),
              sliver: SliverToBoxAdapter(
                child: _EmptySitesHomeCard(
                  strings: strings,
                  onAddSite: onAddSite,
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 96),
              sliver: SliverReorderableList(
                itemCount: servers.length,
                onReorderItem: (fromIndex, toIndex) {
                  unawaited(
                    ref
                        .read(serverListProvider.notifier)
                        .reorder(fromIndex, toIndex),
                  );
                },
                itemBuilder: (context, index) {
                  final srv = servers[index];
                  final isStartup =
                      settings.startupLocationMode ==
                          StartupLocationMode.specific &&
                      settings.startupServerId == srv.id;
                  return Material(
                    key: ValueKey<String>(srv.id),
                    type: MaterialType.transparency,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _SiteHomeCard(
                        server: srv,
                        index: index,
                        totalCount: servers.length,
                        strings: strings,
                        reordering: reordering,
                        isStartup: isStartup,
                        hostSummary: _displayHost(srv.baseUrl),
                        onOpen: () => onOpenServer(srv),
                        onEdit: () => unawaited(
                          ServerFormDialog.show(context, existing: srv),
                        ),
                        onSetStartup: () => _setStartupLocation(
                          context,
                          ref,
                          serverId: srv.id,
                          path: '/',
                          displayName: srv.name,
                        ),
                        onStartReorder: servers.length > 1
                            ? () => onToggleReordering(true)
                            : null,
                        onMoveUp: index > 0
                            ? () => unawaited(
                                ref
                                    .read(serverListProvider.notifier)
                                    .reorder(index, index - 1),
                              )
                            : null,
                        onMoveDown: index < servers.length - 1
                            ? () => unawaited(
                                ref
                                    .read(serverListProvider.notifier)
                                    .reorder(index, index + 1),
                              )
                            : null,
                        onDelete: () => unawaited(
                          _confirmDeleteSite(context, ref, srv, strings),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  void _setStartupLocation(
    BuildContext context,
    WidgetRef ref, {
    required String serverId,
    required String path,
    required String displayName,
  }) {
    ref
        .read(appSettingsProvider.notifier)
        .setStartupLocation(
          mode: StartupLocationMode.specific,
          serverId: serverId,
          path: path,
        );
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(strings.l10n.startupLocationUpdated(displayName)),
        ),
      );
  }

  Future<void> _confirmDeleteSite(
    BuildContext context,
    WidgetRef ref,
    ServerConfig srv,
    AppStrings strings,
  ) async {
    final scheme = Theme.of(context).colorScheme;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final serverListNotifier = ref.read(serverListProvider.notifier);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(strings.confirmDeleteTitle),
        content: Text(strings.confirmDeleteBody(srv.name)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: scheme.error,
              foregroundColor: scheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(strings.delete),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await serverListNotifier.remove(srv.id);
      if (messenger != null && messenger.mounted) {
        messenger.hideCurrentSnackBar();
      }
    }
  }
}

class _LocalStorageHomeCard extends ConsumerWidget {
  const _LocalStorageHomeCard({
    required this.title,
    required this.path,
    required this.icon,
    required this.strings,
    required this.hasAllFiles,
    required this.isStartup,
    required this.quickDirs,
    required this.onOpenPath,
    required this.onSetStartup,
    this.subtitleOverride,
  });

  final String title;
  final String path;
  final String? subtitleOverride;
  final IconData icon;
  final AppStrings strings;
  final bool hasAllFiles;
  final bool isStartup;
  final List<LocalRootEntry> quickDirs;
  final ValueChanged<String> onOpenPath;
  final VoidCallback onSetStartup;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final space = ref
        .watch(storageSpaceProvider((serverId: kLocalServerId, path: path)))
        .value;

    return AppTheme.frostedPanel(
      context,
      borderRadius: AppTheme.radiusLg,
      enableBlur: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.vertical(
              top: const Radius.circular(AppTheme.radiusLg),
              bottom: quickDirs.isEmpty
                  ? const Radius.circular(AppTheme.radiusLg)
                  : Radius.zero,
            ),
            onTap: () => onOpenPath(path),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: scheme.primary.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(icon, color: scheme.primary),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 15,
                                  ),
                                ),
                                if (isStartup)
                                  _HomeMetaBadge(
                                    label: strings.l10n.startupLocationBadge,
                                    color: scheme.primary,
                                  ),
                                if (!hasAllFiles)
                                  _HomeMetaBadge(
                                    label: strings.l10n.permissionRequiredBadge,
                                    color: scheme.error,
                                  ),
                              ],
                            ),
                            if (!hasAllFiles || subtitleOverride != null) ...[
                              const SizedBox(height: 2),
                              Text(
                                !hasAllFiles
                                    ? strings.l10n.tapToGrantFullStorage
                                    : subtitleOverride!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      Builder(
                        builder: (btnCtx) => IconButton(
                          tooltip: strings.l10n.more,
                          constraints: const BoxConstraints(
                            minWidth: 44,
                            minHeight: 44,
                          ),
                          icon: Icon(
                            Icons.more_vert_rounded,
                            size: 20,
                            color: scheme.onSurfaceVariant,
                          ),
                          onPressed: () async {
                            final box = btnCtx.findRenderObject() as RenderBox?;
                            final anchor = box != null
                                ? box.localToGlobal(
                                    Offset(box.size.width, box.size.height),
                                  )
                                : const Offset(300, 160);
                            final picked = await showOrbisFrostedMenu(
                              context: context,
                              anchorPosition: anchor,
                              entries: <OrbisMenuEntry>[
                                OrbisMenuAction(
                                  OrbisMenuItem(
                                    id: 'startup',
                                    label: strings.l10n.setAsStartupLocation,
                                    icon: Icons.home_outlined,
                                    checked: isStartup,
                                  ),
                                ),
                              ],
                            );
                            if (picked == 'startup') onSetStartup();
                          },
                        ),
                      ),
                    ],
                  ),
                  if (space != null && space.totalBytes > 0) ...[
                    const SizedBox(height: 10),
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: StorageCapacityBar(space: space),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (quickDirs.isNotEmpty) ...[
            Divider(height: 1, color: AppTheme.hairline(context)),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final dir in quickDirs)
                    ActionChip(
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      avatar: Icon(
                        localRootIcon(dir.kind),
                        size: 15,
                        color: scheme.primary,
                      ),
                      label: Text(
                        localRootLabel(dir, isZh: strings.isZh),
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      onPressed: () =>
                          onOpenPath(normalizeBoundaryPath(dir.path)),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _SiteHomeCard extends ConsumerWidget {
  const _SiteHomeCard({
    required this.server,
    required this.index,
    required this.totalCount,
    required this.strings,
    required this.reordering,
    required this.isStartup,
    required this.hostSummary,
    required this.onOpen,
    required this.onEdit,
    required this.onSetStartup,
    required this.onDelete,
    this.onStartReorder,
    this.onMoveUp,
    this.onMoveDown,
  });

  final ServerConfig server;
  final int index;
  final int totalCount;
  final AppStrings strings;
  final bool reordering;
  final bool isStartup;
  final String hostSummary;
  final VoidCallback onOpen;
  final VoidCallback onEdit;
  final VoidCallback onSetStartup;
  final VoidCallback onDelete;
  final VoidCallback? onStartReorder;
  final VoidCallback? onMoveUp;
  final VoidCallback? onMoveDown;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final perms = ref.watch(serverPermissionsProvider(server.id)).value;
    final isReadOnly = perms != null && perms.isReadOnly;
    final space = reordering
        ? null
        : ref
              .watch(storageSpaceProvider((serverId: server.id, path: '/')))
              .value;
    final proto = server.serverType == ServerType.openList
        ? 'OpenList'
        : 'WebDAV';

    return AppTheme.frostedPanel(
      context,
      borderRadius: AppTheme.radiusLg,
      enableBlur: false,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        onTap: reordering ? null : onOpen,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest.withValues(
                        alpha: 0.45,
                      ),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      server.serverType == ServerType.openList
                          ? Icons.cloud_outlined
                          : Icons.dns_outlined,
                      color: scheme.primary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              server.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 15,
                              ),
                            ),
                            if (isStartup)
                              _HomeMetaBadge(
                                label: strings.l10n.startupLocationBadge,
                                color: scheme.primary,
                              ),
                            if (isReadOnly)
                              _HomeMetaBadge(
                                label: strings.l10n.readOnly,
                                color: scheme.secondary,
                              ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '$proto · $hostSummary',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (reordering) ...[
                    IconButton(
                      tooltip: strings.l10n.moveUp,
                      visualDensity: VisualDensity.compact,
                      onPressed: onMoveUp,
                      icon: const Icon(Icons.keyboard_arrow_up_rounded),
                    ),
                    IconButton(
                      tooltip: strings.l10n.moveDown,
                      visualDensity: VisualDensity.compact,
                      onPressed: onMoveDown,
                      icon: const Icon(Icons.keyboard_arrow_down_rounded),
                    ),
                    ReorderableDragStartListener(
                      index: index,
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: Icon(
                          Icons.drag_handle_rounded,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ] else
                    Builder(
                      builder: (btnCtx) => IconButton(
                        tooltip: strings.l10n.more,
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        icon: Icon(
                          Icons.more_vert_rounded,
                          size: 20,
                          color: scheme.onSurfaceVariant,
                        ),
                        onPressed: () async {
                          final box = btnCtx.findRenderObject() as RenderBox?;
                          final anchor = box != null
                              ? box.localToGlobal(
                                  Offset(box.size.width, box.size.height),
                                )
                              : const Offset(300, 260);
                          final picked = await showOrbisFrostedMenu(
                            context: context,
                            anchorPosition: anchor,
                            entries: <OrbisMenuEntry>[
                              OrbisMenuAction(
                                OrbisMenuItem(
                                  id: 'edit',
                                  label: strings.editSite,
                                  icon: Icons.edit_outlined,
                                ),
                              ),
                              OrbisMenuAction(
                                OrbisMenuItem(
                                  id: 'startup',
                                  label: strings.l10n.setAsStartupLocation,
                                  icon: Icons.home_outlined,
                                  checked: isStartup,
                                ),
                              ),
                              if (onStartReorder != null)
                                OrbisMenuAction(
                                  OrbisMenuItem(
                                    id: 'reorder',
                                    label: strings.l10n.reorderSites,
                                    icon: Icons.swap_vert_rounded,
                                  ),
                                ),
                              const OrbisMenuDivider(),
                              OrbisMenuAction(
                                OrbisMenuItem(
                                  id: 'delete',
                                  label: strings.delete,
                                  icon: Icons.delete_outline_rounded,
                                  destructive: true,
                                ),
                              ),
                            ],
                          );
                          switch (picked) {
                            case 'edit':
                              onEdit();
                            case 'startup':
                              onSetStartup();
                            case 'reorder':
                              onStartReorder?.call();
                            case 'delete':
                              onDelete();
                          }
                        },
                      ),
                    ),
                ],
              ),
              if (!reordering && space != null && space.totalBytes > 0) ...[
                const SizedBox(height: 10),
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: StorageCapacityBar(space: space, compact: true),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptySitesHomeCard extends StatelessWidget {
  const _EmptySitesHomeCard({required this.strings, required this.onAddSite});

  final AppStrings strings;
  final VoidCallback onAddSite;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return AppTheme.frostedPanel(
      context,
      borderRadius: AppTheme.radiusLg,
      enableBlur: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Icon(
                Icons.cloud_outlined,
                size: 28,
                color: scheme.primary,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              strings.l10n.emptySitesHomeSubtitle,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: onAddSite,
              icon: const Icon(Icons.add_rounded, size: 19),
              label: Text(strings.l10n.addYourFirstSite),
            ),
          ],
        ),
      ),
    );
  }
}

class _HomeMetaBadge extends StatelessWidget {
  const _HomeMetaBadge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: color,
          fontWeight: FontWeight.w700,
          fontSize: 10.5,
        ),
      ),
    );
  }
}
