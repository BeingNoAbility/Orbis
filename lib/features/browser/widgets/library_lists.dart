import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/src/rust/models.dart';

/// Returns `true` when [serverId] points to Local Storage or an active saved site.
bool isLibrarySiteAvailable(List<ServerConfig> servers, String serverId) {
  if (serverId == kLocalServerId) return true;
  return servers.any((s) => s.id == serverId);
}

/// Resolves a human-readable site label for a saved Favorite or History item.
String resolveLibrarySiteLabel(
  List<ServerConfig> servers,
  String serverId, {
  required bool isZh,
  bool compactLocal = false,
}) {
  if (serverId == kLocalServerId) {
    if (compactLocal) return AppStrings.l10nFor(isZh).local;
    return AppStrings.l10nFor(isZh).localStorage;
  }
  for (final s in servers) {
    if (s.id == serverId) return s.name;
  }
  return AppStrings.l10nFor(isZh).siteRemovedBadge;
}

/// Shared empty-state placeholder for Favorites & Recent History views.
class LibraryEmptyState extends StatelessWidget {
  /// Creates the placeholder.
  const LibraryEmptyState({
    required this.icon,
    required this.title,
    required this.subtitle,
    super.key,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: SingleChildScrollView(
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
              style: theme.textTheme.titleMedium?.copyWith(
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

/// Shared Favorites list shared by Desktop (`DesktopLibraryView`) and Mobile
/// (`MobileLibraryTab`).
class SharedFavoritesList extends ConsumerWidget {
  /// Creates the favorites list.
  const SharedFavoritesList({
    required this.strings,
    required this.library,
    required this.servers,
    required this.emptyHint,
    required this.onTapFavorite,
    this.padding = const EdgeInsets.all(16),
    this.compactLocalLabel = false,
    super.key,
  });

  final AppStrings strings;
  final LibraryState library;
  final List<ServerConfig> servers;
  final String emptyHint;
  final ValueChanged<FavoriteItem> onTapFavorite;
  final EdgeInsetsGeometry padding;
  final bool compactLocalLabel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (library.favorites.isEmpty) {
      return LibraryEmptyState(
        icon: Icons.star_outline_rounded,
        title: strings.noFavoritesYet,
        subtitle: emptyHint,
      );
    }
    return ListView.separated(
      padding: padding,
      itemCount: library.favorites.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final fav = library.favorites[index];
        final available = isLibrarySiteAvailable(servers, fav.serverId);
        final siteLabel = resolveLibrarySiteLabel(
          servers,
          fav.serverId,
          isZh: strings.isZh,
          compactLocal: compactLocalLabel,
        );
        return _LibraryItemCard(
          fileType: fav.fileType,
          name: fav.name,
          siteLabel: siteLabel,
          siteRemoved: !available,
          subtitle: fav.path,
          onTap: () {
            if (!available) {
              ScaffoldMessenger.of(context)
                ..hideCurrentSnackBar()
                ..showSnackBar(
                  SnackBar(content: Text(strings.l10n.siteRemovedCannotOpen)),
                );
              return;
            }
            onTapFavorite(fav);
          },
          trailing: IconButton(
            tooltip: strings.l10n.removeFavorite,
            icon: const Icon(
              Icons.star_rounded,
              size: 20,
              color: Color(0xFFE5A42B),
            ),
            onPressed: () => ref
                .read(libraryProvider.notifier)
                .toggleFavorite(
                  serverId: fav.serverId,
                  entry: fav.toFileEntry(),
                ),
          ),
        );
      },
    );
  }
}

/// Shared Recent History list shared by Desktop (`DesktopLibraryView`) and
/// Mobile (`MobileLibraryTab`).
class SharedHistoryList extends StatelessWidget {
  /// Creates the history list.
  const SharedHistoryList({
    required this.strings,
    required this.library,
    required this.servers,
    required this.onTapItem,
    this.onOpenEnclosingFolder,
    this.pausedSubtitle,
    this.padding = const EdgeInsets.all(16),
    this.compactLocalLabel = false,
    this.showTimestamp = false,
    super.key,
  });

  final AppStrings strings;
  final LibraryState library;
  final List<ServerConfig> servers;
  final ValueChanged<HistoryItem> onTapItem;
  final void Function(String serverId, String parentPath)?
  onOpenEnclosingFolder;
  final String? pausedSubtitle;
  final EdgeInsetsGeometry padding;
  final bool compactLocalLabel;
  final bool showTimestamp;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (library.history.isEmpty) {
      if (!library.historyEnabled) {
        return LibraryEmptyState(
          icon: Icons.visibility_off_outlined,
          title: strings.historyPausedLabel,
          subtitle: pausedSubtitle ?? (strings.l10n.reEnableHistoryRecordingTo),
        );
      }
      return LibraryEmptyState(
        icon: Icons.history_rounded,
        title: strings.noRecentFiles,
        subtitle: strings.l10n.filesYouPreviewOrPlay,
      );
    }
    return ListView.separated(
      padding: padding,
      itemCount: library.history.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final item = library.history[index];
        final available = isLibrarySiteAvailable(servers, item.serverId);
        final siteLabel = resolveLibrarySiteLabel(
          servers,
          item.serverId,
          isZh: strings.isZh,
          compactLocal: compactLocalLabel,
        );
        final slash = item.path.lastIndexOf('/');
        final parentPath = slash <= 0 ? '/' : item.path.substring(0, slash);
        final detail =
            '${item.size > 0 ? '${formatFileSize(item.size)} · ' : ''}${item.path}';
        return _LibraryItemCard(
          fileType: item.fileType,
          name: item.name,
          siteLabel: siteLabel,
          siteRemoved: !available,
          subtitle: detail,
          onTap: () {
            if (!available) {
              ScaffoldMessenger.of(context)
                ..hideCurrentSnackBar()
                ..showSnackBar(
                  SnackBar(content: Text(strings.l10n.siteRemovedCannotOpen)),
                );
              return;
            }
            onTapItem(item);
          },
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showTimestamp) ...[
                Text(
                  formatModifiedAt(item.visitedAt ~/ 1000),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 4),
              ],
              if (onOpenEnclosingFolder != null)
                IconButton(
                  tooltip: strings.l10n.openEnclosingFolder,
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.folder_open_rounded, size: 17),
                  onPressed: available
                      ? () => onOpenEnclosingFolder!(item.serverId, parentPath)
                      : null,
                )
              else
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: scheme.onSurfaceVariant,
                ),
            ],
          ),
        );
      },
    );
  }
}

class _LibraryItemCard extends StatelessWidget {
  const _LibraryItemCard({
    required this.fileType,
    required this.name,
    required this.siteLabel,
    required this.subtitle,
    required this.onTap,
    required this.trailing,
    this.siteRemoved = false,
  });

  final FileType fileType;
  final String name;
  final String siteLabel;
  final String subtitle;
  final VoidCallback onTap;
  final Widget trailing;
  final bool siteRemoved;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: AppTheme.panelSurface(context),
      borderRadius: BorderRadius.circular(AppTheme.radiusLg),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 11, 8, 11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTheme.radiusLg),
            border: Border.all(color: AppTheme.hairline(context)),
          ),
          child: Row(
            children: [
              FileTypeBadge(fileType: fileType, size: 36),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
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
                            color: (siteRemoved ? scheme.error : scheme.primary)
                                .withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            siteLabel,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: siteRemoved
                                  ? scheme.error
                                  : scheme.primary,
                              fontWeight: FontWeight.w700,
                              fontSize: 11,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            subtitle,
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
              trailing,
            ],
          ),
        ),
      ),
    );
  }
}
