import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/src/rust/models.dart';

/// Top-level "All Locations" hub displayed when clicking **全部位置** in the
/// Desktop sidebar, clicking the root hub crumb, or navigating Up from `/`.
///
/// Surfaces every connected Cloud Site alongside Local Drives in unified
/// frosted cards so users can see and jump into any storage from one root page.
class DesktopAllLocationsHubView extends ConsumerWidget {
  /// Creates the hub view.
  const DesktopAllLocationsHubView({
    required this.onOpenSite,
    required this.onOpenLocalRoot,
    super.key,
  });

  /// Invoked when clicking a remote cloud site card.
  final ValueChanged<ServerConfig> onOpenSite;

  /// Invoked when clicking a local drive/folder card.
  final ValueChanged<LocalRootEntry> onOpenLocalRoot;

  IconData _localIcon(String kind) => switch (kind) {
    'home' => Icons.home_rounded,
    'desktop' => Icons.desktop_windows_rounded,
    'downloads' => Icons.download_rounded,
    'documents' => Icons.description_rounded,
    'dcim' => Icons.photo_library_rounded,
    'drive' || 'volume' => Icons.storage_rounded,
    _ => Icons.folder_rounded,
  };

  String _localLabel(LocalRootEntry root, bool isZh) {
    if (!isZh) return root.name == 'Home' ? 'Home Folder' : root.name;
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

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appStringsProvider);
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];
    final activeId = ref.watch(activeServerIdProvider);
    final localRoots = ref.watch(localRootsProvider);

    return ListView(
      padding: const EdgeInsets.fromLTRB(22, 18, 22, 24),
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    strings.isZh ? '全部位置' : 'All Locations',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    strings.isZh ? '一站式浏览所有已连接的云端站点与本机存储磁盘' : 'Browse all connected cloud sites and local drives in one place',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            FilledButton.tonalIcon(
              onPressed: () => ServerFormDialog.show(context),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: Text(strings.addSite),
            ),
          ],
        ),
        const SizedBox(height: 20),
        _SectionLabel(
          icon: Icons.cloud_outlined,
          label: strings.isZh
              ? '云端站点 (${servers.length})'
              : 'Cloud Sites (${servers.length})',
        ),
        const SizedBox(height: 10),
        if (servers.isEmpty)
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: AppTheme.panelSurface(context),
              borderRadius: BorderRadius.circular(AppTheme.radiusLg),
              border: Border.all(color: AppTheme.hairline(context)),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.cloud_off_rounded,
                  size: 28,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    strings.isZh ? '尚未添加云端站点，点击右上角「添加站点」接入 OpenList 或 WebDAV。' : 'No cloud sites yet — click "Add Site" to connect OpenList or WebDAV.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          )
        else
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final server in servers)
                _HubSiteCard(
                  server: server,
                  active: server.id == activeId,
                  onTap: () => onOpenSite(server),
                ),
            ],
          ),
        if (localRoots.isNotEmpty) ...[
          const SizedBox(height: 24),
          _SectionLabel(
            icon: Icons.storage_rounded,
            label: strings.isZh
                ? '本机磁盘与位置 (${localRoots.length})'
                : 'Local Drives (${localRoots.length})',
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final root in localRoots)
                _HubLocalCard(
                  icon: _localIcon(root.kind),
                  title: _localLabel(root, strings.isZh),
                  path: root.path,
                  onTap: () => onOpenLocalRoot(root),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _HubSiteCard extends ConsumerWidget {
  const _HubSiteCard({
    required this.server,
    required this.active,
    required this.onTap,
  });

  final ServerConfig server;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appStringsProvider);
    final perms = ref.watch(serverPermissionsProvider(server.id)).value;
    final proto = server.serverType == ServerType.openList
        ? 'OpenList'
        : 'WebDAV';
    final isReadOnly = perms != null && perms.isReadOnly;

    return SizedBox(
      width: 276,
      child: GestureDetector(
        onSecondaryTapDown: (d) async {
          final action = await showOrbisFrostedMenu(
            context: context,
            anchorPosition: d.globalPosition,
            entries: <OrbisMenuEntry>[
              OrbisMenuAction(
                OrbisMenuItem(
                  id: 'open',
                  label: strings.open,
                  icon: Icons.folder_open_rounded,
                ),
              ),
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
                  icon: Icons.delete_outline_rounded,
                  destructive: true,
                ),
              ),
            ],
          );
          if (!context.mounted || action == null) return;
          if (action == 'open') {
            onTap();
          } else if (action == 'edit') {
            await ServerFormDialog.show(context, existing: server);
          } else if (action == 'delete') {
            await ref.read(serverListProvider.notifier).remove(server.id);
          }
        },
        child: Material(
          color: active
              ? scheme.primary.withValues(alpha: 0.11)
              : AppTheme.panelSurface(context),
          borderRadius: BorderRadius.circular(AppTheme.radiusLg),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(AppTheme.radiusLg),
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppTheme.radiusLg),
                border: Border.all(
                  color: active
                      ? scheme.primary.withValues(alpha: 0.4)
                      : AppTheme.hairline(context),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: scheme.primary.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      server.serverType == ServerType.openList
                          ? Icons.cloud_outlined
                          : Icons.dns_outlined,
                      size: 22,
                      color: scheme.primary,
                    ),
                  ),
                  const SizedBox(width: 12),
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
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            if (isReadOnly)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 1.5,
                                ),
                                decoration: BoxDecoration(
                                  color: scheme.secondaryContainer.withValues(
                                    alpha: 0.85,
                                  ),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  strings.isZh ? '只读' : 'RO',
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: scheme.onSecondaryContainer,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 10.5,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          proto,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          server.baseUrl,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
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
}

