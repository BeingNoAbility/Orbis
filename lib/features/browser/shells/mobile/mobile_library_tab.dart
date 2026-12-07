import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/src/rust/models.dart';

/// Mobile "Library" tab displaying pinned favorites and recent visit history
/// inside a cohesive Orbis 2B frosted segmented & card layout.
class MobileLibraryTab extends ConsumerStatefulWidget {
  /// Creates the library tab.
  const MobileLibraryTab({
    required this.strings,
    required this.onJumpToFilesTab,
    required this.onOpenEntry,
    super.key,
  });

  /// Active localized strings.
  final AppStrings strings;

  /// Switches the shell back to the Files tab when opening a favorited directory.
  final VoidCallback onJumpToFilesTab;

  /// Opens a file entry in its preview route.
  final void Function(BuildContext context, FileEntry entry) onOpenEntry;

  @override
  ConsumerState<MobileLibraryTab> createState() => _MobileLibraryTabState();
}

class _MobileLibraryTabState extends ConsumerState<MobileLibraryTab> {
  // 0 = Favorites, 1 = Recent History
  int _segment = 0;

  String _siteName(List<ServerConfig> servers, String serverId) {
    if (serverId == kLocalServerId) {
      return widget.strings.isZh ? '本机存储' : 'Local';
    }
    for (final s in servers) {
      if (s.id == serverId) return s.name;
    }
    return serverId;
  }

  @override
  Widget build(BuildContext context) {
    final library = ref.watch(libraryProvider);
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];
    final strings = widget.strings;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          child: OrbisSegmentedPill<int>(
            selected: _segment,
            options: <OrbisSegmentOption<int>>[
              OrbisSegmentOption<int>(
                value: 0,
                icon: Icons.star_rounded,
                label: library.favorites.isEmpty
                    ? strings.favoritesTitle
                    : '${strings.favoritesTitle} (${library.favorites.length})',
              ),
              OrbisSegmentOption<int>(
                value: 1,
                icon: Icons.history_rounded,
                label: library.history.isEmpty
                    ? strings.recentHistoryTitle
                    : '${strings.recentHistoryTitle} (${library.history.length})',
              ),
            ],
            onChanged: (next) => setState(() => _segment = next),
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _segment == 0
              ? _buildFavorites(context, library, servers)
              : _buildHistory(context, library, servers),
        ),
      ],
    );
  }

  Widget _buildFavorites(
    BuildContext context,
    LibraryState library,
    List<ServerConfig> servers,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = widget.strings;
    if (library.favorites.isEmpty) {
      return _EmptyState(
        icon: Icons.star_outline_rounded,
        title: strings.noFavoritesYet,
        subtitle: strings.isZh
            ? '点击任意文件或文件夹右侧 ⋮ 即可添加到收藏夹'
            : 'Tap ⋮ on any folder or file to star it here',
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
      itemCount: library.favorites.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final fav = library.favorites[index];
        final siteLabel = _siteName(servers, fav.serverId);
        return Material(
          color: AppTheme.panelSurface(context),
          borderRadius: BorderRadius.circular(AppTheme.radiusLg),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppTheme.radiusLg),
            onTap: () {
              ref.read(activeServerIdProvider.notifier).select(fav.serverId);
              widget.onJumpToFilesTab();
              if (fav.isDir) {
                unawaited(
                  ref.read(browserProvider.notifier).navigateTo(fav.path),
                );
              } else {
                widget.onOpenEntry(context, fav.toFileEntry());
              }
            },
            child: Container(
              padding: const EdgeInsets.fromLTRB(12, 11, 6, 11),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppTheme.radiusLg),
                border: Border.all(color: AppTheme.hairline(context)),
              ),
              child: Row(
                children: [
                  FileTypeBadge(fileType: fav.fileType, size: 38),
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
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: scheme.primary.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text(
                                siteLabel,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.primary,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 11,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                fav.path,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: strings.isZh ? '取消收藏' : 'Unstar',
                    onPressed: () => ref
                        .read(libraryProvider.notifier)
                        .toggleFavorite(
                          serverId: fav.serverId,
                          entry: fav.toFileEntry(),
                        ),
                    icon: const Icon(
                      Icons.star_rounded,
                      size: 20,
                      color: Color(0xFFE5A42B),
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
    LibraryState library,
    List<ServerConfig> servers,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = widget.strings;
    if (!library.historyEnabled && library.history.isEmpty) {
      return _EmptyState(
        icon: Icons.visibility_off_outlined,
        title: strings.historyPausedLabel,
        subtitle: strings.isZh
            ? '可在右上角重新开启访问历史记录'
            : 'Re-enable history recording from the top bar',
      );
    }
    if (library.history.isEmpty) {
      return _EmptyState(
        icon: Icons.history_rounded,
        title: strings.noRecentFiles,
        subtitle: strings.isZh
            ? '最近预览或播放过的文件会自动汇总到这里'
            : 'Files you preview or play will appear here',
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
      itemCount: library.history.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final item = library.history[index];
        final siteLabel = _siteName(servers, item.serverId);
        return Material(
          color: AppTheme.panelSurface(context),
          borderRadius: BorderRadius.circular(AppTheme.radiusLg),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppTheme.radiusLg),
            onTap: () {
              ref.read(activeServerIdProvider.notifier).select(item.serverId);
              widget.onOpenEntry(context, item.toFileEntry());
            },
            child: Container(
              padding: const EdgeInsets.fromLTRB(12, 11, 10, 11),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppTheme.radiusLg),
                border: Border.all(color: AppTheme.hairline(context)),
              ),
              child: Row(
                children: [
                  FileTypeBadge(fileType: item.fileType, size: 38),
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
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: scheme.primary.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text(
                                siteLabel,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.primary,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 11,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '${item.size > 0 ? '${formatFileSize(item.size)} · ' : ''}${item.path}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: scheme.onSurfaceVariant,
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

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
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
              child: Icon(icon, size: 28, color: scheme.primary),
            ),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
