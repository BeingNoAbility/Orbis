import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/src/rust/models.dart';

/// Left frosted sidebar listing top navigation (All Locations, Favorites,
/// Recent History, Transfer Queue), configured Cloud Sites, Local Drives,
/// pinned Quick Access folders, Add Site action, and Settings shortcut.
class DesktopSiteSidebar extends ConsumerWidget {
  /// Creates the sidebar.
  const DesktopSiteSidebar({
    required this.onOpenEntry,
    required this.pinnedFolders,
    required this.onOpenPinned,
    this.section = DesktopContentSection.files,
    this.onSelectSection,
    this.onOpenLocation,
    this.onToggleTransfers,
    this.transfersOpen = false,
    super.key,
  });

  /// Callback when opening a file entry directly.
  final void Function(FileEntry entry) onOpenEntry;

  /// Pinned folder shortcuts for the active site.
  final List<FileEntry> pinnedFolders;

  /// Callback when a pinned folder is clicked.
  final ValueChanged<String> onOpenPinned;

  /// Active center-pane content section.
  final DesktopContentSection section;

  /// Invoked when the user picks All Locations / Favorites / History / Files.
  final ValueChanged<DesktopContentSection>? onSelectSection;

  /// Optional unified handler for navigating to `(serverId, path)` so the
  /// host shell records typed cross-site history cleanly.
  final void Function(String serverId, String path)? onOpenLocation;

  /// Invoked when clicking the sidebar Transfer Queue entry.
  final VoidCallback? onToggleTransfers;

  /// Whether the Transfers drawer is currently visible.
  final bool transfersOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final servers = ref.watch(serverListProvider);
    final activeId = ref.watch(activeServerIdProvider);
    final currentPath = ref.watch(browserProvider).path;
    final localRoots = ref.watch(localRootsProvider);
    final library = ref.watch(libraryProvider);
    final transfers = ref.watch(transferListProvider).value ?? const [];
    final runningTransfers = transfers
        .where((t) => t.status == TransferStatus.running)
        .length;
    final strings = ref.watch(appStringsProvider);

    IconData localIcon(String kind) => switch (kind) {
      'home' => Icons.home_outlined,
      'desktop' => Icons.desktop_windows_outlined,
      'downloads' => Icons.download_outlined,
      'documents' => Icons.description_outlined,
      'dcim' => Icons.photo_library_outlined,
      'drive' || 'volume' => Icons.storage_rounded,
      _ => Icons.folder_outlined,
    };

    String localLabel(LocalRootEntry root) {
      if (!strings.isZh) {
        return root.name == 'Home' ? 'Home Folder' : root.name;
      }
      return switch (root.name) {
        'Home' => '主目录',
        'Desktop' => '桌面',
        'Downloads' || 'Download' => '下载',
        'Documents' => '文档',
        'Internal Storage' => '本机内部存储',
        'DCIM' => '相册 (DCIM)',
        'Movies' => '视频',
        '/' => '根目录 (/)',
        _ => root.name,
      };
    }