class _HubLocalCard extends StatelessWidget {
  const _HubLocalCard({
    required this.icon,
    required this.title,
    required this.path,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String path;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SizedBox(
      width: 240,
      child: Material(
        color: AppTheme.panelSurface(context),
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppTheme.radiusLg),
          child: Container(
            padding: const EdgeInsets.all(13),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppTheme.radiusLg),
              border: Border.all(color: AppTheme.hairline(context)),
            ),
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: const Color(0xFF14B8A6).withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, size: 20, color: const Color(0xFF14B8A6)),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        path,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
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
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      children: [
        Icon(icon, size: 16, color: scheme.primary),
        const SizedBox(width: 6),
        Text(
          label,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
            color: scheme.primary,
          ),
        ),
      ],
    );
  }
}

/// Unified Desktop Favorites & Recent History view surfaced directly from the
/// left sidebar (**收藏夹** / **最近访问**).
class DesktopLibraryView extends ConsumerWidget {
  /// Creates the desktop library view.
  const DesktopLibraryView({
    required this.activeTab,
    required this.onChangeTab,
    required this.onOpenFolder,
    required this.onOpenFile,
    super.key,
  });

  /// `0 = Favorites`, `1 = Recent History`.
  final int activeTab;

  /// Switches between Favorites (`0`) and History (`1`).
  final ValueChanged<int> onChangeTab;

  /// Navigates to `(serverId, path)` in the Files view.
  final void Function(String serverId, String path) onOpenFolder;

  /// Opens a file preview on `(serverId, entry)`.
  final void Function(String serverId, FileEntry entry) onOpenFile;

