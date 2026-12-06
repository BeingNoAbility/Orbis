import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/src/rust/models.dart';

/// Mobile "Library" tab displaying pinned favorites and recent visit history.
class MobileLibraryTab extends ConsumerWidget {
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
  Widget build(BuildContext context, WidgetRef ref) {
    final library = ref.watch(libraryProvider);
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
      children: [
        Text(
          strings.favoritesTitle,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
            color: theme.colorScheme.primary,
          ),
        ),
        const SizedBox(height: 8),
        if (library.favorites.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(strings.noFavoritesYet),
          )
        else
          for (final fav in library.favorites)
            ListTile(
              leading: FileTypeBadge(fileType: fav.fileType, size: 32),
              title: Text(
                fav.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                fav.path,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () {
                ref.read(activeServerIdProvider.notifier).select(fav.serverId);
                onJumpToFilesTab();
                if (fav.isDir) {
                  unawaited(
                    ref.read(browserProvider.notifier).navigateTo(fav.path),
                  );
                } else {
                  onOpenEntry(
                    context,
                    FileEntry(
                      name: fav.name,
                      path: fav.path,
                      isDir: false,
                      size: 0,
                      modifiedAt: 0,
                      fileType: fav.fileType,
                    ),
                  );
                }
              },
            ),
        const SizedBox(height: 16),
        Text(
          strings.recentHistoryTitle,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
            color: theme.colorScheme.primary,
          ),
        ),
        const SizedBox(height: 8),
        if (!library.historyEnabled)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(strings.historyPausedLabel),
          )
        else if (library.history.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(strings.noRecentFiles),
          )
        else
          for (final item in library.history)
            ListTile(
              leading: FileTypeBadge(fileType: item.fileType, size: 32),
              title: Text(
                item.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                item.path,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () {
                ref.read(activeServerIdProvider.notifier).select(item.serverId);
                onOpenEntry(
                  context,
                  FileEntry(
                    name: item.name,
                    path: item.path,
                    isDir: false,
                    size: item.size,
                    modifiedAt: 0,
                    fileType: item.fileType,
                  ),
                );
              },
            ),
      ],
    );
  }
}
