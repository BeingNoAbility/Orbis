import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/mobile/mobile_files_home.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Main Files tab viewport for [MobileShell]: renders either [MobileFilesHomeView],
/// Android All-Files permission prompt, or the active directory listing (breadcrumb
/// strip, error banner, pull-to-refresh list or adaptive poster grid).
class MobileBrowserBody extends ConsumerStatefulWidget {
  /// Creates the mobile browser body.
  const MobileBrowserBody({
    required this.strings,
    required this.state,
    required this.servers,
    required this.effectiveInHome,
    required this.reorderingSites,
    required this.selectedPaths,
    required this.onToggleReordering,
    required this.onOpenLocal,
    required this.onOpenServer,
    required this.onAddSite,
    required this.onRefreshCapacities,
    required this.onToggleSelection,
    required this.onSelectPath,
    required this.onOpenEntry,
    required this.onOpenEntrySheet,
    required this.onExitSearchWithoutReload,
    super.key,
  });

  final AppLocalizations strings;
  final BrowserState state;
  final List<ServerConfig> servers;
  final bool effectiveInHome;
  final bool reorderingSites;
  final Set<String> selectedPaths;
  final ValueChanged<bool> onToggleReordering;
  final ValueChanged<String> onOpenLocal;
  final ValueChanged<ServerConfig> onOpenServer;
  final VoidCallback onAddSite;
  final Future<void> Function() onRefreshCapacities;
  final ValueChanged<String> onToggleSelection;
  final ValueChanged<String> onSelectPath;
  final void Function(BuildContext context, FileEntry entry) onOpenEntry;
  final void Function(
    BuildContext context,
    FileEntry entry, {
    Offset? anchorPosition,
  })
  onOpenEntrySheet;
  final VoidCallback onExitSearchWithoutReload;

  @override
  ConsumerState<MobileBrowserBody> createState() => _MobileBrowserBodyState();
}

class _MobileBrowserBodyState extends ConsumerState<MobileBrowserBody> {
  final ScrollController _breadcrumbScrollController = ScrollController();
  String _lastBreadcrumbPath = '/';