  String _siteLabel(List<ServerConfig> servers, String serverId, bool isZh) {
    if (serverId == kLocalServerId) {
      return isZh ? '本机存储' : 'Local Storage';
    }
    for (final s in servers) {
      if (s.id == serverId) return s.name;
    }
    return serverId;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    final library = ref.watch(libraryProvider);
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
          child: Row(
            children: [
              SizedBox(
                width: 280,
                child: OrbisSegmentedPill<int>(
                  options: <OrbisSegmentOption<int>>[
                    OrbisSegmentOption<int>(
                      value: 0,
                      icon: Icons.star_rounded,
                      label: strings.isZh
                          ? '收藏夹 (${library.favorites.length})'
                          : 'Favorites (${library.favorites.length})',
                    ),
                    OrbisSegmentOption<int>(
                      value: 1,
                      icon: Icons.history_rounded,
                      label: strings.isZh
                          ? '最近访问 (${library.history.length})'
                          : 'History (${library.history.length})',
                    ),
                  ],
                  selected: activeTab,
                  onChanged: onChangeTab,
                ),
              ),
              const Spacer(),
              if (activeTab == 1) ...[
                TextButton.icon(
                  onPressed: () => ref
                      .read(libraryProvider.notifier)
                      .setHistoryEnabled(!library.historyEnabled),
                  icon: Icon(
                    library.historyEnabled
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    size: 16,
                  ),
                  label: Text(
                    library.historyEnabled
                        ? (strings.isZh ? '暂停记录' : 'Pause History')
                        : (strings.isZh ? '恢复记录' : 'Resume History'),
                  ),
                ),
                const SizedBox(width: 6),
                TextButton.icon(
                  onPressed: library.history.isEmpty
                      ? null
                      : () => ref.read(libraryProvider.notifier).clearHistory(),
                  icon: const Icon(Icons.delete_sweep_outlined, size: 16),
                  label: Text(strings.isZh ? '清空历史' : 'Clear History'),
                ),
              ],
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: activeTab == 0
              ? _buildFavorites(context, ref, library, servers)
              : _buildHistory(context, ref, library, servers),
        ),
      ],
    );
  }

  Widget _buildFavorites(
    BuildContext context,
    WidgetRef ref,
    LibraryState library,
    List<ServerConfig> servers,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appStringsProvider);
    if (library.favorites.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.star_border_rounded,
                size: 28,
                color: scheme.primary,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              strings.isZh ? '还没有收藏任何文件或文件夹' : 'No Favorites Yet',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              strings.isZh ? '在文件列表中右键任意文件夹或文件即可添加到收藏夹' : 'Right-click any folder or file to star it for quick access',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: library.favorites.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final fav = library.favorites[index];
        final siteName = _siteLabel(servers, fav.serverId, strings.isZh);
        return Material(
          color: AppTheme.panelSurface(context),
          borderRadius: BorderRadius.circular(AppTheme.radiusLg),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppTheme.radiusLg),
            onTap: () {
              if (fav.isDir) {
                onOpenFolder(fav.serverId, fav.path);
              } else {
                onOpenFile(fav.serverId, fav.toFileEntry());
              }
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppTheme.radiusLg),
                border: Border.all(color: AppTheme.hairline(context)),
              ),
              child: Row(
                children: [
                  FileTypeBadge(fileType: fav.fileType, size: 36),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          fav.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '$siteName · ${fav.path}',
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
                    tooltip: strings.isZh ? '取消收藏' : 'Remove favorite',
                    icon: const Icon(
                      Icons.star_rounded,
                      size: 19,
                      color: Color(0xFFE5A42B),
                    ),
                    onPressed: () => ref
                        .read(libraryProvider.notifier)
                        .toggleFavorite(
                          serverId: fav.serverId,
                          entry: fav.toFileEntry(),
                        ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildHistory(
    BuildContext context,
    WidgetRef ref,
    LibraryState library,
    List<ServerConfig> servers,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appStringsProvider);
    if (library.history.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.history_rounded,
                size: 28,
                color: scheme.primary,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              library.historyEnabled
                  ? (strings.isZh ? '暂无最近访问记录' : 'No Recent History')
                  : (strings.isZh ? '历史记录已暂停' : 'History Recording Paused'),
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              strings.isZh
                  ? '最近打开播放或预览的文件将自动出现在这里'
                  : 'Files you preview or play will appear here automatically',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: library.history.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final item = library.history[index];
        final siteName = _siteLabel(servers, item.serverId, strings.isZh);
        final parentPath = () {
          final slash = item.path.lastIndexOf('/');
          return slash <= 0 ? '/' : item.path.substring(0, slash);
        }();
        return Material(
          color: AppTheme.panelSurface(context),
          borderRadius: BorderRadius.circular(AppTheme.radiusLg),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppTheme.radiusLg),
            onTap: () => onOpenFile(item.serverId, item.toFileEntry()),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppTheme.radiusLg),
                border: Border.all(color: AppTheme.hairline(context)),
              ),
              child: Row(
                children: [
                  FileTypeBadge(fileType: item.fileType, size: 36),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '$siteName · ${item.path}'
                          '${item.size > 0 ? ' · ${formatFileSize(item.size)}' : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    formatModifiedAt(item.visitedAt ~/ 1000),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: strings.isZh ? '打开所在文件夹' : 'Open enclosing folder',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.folder_open_rounded, size: 17),
                    onPressed: () => onOpenFolder(item.serverId, parentPath),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
