import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/browser/widgets/library_lists.dart';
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
  late final PageController _pageController = PageController(
    initialPage: _segment,
  );

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _selectSegment(int next) {
    if (next == _segment) return;
    setState(() => _segment = next);
    if (!_pageController.hasClients) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _pageController.jumpToPage(next);
    } else {
      unawaited(
        _pageController.animateToPage(
          next,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        ),
      );
    }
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
            onChanged: _selectSegment,
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: PageView(
            controller: _pageController,
            onPageChanged: (index) {
              if (_segment != index && mounted) {
                setState(() => _segment = index);
              }
            },
            children: <Widget>[
              SharedFavoritesList(
                key: const PageStorageKey<String>('mobile-library-favorites'),
                strings: strings,
                library: library,
                servers: servers,
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
                compactLocalLabel: true,
                emptyHint: strings.l10n.tapOnAnyFolderOr,
                onTapFavorite: (fav) {
                  widget.onJumpToFilesTab();
                  if (fav.isDir) {
                    unawaited(
                      ref
                          .read(browserProvider.notifier)
                          .openLocation(
                            fav.serverId,
                            fav.path,
                            replaceCurrentListing: true,
                          ),
                    );
                  } else {
                    ref
                        .read(activeServerIdProvider.notifier)
                        .select(fav.serverId);
                    widget.onOpenEntry(context, fav.toFileEntry());
                  }
                },
              ),
              SharedHistoryList(
                key: const PageStorageKey<String>('mobile-library-history'),
                strings: strings,
                library: library,
                servers: servers,
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
                compactLocalLabel: true,
                pausedSubtitle: strings.l10n.reEnableHistoryRecordingFrom,
                onTapItem: (item) {
                  ref
                      .read(activeServerIdProvider.notifier)
                      .select(item.serverId);
                  widget.onOpenEntry(context, item.toFileEntry());
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}