  @override
  void dispose() {
    _breadcrumbScrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final notifier = ref.read(browserProvider.notifier);
    final activeServerId = ref.watch(activeServerIdProvider);
    final isLocal = ref.watch(isLocalStorageActiveProvider);
    final hasAllFiles = ref.watch(allFilesPermissionProvider).value ?? true;
    final roots = ref.watch(localRootsProvider);
    final isAndroid = ref.watch(isAndroidHostProvider);

    if (widget.effectiveInHome) {
      return MobileFilesHomeView(
        strings: widget.strings,
        servers: widget.servers,
        reordering: widget.reorderingSites && widget.servers.length > 1,
        onToggleReordering: widget.onToggleReordering,
        onOpenLocal: widget.onOpenLocal,
        onOpenServer: widget.onOpenServer,
        onAddSite: widget.onAddSite,
        onRefreshCapacities: widget.onRefreshCapacities,
      );
    }
    if (isLocal && !hasAllFiles) {
      return _buildAllFilesPermissionCard(context, roots);
    }

    final state = widget.state;
    final atEffectiveRoot = isAtEffectiveRootPath(
      serverId: activeServerId,
      currentPath: state.path,
      localRoots: roots,
      isAndroid: isAndroid,
    );

    return Column(
      children: [
        if (!atEffectiveRoot) _buildBreadcrumbStrip(context, state),
        if (state.errorMessage != null)
          BrowserErrorBanner(
            paneId: BrowserPaneId.primary,
            error: state.error,
            rawError: state.errorMessage!,
            requiresPassword: state.requiresPassword,
            requires2fa: state.requires2fa,
            currentPath: state.path,
            failedTargetPath: state.pendingTargetPath,
            rounded: true,
          ),
        Expanded(
          child: state.isLoading && state.entries.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : Stack(
                  fit: StackFit.expand,
                  children: [
                    RefreshIndicator(
                      onRefresh: notifier.refresh,
                      child: state.entries.isEmpty
                          ? _buildEmptyFolder(context)
                          : ref.watch(browserGridViewProvider)
                          ? _buildPosterGrid(context, state)
                          : _buildFileList(context, state),
                    ),
                    if (state.isLoading && state.entries.isNotEmpty)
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
    );
  }

  Widget _buildEmptyFolder(BuildContext context) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 48),
      children: [
        Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.folder_open_rounded,
                size: 48,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              const SizedBox(height: 10),
              Text(widget.strings.emptyFolder),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildBreadcrumbStrip(BuildContext context, BrowserState state) {
    final notifier = ref.read(browserProvider.notifier);
    final serverId = ref.watch(activeServerIdProvider);
    final roots = ref.watch(localRootsProvider);
    final isAndroid = ref.watch(isAndroidHostProvider);
    final crumbParts = resolveBreadcrumbParts(
      serverId: serverId,
      currentPath: state.path,
      localRoots: roots,
      isAndroid: isAndroid,
      l10n: widget.strings,
    );
    final segments = crumbParts.relativeSegments;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    _scheduleBreadcrumbScrollToEnd(state.path);

    final canFavCurrentDir = serverId != null && segments.isNotEmpty;
    final isCurrentDirFav =
        canFavCurrentDir &&
        ref.watch(libraryProvider).isFavorite(serverId, state.path);

    return SizedBox(
      height: 48,
      child: Row(
        children: [
          Expanded(
            child: ListView(
              controller: _breadcrumbScrollController,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(12, 0, 6, 0),
              children: [
                ActionChip(
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                  avatar: Icon(
                    serverId == kLocalServerId
                        ? Icons.smartphone_rounded
                        : Icons.home_outlined,
                    size: 16,
                    color: scheme.primary,
                  ),
                  label: Text(crumbParts.rootLabel ?? widget.strings.home),
                  onPressed: () =>
                      _navigateCrumb(notifier, crumbParts.rootPath),
                ),
                for (var i = 0; i < segments.length; i++) ...[
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 2),
                    child: Icon(Icons.chevron_right_rounded, size: 16),
                  ),
                  ActionChip(
                    materialTapTargetSize: MaterialTapTargetSize.padded,
                    label: Text(
                      segments[i],
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onPressed: () => _navigateCrumb(
                      notifier,
                      joinBreadcrumbTarget(
                        crumbParts.rootPath,
                        segments.sublist(0, i + 1),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (canFavCurrentDir)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: IconButton(
                tooltip: isCurrentDirFav
                    ? widget.strings.removeFolderFromFavorites
                    : widget.strings.addFolderToFavorites,
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                icon: Icon(
                  isCurrentDirFav
                      ? Icons.star_rounded
                      : Icons.star_border_rounded,
                  size: 20,
                  color: isCurrentDirFav
                      ? (isDark
                            ? OrbisPalettes.warningDark
                            : OrbisPalettes.warningLight)
                      : scheme.onSurfaceVariant,
                ),
                onPressed: () {
                  final entry = FileEntry(
                    name: segments.last,
                    path: state.path,
                    isDir: true,
                    size: 0,
                    modifiedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
                    fileType: FileType.directory,
                  );
                  ref
                      .read(libraryProvider.notifier)
                      .toggleFavorite(serverId: serverId, entry: entry);
                },
              ),
            ),
        ],
      ),
    );
  }

  void _scheduleBreadcrumbScrollToEnd(String path) {
    if (_lastBreadcrumbPath == path) return;
    _lastBreadcrumbPath = path;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_breadcrumbScrollController.hasClients) return;
      final max = _breadcrumbScrollController.position.maxScrollExtent;
      if (max <= 0) return;
      if (MediaQuery.disableAnimationsOf(context)) {
        _breadcrumbScrollController.jumpTo(max);
      } else {
        unawaited(
          _breadcrumbScrollController.animateTo(
            max,
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
          ),
        );
      }
    });
  }

  void _navigateCrumb(BrowserNotifier notifier, String targetPath) {
    unawaited(
      notifier.navigateTo(targetPath).then((ok) {
        if (ok && mounted) {
          widget.onExitSearchWithoutReload();
        }
      }),
    );
  }

  Widget _buildFileList(BuildContext context, BrowserState state) {
    final activeServerId = ref.watch(activeServerIdProvider);
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (state.hasMore &&
            !state.isLoadingMore &&
            notification.metrics.extentAfter < 500) {
          unawaited(ref.read(browserProvider.notifier).loadMore());
        }
        return false;
      },
      child: ListView.builder(
        key: ValueKey<String>(
          'mobile-list-${activeServerId ?? ''}-${state.path}-${state.isSearching}',
        ),
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 84),
        prototypeItem: Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: FileListTile(
            entry: const FileEntry(
              name: 'Sample',
              path: '/Sample',
              isDir: false,
              size: 1024,
              modifiedAt: 0,
              fileType: FileType.other,
            ),
            strings: widget.strings,
            trailing: const SizedBox(width: 48, height: 48),
          ),
        ),
        itemCount: state.entries.length + (state.hasMore ? 1 : 0),
        itemBuilder: (itemContext, index) {
          if (index >= state.entries.length) {
            return _buildLoadMoreFooter(state);
          }
          return _buildListEntryTile(itemContext, state.entries[index]);
        },
      ),
    );
  }

  Widget _buildLoadMoreFooter(BrowserState state) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Center(
        child: state.isLoadingMore
            ? const CircularProgressIndicator(strokeWidth: 2)
            : TextButton(
                onPressed: () =>
                    unawaited(ref.read(browserProvider.notifier).loadMore()),
                child: Text(widget.strings.loadMore),
              ),
      ),
    );
  }