    Widget navRow({
      required IconData icon,
      required String label,
      required bool selected,
      required VoidCallback onTap,
      int? count,
      bool accentCount = false,
    }) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: Material(
          color: selected
              ? scheme.primary.withValues(alpha: 0.14)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: selected
                  ? BoxDecoration(
                      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                      border: Border.all(
                        color: scheme.primary.withValues(alpha: 0.28),
                      ),
                    )
                  : null,
              child: Row(
                children: [
                  Icon(
                    icon,
                    size: 17,
                    color: selected ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: selected ? scheme.primary : scheme.onSurface,
                      ),
                    ),
                  ),
                  if (count != null && count > 0)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: accentCount
                            ? AppTheme.accent.withValues(alpha: 0.18)
                            : scheme.primary.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '$count',
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: accentCount ? AppTheme.accent : scheme.primary,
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

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 15, 12, 11),
          child: Row(
            children: [
              AppTheme.brandLogo(size: 32),
              const SizedBox(width: 10),
              Text(
                'Orbis',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            children: [
              // 0. Top-level workspace navigation
              if (onSelectSection != null || onToggleTransfers != null) ...[
                if (onSelectSection != null) ...[
                  navRow(
                    icon: Icons.apps_rounded,
                    label: strings.isZh ? '全部位置' : 'All Locations',
                    selected: section == DesktopContentSection.hub,
                    onTap: () => onSelectSection!(DesktopContentSection.hub),
                  ),
                  navRow(
                    icon: Icons.star_outline_rounded,
                    label: strings.isZh ? '收藏夹' : 'Favorites',
                    selected: section == DesktopContentSection.favorites,
                    count: library.favorites.length,
                    onTap: () =>
                        onSelectSection!(DesktopContentSection.favorites),
                  ),
                  navRow(
                    icon: Icons.history_rounded,
                    label: strings.isZh ? '最近访问' : 'Recent History',
                    selected: section == DesktopContentSection.history,
                    count: library.history.length,
                    onTap: () =>
                        onSelectSection!(DesktopContentSection.history),
                  ),
                ],
                if (onToggleTransfers != null)
                  navRow(
                    icon: Icons.swap_vert_rounded,
                    label: strings.isZh ? '传输队列' : 'Transfers',
                    selected: transfersOpen,
                    count: runningTransfers,
                    accentCount: true,
                    onTap: onToggleTransfers!,
                  ),
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 6),
                  child: Divider(height: 1),
                ),
              ],

              // 1. Remote Cloud Sites section
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
                child: Text(
                  strings.isZh ? '云端站点' : 'Cloud Sites',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              servers.when(
                loading: () => const Padding(
                  padding: EdgeInsets.all(16),
                  child: Center(
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
                error: (error, _) => Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text(
                    error.toString(),
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                data: (list) {
                  if (list.isEmpty) {
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
                      child: Text(
                        strings.isZh ? '暂无云端站点' : 'No cloud sites yet',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    );
                  }
                  return Column(
                    children: [
                      for (final server in list)
                        _buildSiteItem(
                          context,
                          ref,
                          server,
                          selected:
                              section == DesktopContentSection.files &&
                              server.id == activeId,
                        ),
                    ],
                  );
                },
              ),

              // 2. First-class Local Drives & Folders section
              if (localRoots.isNotEmpty) ...[
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 6),
                  child: Divider(height: 1),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
                  child: Text(
                    strings.isZh ? '本机位置' : 'Local Drives',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                for (final root in localRoots)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Material(
                      color:
                          section == DesktopContentSection.files &&
                              activeId == kLocalServerId &&
                              currentPath == root.path
                          ? scheme.primary.withValues(alpha: 0.14)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                        onTap: () {
                          if (onOpenLocation != null) {
                            onOpenLocation!(kLocalServerId, root.path);
                            return;
                          }
                          onSelectSection?.call(DesktopContentSection.files);
                          ref
                              .read(activeServerIdProvider.notifier)
                              .select(kLocalServerId);
                          ref
                              .read(browserProvider.notifier)
                              .navigateTo(root.path);
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 7,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                localIcon(root.kind),
                                size: 17,
                                color:
                                    section == DesktopContentSection.files &&
                                        activeId == kLocalServerId &&
                                        currentPath == root.path
                                    ? scheme.primary
                                    : scheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  localLabel(root),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    fontWeight:
                                        section ==
                                                DesktopContentSection.files &&
                                            activeId == kLocalServerId &&
                                            currentPath == root.path
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ],
          ),
        ),
        if (pinnedFolders.isNotEmpty) ...[
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Text(
              strings.quickAccess,
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          for (final pinned in pinnedFolders)
            ListTile(
              dense: true,
              leading: const Icon(Icons.push_pin_outlined, size: 16),
              title: Text(
                pinned.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: IconButton(
                tooltip: strings.isZh ? '取消固定' : 'Unpin',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.close_rounded, size: 15),
                onPressed: () {
                  final sid = ref.read(activeServerIdProvider);
                  if (sid != null) {
                    ref
                        .read(libraryProvider.notifier)
                        .toggleFavorite(serverId: sid, entry: pinned);
                  }
                },
              ),
              onTap: () {
                onSelectSection?.call(DesktopContentSection.files);
                onOpenPinned(pinned.path);
              },
            ),
        ],
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => ServerFormDialog.show(context),
                  icon: const Icon(Icons.add, size: 16),
                  label: Text(strings.addSite),
                ),
              ),
              const SizedBox(width: 6),
              IconButton(
                tooltip: strings.settings,
                visualDensity: VisualDensity.compact,
                onPressed: () => context.push('/settings'),
                icon: const Icon(Icons.settings_outlined, size: 18),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSiteItem(
    BuildContext context,
    WidgetRef ref,
    ServerConfig server, {
    required bool selected,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appStringsProvider);
    final perms = ref.watch(serverPermissionsProvider(server.id)).value;
    final proto = switch (server.serverType) {
      ServerType.openList => 'OpenList',
      ServerType.webDav => 'WebDAV',
    };
    final isReadOnly = perms != null && perms.isReadOnly;

    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: GestureDetector(
        onSecondaryTapDown: (details) =>
            _showSiteContextMenu(context, ref, details.globalPosition, server),
        child: Material(
          color: selected
              ? scheme.primary.withValues(alpha: 0.14)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            onTap: () {
              if (onOpenLocation != null) {
                onOpenLocation!(server.id, '/');
                return;
              }
              onSelectSection?.call(DesktopContentSection.files);
              ref.read(activeServerIdProvider.notifier).select(server.id);
              ref.read(browserProvider.notifier).navigateTo('/');
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: selected
                  ? BoxDecoration(
                      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                      border: Border.all(
                        color: scheme.primary.withValues(alpha: 0.28),
                      ),
                    )
                  : null,
              child: Row(
                children: [
                  Container(
                    width: 3,
                    height: 20,
                    decoration: BoxDecoration(
                      color: selected ? scheme.primary : Colors.transparent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    switch (server.serverType) {
                      ServerType.openList => Icons.cloud_outlined,
                      ServerType.webDav => Icons.dns_outlined,
                    },
                    size: 18,
                    color: selected ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          server.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w500,
                          ),
                        ),
                        Text(
                          isReadOnly
                              ? '$proto · ${strings.isZh ? '只读' : 'RO'}'
                              : proto,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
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
      ),
    );
  }

  Future<void> _showSiteContextMenu(
    BuildContext context,
    WidgetRef ref,
    Offset position,
    ServerConfig server,
  ) async {
    final strings = ref.read(appStringsProvider);
    final action = await showOrbisFrostedMenu(
      context: context,
      anchorPosition: position,
      entries: <OrbisMenuEntry>[
        OrbisMenuAction(
          OrbisMenuItem(
            id: 'edit',
            label: strings.editSite,
            icon: Icons.edit_outlined,
          ),
        ),
        const OrbisMenuDivider(),
        OrbisMenuAction(
          OrbisMenuItem(
            id: 'delete',
            label: strings.deleteSite,
            icon: Icons.delete_outline,
            destructive: true,
          ),
        ),
      ],
      minWidth: 168,
      maxWidth: 210,
    );
    if (!context.mounted || action == null) return;
    if (action == 'edit') {
      await ServerFormDialog.show(context, existing: server);
    } else if (action == 'delete') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(strings.confirmDeleteTitle),
          content: Text(strings.confirmDeleteBody(server.name)),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(strings.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(strings.delete),
            ),
          ],
        ),
      );
      if (confirmed == true) {
        await ref.read(serverListProvider.notifier).remove(server.id);
      }
    }
  }
}