  Widget _buildListEntryTile(BuildContext itemContext, FileEntry entry) {
    final isSelected = widget.selectedPaths.contains(entry.path);
    return GestureDetector(
      onLongPress: () => widget.onToggleSelection(entry.path),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: FileListTile(
          entry: entry,
          strings: widget.strings,
          selected: isSelected,
          onTap: () {
            if (widget.selectedPaths.isNotEmpty) {
              widget.onToggleSelection(entry.path);
            } else {
              widget.onOpenEntry(context, entry);
            }
          },
          trailing: widget.selectedPaths.isNotEmpty
              ? SizedBox(
                  width: 48,
                  height: 48,
                  child: Center(
                    child: Icon(
                      isSelected
                          ? Icons.check_circle_rounded
                          : Icons.radio_button_unchecked_rounded,
                      size: 20,
                      color: isSelected
                          ? Theme.of(itemContext).colorScheme.primary
                          : Theme.of(itemContext).colorScheme.onSurfaceVariant,
                    ),
                  ),
                )
              : Builder(
                  builder: (btnCtx) => IconButton(
                    tooltip: widget.strings.more,
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    icon: const Icon(Icons.more_vert_rounded, size: 20),
                    onPressed: () {
                      final box = btnCtx.findRenderObject();
                      final anchor = box is RenderBox
                          ? box.localToGlobal(
                              Offset(box.size.width, box.size.height),
                            )
                          : null;
                      widget.onOpenEntrySheet(
                        context,
                        entry,
                        anchorPosition: anchor,
                      );
                    },
                  ),
                ),
        ),
      ),
    );
  }

  Widget _buildPosterGrid(BuildContext context, BrowserState state) {
    final activeServerId = ref.watch(activeServerIdProvider);
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (state.hasMore &&
            !state.isLoadingMore &&
            notification.metrics.extentAfter < 600) {
          unawaited(ref.read(browserProvider.notifier).loadMore());
        }
        return false;
      },
      child: LayoutBuilder(
        builder: (layoutContext, constraints) {
          final cols = ((constraints.maxWidth - 24 + 10) / (172 + 10))
              .floor()
              .clamp(2, 5);
          return GridView.builder(
            key: ValueKey<String>(
              'mobile-grid-${activeServerId ?? ''}-${state.path}-${state.isSearching}',
            ),
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 88),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: cols,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 0.72,
            ),
            itemCount: state.entries.length + (state.hasMore ? 1 : 0),
            itemBuilder: (itemContext, index) {
              if (index >= state.entries.length) {
                return Center(
                  child: state.isLoadingMore
                      ? const CircularProgressIndicator(strokeWidth: 2)
                      : TextButton(
                          onPressed: () => unawaited(
                            ref.read(browserProvider.notifier).loadMore(),
                          ),
                          child: Text(widget.strings.loadMore),
                        ),
                );
              }
              return _buildPosterGridCard(itemContext, state.entries[index]);
            },
          );
        },
      ),
    );
  }

  Widget _buildPosterGridCard(BuildContext itemContext, FileEntry entry) {
    final isSelected = widget.selectedPaths.contains(entry.path);
    final scheme = Theme.of(itemContext).colorScheme;
    return Semantics(
      selected: isSelected,
      child: Material(
        color: isSelected
            ? scheme.primary.withValues(alpha: 0.14)
            : AppTheme.panelSurface(itemContext),
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          onTap: () {
            if (widget.selectedPaths.isNotEmpty) {
              widget.onToggleSelection(entry.path);
            } else {
              widget.onOpenEntry(context, entry);
            }
          },
          onLongPress: () => widget.onSelectPath(entry.path),
          child: Container(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppTheme.radiusMd),
              border: Border.all(
                color: isSelected
                    ? scheme.primary
                    : scheme.outlineVariant.withValues(alpha: 0.4),
                width: isSelected ? 1.5 : 1,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        EntryArtwork(entry: entry),
                        if (isSelected)
                          Positioned(
                            top: 4,
                            right: 4,
                            child: Container(
                              width: 22,
                              height: 22,
                              decoration: BoxDecoration(
                                color: scheme.primary,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: scheme.onPrimary,
                                  width: 1.5,
                                ),
                              ),
                              child: Icon(
                                Icons.check_rounded,
                                size: 14,
                                color: scheme.onPrimary,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                _buildPosterCardFooter(itemContext, scheme, entry),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPosterCardFooter(
    BuildContext itemContext,
    ColorScheme scheme,
    FileEntry entry,
  ) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                entry.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(itemContext).textTheme.bodySmall
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
              Text(
                entry.isDir
                    ? widget.strings.folder
                    : formatFileSize(entry.size),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(itemContext).textTheme.labelSmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
        if (widget.selectedPaths.isEmpty)
          Builder(
            builder: (btnCtx) => IconButton(
              tooltip: widget.strings.actions,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              style: IconButton.styleFrom(
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              visualDensity: VisualDensity.standard,
              iconSize: 18,
              onPressed: () {
                final renderObject = btnCtx.findRenderObject();
                final box = renderObject is RenderBox ? renderObject : null;
                final anchor = box?.localToGlobal(
                  Offset(box.size.width, box.size.height),
                );
                widget.onOpenEntrySheet(context, entry, anchorPosition: anchor);
              },
              icon: Icon(
                Icons.more_vert_rounded,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildAllFilesPermissionCard(
    BuildContext context,
    List<LocalRootEntry> roots,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: (constraints.maxHeight - 48).clamp(
                0.0,
                double.infinity,
              ),
            ),
            child: Center(
              child: AppTheme.frostedPanel(
                context,
                borderRadius: AppTheme.radiusXl,
                elevated: true,
                child: Padding(
                  padding: const EdgeInsets.all(22),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.folder_special_rounded,
                        size: 48,
                        color: scheme.primary,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        widget.strings.allFilesAccessRequired,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        widget.strings.grantFullLocalStorageAccess,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 18),
                      FilledButton.icon(
                        onPressed: () =>
                            unawaited(_requestAllFilesAccess(roots)),
                        icon: const Icon(
                          Icons.verified_user_outlined,
                          size: 18,
                        ),
                        label: Text(widget.strings.grantAllFilesAccess),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _requestAllFilesAccess(List<LocalRootEntry> roots) async {
    final granted = await ref
        .read(allFilesPermissionProvider.notifier)
        .request();
    if (granted && mounted) {
      final freshRoots = ref.read(localRootsProvider);
      final target = freshRoots.isNotEmpty
          ? freshRoots.first.path
          : (roots.isNotEmpty ? roots.first.path : '/');
      unawaited(
        ref
            .read(browserProvider.notifier)
            .navigateTo(target, replaceCurrentListing: true),
      );
    }
  }
}
