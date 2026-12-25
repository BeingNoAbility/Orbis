import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/tv/dialogs/tv_card_action_dialog.dart';
import 'package:orbis/features/browser/shells/tv/dialogs/tv_favorites_dialog.dart';
import 'package:orbis/features/browser/shells/tv/dialogs/tv_qr_pairing_dialog.dart';
import 'package:orbis/features/browser/shells/tv/dialogs/tv_search_dialog.dart';
import 'package:orbis/features/browser/shells/tv/dialogs/tv_site_manager_dialog.dart';
import 'package:orbis/features/browser/shells/tv/tv_focus_coordinator.dart';
import 'package:orbis/features/browser/shells/tv/tv_media_grid.dart';
import 'package:orbis/features/browser/shells/tv/tv_shell_widgets.dart';
import 'package:orbis/features/browser/shells/tv_directory_helpers.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;

export 'tv/dialogs/tv_qr_pairing_dialog.dart';

/// Android TV shell: genuine 10-foot Dark Cinema living-room interface
/// calibrated for standard 960x540 dp (xhdpi 2.0x) TV screens and D-pad remotes:
/// - 16 MiB proxy RingBuffer memory cap on mount
/// - Deterministic D-pad navigation with zero focus escape & zero layout jitter
/// - Single-level BACK handling exclusively via `PopScope` (+ debounce guard)
/// - Natural Pinyin + Japanese Kana Romaji `A`..`Z` quick-index filtering
/// - Default-ON media whitelist (`仅媒体 / 全部`) with zero unexpected focus jumps
/// - Bilingual Chinese / English phone QR pairing
class TvShell extends ConsumerStatefulWidget {
  /// Creates the shell.
  const TvShell({required this.onOpenEntry, super.key});

  /// Opens a file entry (routed to the matching preview / player page).
  final void Function(FileEntry entry) onOpenEntry;

  @override
  ConsumerState<TvShell> createState() => _TvShellState();
}

class _TvShellState extends ConsumerState<TvShell> {
  static const int _tvProxyMemoryCapBytes = 16 * 1024 * 1024;

  late final TvFocusCoordinator _coordinator;

  @override
  void initState() {
    super.initState();
    _coordinator = TvFocusCoordinator(
      ref: ref,
      getContext: () => context,
      isMounted: () => mounted,
      updateState: setState,
      onOpenEntry: widget.onOpenEntry,
    );
    if (PaintingBinding.instance.imageCache.maximumSizeBytes >
        64 * 1024 * 1024) {
      PaintingBinding.instance.imageCache.maximumSizeBytes = 64 * 1024 * 1024;
    }
    unawaited(
      ref
          .read(coreRepositoryProvider)
          .setProxyMemoryCap(_tvProxyMemoryCapBytes)
          .catchError((Object err) {
            debugPrint('TV proxy memory cap skipped: $err');
          }),
    );
  }

  @override
  void dispose() {
    _coordinator.dispose();
    super.dispose();
  }

  static String? _findSiblingCoverPath(List<FileEntry> allEntries) {
    const preferredNames = <String>[
      'poster.jpg',
      'poster.jpeg',
      'poster.png',
      'poster.webp',
      'folder.jpg',
      'folder.jpeg',
      'folder.png',
      'folder.webp',
      'cover.jpg',
      'cover.jpeg',
      'cover.png',
      'cover.webp',
      'backdrop.jpg',
      'fanart.jpg',
    ];
    final hasVideo = allEntries.any(
      (e) => !e.isDir && e.fileType == FileType.video,
    );
    if (!hasVideo) return null;
    final byLower = <String, String>{};
    for (final e in allEntries) {
      if (!e.isDir && e.fileType == FileType.image) {
        byLower[e.name.toLowerCase()] = e.path;
      }
    }
    for (final candidate in preferredNames) {
      final hit = byLower[candidate];
      if (hit != null) return hit;
    }
    return null;
  }

  void _registerListeners() {
    ref.listen<bool>(browserProvider.select((s) => s.requiresPassword), (
      prev,
      next,
    ) {
      if (next && prev != true) {
        final targetPath = ref.read(browserProvider).effectiveErrorPath;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            unawaited(
              BrowserEntryActions.promptFolderPassword(
                context,
                ref,
                path: targetPath,
                paneId: BrowserPaneId.primary,
              ).then((_) => _coordinator.scheduleTvFocusRestoreAfterModal()),
            );
          }
        });
      }
    });
    ref.listen<bool>(browserProvider.select((s) => s.requires2fa), (
      prev,
      next,
    ) {
      if (next && prev != true) {
        final active = ref.read(activeServerProvider);
        if (active != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              unawaited(
                BrowserEntryActions.promptOpenList2fa(
                  context,
                  ref,
                  serverId: active.id,
                  siteName: active.name,
                  paneId: BrowserPaneId.primary,
                  dismissOnCancel: true,
                ).then((_) => _coordinator.scheduleTvFocusRestoreAfterModal()),
              );
            }
          });
        }
      }
    });
    ref.listen<BrowserState>(browserProvider, (prev, next) {
      if (next.errorMessage != null &&
          next.hasLoaded &&
          !next.requiresPassword &&
          !next.requires2fa &&
          (prev?.errorMessage != next.errorMessage ||
              prev?.pendingTargetPath != next.pendingTargetPath)) {
        final rawError = next.error ?? next.errorMessage!;
        final failedPath = next.pendingTargetPath;
        final currentPath = next.path;
        final serverType = ref.read(activeServerProvider)?.serverType;
        final strings = ref.read(appLocalizationsProvider);
        final baseMsg = formatCoreError(
          rawError,
          strings,
          serverType: serverType,
        );
        final hasDistinctTarget =
            failedPath != null &&
            failedPath.isNotEmpty &&
            normalizeBoundaryPath(failedPath) !=
                normalizeBoundaryPath(currentPath);
        final displayMsg = hasDistinctTarget
            ? '${formatFailedTargetLabel(failedPath)}: $baseMsg'
            : baseMsg;
        ref.read(browserProvider.notifier).dismissError();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(
              SnackBar(
                behavior: SnackBarBehavior.floating,
                duration: const Duration(seconds: 4),
                content: Text(displayMsg),
              ),
            );
        });
      }
    });
    ref.listen<int>(playbackProgressRevisionProvider, (_, _) {
      _coordinator.reloadContinueWatching();
    });
  }

  @override
  Widget build(BuildContext context) {
    _registerListeners();
    final theme = Theme.of(context);
    final state = ref.watch(browserProvider);
    final mediaOnly = ref.watch(
      appSettingsProvider.select((s) => s.tvMediaOnlyFilter),
    );
    final strings = ref.watch(appLocalizationsProvider);
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];
    final library = ref.watch(libraryProvider);
    final validFavorites = library.favorites
        .where(
          (f) =>
              f.serverId != kLocalServerId &&
              servers.any((s) => s.id == f.serverId),
        )
        .toList(growable: false);
    final activeId = ref.watch(activeServerIdProvider);
    final activeServer = servers
        .where((s) => s.id == activeId)
        .cast<ServerConfig?>()
        .firstOrNull;
    _coordinator.syncServerSelection(activeId, activeServer?.id);
    _coordinator.prepareForBuildPathChange(state);

    final mediaEntries = filterTvMediaEntries(
      state.entries,
      mediaOnly: mediaOnly,
    );
    final siblingCoverPath = _findSiblingCoverPath(state.entries);
    final visibleEntries = _coordinator.visibleEntriesFromMedia(
      mediaEntries,
      state,
    );
    _coordinator.syncFocusOnDirectoryChange(
      state,
      visible: visibleEntries,
      mediaOnly: mediaOnly,
    );

    final textScale = MediaQuery.textScalerOf(context)
        .scale(1.0)
        .clamp(1.0, 2.0);
    final effectiveWidth = MediaQuery.sizeOf(context).width / textScale;
    final isWideTv = effectiveWidth >= 1100;
    final isExtraWideTv = effectiveWidth >= 1400;
    final showIndexStrip =
        activeServer != null &&
        !state.isLoading &&
        !state.isSearching &&
        (state.total >= 50 || mediaEntries.length >= 50);
    final populatedBuckets = showIndexStrip
        ? _coordinator.naturalBucketsFor(mediaEntries).toSet()
        : const <String>{};
    final continueItems = _coordinator.continueItems;
    final showHomeShelf =
        activeServer != null &&
        !state.isLoading &&
        state.isAtRoot &&
        !state.isSearching &&
        (continueItems.isNotEmpty || validFavorites.isNotEmpty);
    _coordinator.ensureHomeShelfNodes(
      showHomeShelf ? continueItems.length + validFavorites.length : 0,
    );
    final hiddenByMediaFilter =
        mediaOnly && state.entries.isNotEmpty && mediaEntries.isEmpty;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _coordinator.handleBackStep(state, strings, allowExit: true);
        }
      },
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent &&
              (event.logicalKey == LogicalKeyboardKey.escape ||
                  event.logicalKey == LogicalKeyboardKey.backspace)) {
            _coordinator.handleBackStep(state, strings, allowExit: false);
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Scaffold(
          backgroundColor: AppTheme.tvCanvas,
          body: DecoratedBox(
            decoration: const BoxDecoration(
              gradient: RadialGradient(
                center: Alignment(-0.55, -0.75),
                radius: 1.45,
                colors: <Color>[
                  TvPalette.cardFocused,
                  TvPalette.canvasDeep,
                  TvPalette.canvas,
                ],
              ),
            ),
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(32, 18, 32, 14),
                child: _buildBodyColumn(
                  context,
                  theme: theme,
                  state: state,
                  strings: strings,
                  servers: servers,
                  library: library,
                  activeId: activeId,
                  activeServer: activeServer,
                  validFavorites: validFavorites,
                  continueItems: continueItems,
                  mediaEntries: mediaEntries,
                  visibleEntries: visibleEntries,
                  populatedBuckets: populatedBuckets,
                  siblingCoverPath: siblingCoverPath,
                  mediaOnly: mediaOnly,
                  hiddenByMediaFilter: hiddenByMediaFilter,
                  isWideTv: isWideTv,
                  isExtraWideTv: isExtraWideTv,
                  showHomeShelf: showHomeShelf,
                  showIndexStrip: showIndexStrip,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBodyColumn(
    BuildContext context, {
    required ThemeData theme,
    required BrowserState state,
    required AppLocalizations strings,
    required List<ServerConfig> servers,
    required LibraryState library,
    required String? activeId,
    required ServerConfig? activeServer,
    required List<FavoriteItem> validFavorites,
    required List<PlaybackProgress> continueItems,
    required List<FileEntry> mediaEntries,
    required List<FileEntry> visibleEntries,
    required Set<String> populatedBuckets,
    required String? siblingCoverPath,
    required bool mediaOnly,
    required bool hiddenByMediaFilter,
    required bool isWideTv,
    required bool isExtraWideTv,
    required bool showHomeShelf,
    required bool showIndexStrip,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildHeaderBar(
          context,
          theme: theme,
          state: state,
          strings: strings,
          servers: servers,
          activeId: activeId,
          activeServer: activeServer,
          validFavorites: validFavorites,
          visibleEntries: visibleEntries,
          mediaOnly: mediaOnly,
          isWideTv: isWideTv,
          isExtraWideTv: isExtraWideTv,
          showHomeShelf: showHomeShelf,
          showIndexStrip: showIndexStrip,
        ),
        const SizedBox(height: 14),
        _buildLoadingFocusAnchor(state.isLoading),
        if (state.isLoading) ...[
          const SizedBox(height: 108),
          const SizedBox(height: 12),
        ] else if (visibleEntries.isNotEmpty) ...[
          _buildHeroBanner(
            visibleEntries: visibleEntries,
            siblingCoverPath: siblingCoverPath,
            strings: strings,
          ),
          const SizedBox(height: 12),
        ],
        if (showHomeShelf) ...[
          _buildHomeShelf(
            continueItems: continueItems,
            validFavorites: validFavorites,
            servers: servers,
            strings: strings,
            showIndexStrip: showIndexStrip,
            visibleCount: visibleEntries.length,
          ),
          const SizedBox(height: 10),
        ],
        if (showIndexStrip) ...[
          _buildAlphabetStrip(
            populatedBuckets: populatedBuckets,
            hasMore: state.hasMore,
            strings: strings,
            showHomeShelf: showHomeShelf,
            visibleCount: visibleEntries.length,
          ),
          const SizedBox(height: 10),
        ],
        Expanded(
          child: TvMediaGrid(
            state: state,
            strings: strings,
            activeServer: activeServer,
            library: library,
            visibleEntries: visibleEntries,
            hiddenByMediaFilter: hiddenByMediaFilter,
            showIndexStrip: showIndexStrip,
            showHomeShelf: showHomeShelf,
            siblingCoverPath: siblingCoverPath,
            coordinator: _coordinator,
            onOpenPairing: () =>
                unawaited(_openPairingDialog(context, strings)),
            onOpenEntry: widget.onOpenEntry,
            onOpenCardAction:
                ({
                  required serverId,
                  required entry,
                  required restoreNode,
                  required onOpen,
                }) => unawaited(
                  _openCardActionDialog(
                    context,
                    strings: strings,
                    serverId: serverId,
                    entry: entry,
                    restoreNode: restoreNode,
                    onOpen: onOpen,
                  ),
                ),
          ),
        ),
        const SizedBox(height: 10),
        _buildFooterBar(
          theme: theme,
          state: state,
          strings: strings,
          mediaEntries: mediaEntries,
          visibleEntries: visibleEntries,
        ),
      ],
    );
  }

  Widget _buildHomeShelf({
    required List<PlaybackProgress> continueItems,
    required List<FavoriteItem> validFavorites,
    required List<ServerConfig> servers,
    required AppLocalizations strings,
    required bool showIndexStrip,
    required int visibleCount,
  }) {
    return TvHomeShelf(
      continueItems: continueItems,
      favoriteItems: validFavorites,
      servers: servers,
      nodes: _coordinator.homeShelfNodes,
      l10n: strings,
      onMoveUp: () => _coordinator.sitePillNode.requestFocus(),
      onMoveDown: () {
        if (showIndexStrip) {
          _coordinator.focusSelectedBucketChip();
        } else {
          _coordinator.focusPrimaryContentOrEmpty(visibleCount);
        }
      },
      onSelectContinue: _openContinueProgress,
      onSelectFavorite: _coordinator.openFavoriteItem,
    );
  }

  Widget _buildAlphabetStrip({
    required Set<String> populatedBuckets,
    required bool hasMore,
    required AppLocalizations strings,
    required bool showHomeShelf,
    required int visibleCount,
  }) {
    return TvAlphabetStrip(
      selectedBucket: _coordinator.selectedBucket,
      populatedBuckets: populatedBuckets,
      hasMore: hasMore,
      l10n: strings,
      nodes: _coordinator.bucketNodes,
      onSelect: _coordinator.selectBucket,
      onMoveUp: () {
        if (showHomeShelf && _coordinator.homeShelfNodes.isNotEmpty) {
          TvLinearFocusHelper.focusAndReveal(_coordinator.homeShelfNodes.first);
        } else {
          _coordinator.sitePillNode.requestFocus();
        }
      },
      onMoveDown: () => _coordinator.focusPrimaryContentOrEmpty(visibleCount),
    );
  }

  Widget _buildLoadingFocusAnchor(bool isLoading) {
    return Focus(
      focusNode: _coordinator.loadingFocusNode,
      skipTraversal: true,
      onKeyEvent: (_, event) {
        if (!isLoading) return KeyEventResult.ignored;
        if (event is KeyDownEvent || event is KeyRepeatEvent) {
          final k = event.logicalKey;
          if (k == LogicalKeyboardKey.arrowUp ||
              k == LogicalKeyboardKey.arrowDown ||
              k == LogicalKeyboardKey.arrowLeft ||
              k == LogicalKeyboardKey.arrowRight ||
              isTvSelectKey(k)) {
            return KeyEventResult.handled;
          }
        }
        return KeyEventResult.ignored;
      },
      child: const SizedBox.shrink(),
    );
  }

  Widget _buildHeroBanner({
    required List<FileEntry> visibleEntries,
    required String? siblingCoverPath,
    required AppLocalizations strings,
  }) {
    return RepaintBoundary(
      child: ValueListenableBuilder<int>(
        valueListenable: _coordinator.focusedIndexNotifier,
        builder: (context, focusedIdx, _) {
          final clamped = focusedIdx.clamp(0, visibleEntries.length - 1);
          final focusedEntry = visibleEntries[clamped];
          return TvHeroBanner(
            entry: focusedEntry,
            fallbackCoverPath:
                !focusedEntry.isDir && focusedEntry.fileType == FileType.video
                ? siblingCoverPath
                : null,
            l10n: strings,
          );
        },
      ),
    );
  }

  Widget _buildHeaderBar(
    BuildContext context, {
    required ThemeData theme,
    required BrowserState state,
    required AppLocalizations strings,
    required List<ServerConfig> servers,
    required String? activeId,
    required ServerConfig? activeServer,
    required List<FavoriteItem> validFavorites,
    required List<FileEntry> visibleEntries,
    required bool mediaOnly,
    required bool isWideTv,
    required bool isExtraWideTv,
    required bool showHomeShelf,
    required bool showIndexStrip,
  }) {
    final showFavoritesPill = activeServer != null || validFavorites.isNotEmpty;
    final headerNodes = <FocusNode>[
      _coordinator.sitePillNode,
      if (showFavoritesPill) _coordinator.favoritesPillNode,
      if (activeServer != null) _coordinator.mediaFilterPillNode,
      if (activeServer != null) _coordinator.searchPillNode,
      _coordinator.pairPillNode,
      _coordinator.settingsPillNode,
    ];
    KeyEventResult headerKey(FocusNode node, KeyEvent e) =>
        _coordinator.handleHeaderKeyEvent(
          current: node,
          headerNodes: headerNodes,
          event: e,
          showHomeShelf: showHomeShelf,
          showIndexStrip: showIndexStrip,
          visibleCount: visibleEntries.length,
        );

    return SizedBox(
      height: 44,
      child: FocusTraversalGroup(
        child: Row(
          children: [
            AppTheme.brandLogo(size: 36),
            if (isWideTv) ...[
              const SizedBox(width: 10),
              Text(
                'Orbis',
                style: theme.textTheme.headlineSmall?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.4,
                ),
              ),
            ],
            const SizedBox(width: 10),
            TvHeaderPill(
              focusNode: _coordinator.sitePillNode,
              compact: !isExtraWideTv,
              icon: Icons.cloud_outlined,
              label: activeServer?.name ?? strings.noServer,
              highlighted: activeServer != null,
              maxLabelWidth: isExtraWideTv ? 156 : (isWideTv ? 128 : 104),
              onDirectionalKey: (e) => headerKey(_coordinator.sitePillNode, e),
              onPressed: () =>
                  unawaited(_openSitePicker(context, servers, strings)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                state.isSearching
                    ? strings.search(state.searchKeyword)
                    : state.path == '/'
                    ? strings.home
                    : formatMiddleEllipsisPath(
                        state.path,
                        maxChars: isWideTv ? 44 : 26,
                      ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: state.isSearching
                      ? AppTheme.focusRing
                      : TvPalette.textMuted,
                  fontSize: 15,
                ),
              ),
            ),
            const SizedBox(width: 6),
            ..._buildHeaderActionPills(
              context,
              state: state,
              strings: strings,
              activeServer: activeServer,
              validFavorites: validFavorites,
              visibleEntries: visibleEntries,
              mediaOnly: mediaOnly,
              showFavoritesPill: showFavoritesPill,
              isWideTv: isWideTv,
              isExtraWideTv: isExtraWideTv,
              headerKey: headerKey,
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildHeaderActionPills(
    BuildContext context, {
    required BrowserState state,
    required AppLocalizations strings,
    required ServerConfig? activeServer,
    required List<FavoriteItem> validFavorites,
    required List<FileEntry> visibleEntries,
    required bool mediaOnly,
    required bool showFavoritesPill,
    required bool isWideTv,
    required bool isExtraWideTv,
    required KeyEventResult Function(FocusNode node, KeyEvent e) headerKey,
  }) {
    return <Widget>[
      if (showFavoritesPill) ...[
        TvHeaderPill(
          focusNode: _coordinator.favoritesPillNode,
          compact: !isExtraWideTv,
          icon: validFavorites.isNotEmpty
              ? Icons.star_rounded
              : Icons.star_outline_rounded,
          label: isWideTv
              ? (validFavorites.isEmpty
                    ? strings.favoritesTitle
                    : '${strings.favoritesTitle} ${validFavorites.length}')
              : (validFavorites.isEmpty ? '' : '${validFavorites.length}'),
          tooltip: strings.favoritesTitle,
          highlighted: validFavorites.isNotEmpty,
          onDirectionalKey: (e) => headerKey(_coordinator.favoritesPillNode, e),
          onPressed: () {
            final focusedEntry = visibleEntries.isEmpty
                ? null
                : visibleEntries[_coordinator.focusedIndexNotifier.value.clamp(
                    0,
                    visibleEntries.length - 1,
                  )];
            unawaited(
              _openFavoritesDialog(
                context,
                strings: strings,
                state: state,
                focusedEntry: focusedEntry,
              ),
            );
          },
        ),
        const SizedBox(width: 6),
      ],
      if (activeServer != null) ...[
        TvHeaderPill(
          focusNode: _coordinator.mediaFilterPillNode,
          compact: !isExtraWideTv,
          icon: mediaOnly
              ? Icons.movie_filter_rounded
              : Icons.folder_copy_outlined,
          label: mediaOnly
              ? (isWideTv ? strings.media : strings.mediaTabLabel)
              : strings.all,
          tooltip: mediaOnly
              ? strings.mediaOnlyFilterOnClick
              : strings.showingAllFilesClickFor,
          highlighted: mediaOnly,
          onDirectionalKey: (e) =>
              headerKey(_coordinator.mediaFilterPillNode, e),
          onPressed: () => ref
              .read(appSettingsProvider.notifier)
              .setTvMediaOnlyFilter(!mediaOnly),
        ),
        const SizedBox(width: 6),
        TvHeaderPill(
          focusNode: _coordinator.searchPillNode,
          compact: !isExtraWideTv,
          icon: state.isSearching
              ? Icons.search_off_rounded
              : Icons.search_rounded,
          label: isWideTv
              ? (state.isSearching ? strings.clear : strings.searchAction)
              : '',
          tooltip: strings.searchLibraryAction,
          highlighted: state.isSearching,
          onDirectionalKey: (e) => headerKey(_coordinator.searchPillNode, e),
          onPressed: () {
            if (state.isSearching) {
              unawaited(ref.read(browserProvider.notifier).clearSearch());
            } else {
              unawaited(_openSearchDialog(context, strings, state));
            }
          },
        ),
        const SizedBox(width: 6),
      ],
      TvHeaderPill(
        focusNode: _coordinator.pairPillNode,
        compact: !isExtraWideTv,
        icon: Icons.qr_code_2_rounded,
        label: strings.scanToPair,
        onDirectionalKey: (e) => headerKey(_coordinator.pairPillNode, e),
        onPressed: () => unawaited(_openPairingDialog(context, strings)),
      ),
      const SizedBox(width: 6),
      TvHeaderPill(
        focusNode: _coordinator.settingsPillNode,
        compact: !isExtraWideTv,
        icon: Icons.settings_outlined,
        label: isWideTv ? strings.settings : '',
        tooltip: strings.settings,
        onDirectionalKey: (e) => headerKey(_coordinator.settingsPillNode, e),
        onPressed: () => unawaited(context.push('/settings')),
      ),
    ];
  }

  Widget _buildFooterBar({
    required ThemeData theme,
    required BrowserState state,
    required AppLocalizations strings,
    required List<FileEntry> mediaEntries,
    required List<FileEntry> visibleEntries,
  }) {
    return Row(
      children: [
        ValueListenableBuilder<int>(
          valueListenable: _coordinator.focusedIndexNotifier,
          builder: (context, focusedIdx, _) {
            final clamped = visibleEntries.isEmpty
                ? 0
                : focusedIdx.clamp(0, visibleEntries.length - 1);
            final totalDisplay =
                _coordinator.selectedBucket == 'ALL' &&
                    mediaEntries.length == state.entries.length &&
                    state.total > visibleEntries.length
                ? state.total
                : visibleEntries.length;
            return Text(
              '${visibleEntries.isEmpty ? 0 : clamped + 1} / $totalDisplay',
              style: theme.textTheme.labelMedium?.copyWith(
                color: AppTheme.focusRing,
                fontWeight: FontWeight.w700,
                fontSize: 13.5,
              ),
            );
          },
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Text(
            strings.dPadToMoveOk,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelMedium?.copyWith(
              color: TvPalette.textMuted,
              fontSize: 13,
            ),
          ),
        ),
      ],
    );
  }

  void _openContinueProgress(PlaybackProgress progress) {
    final name = p.posix.basename(progress.remotePath);
    widget.onOpenEntry(
      FileEntry(
        name: name,
        path: progress.remotePath,
        isDir: false,
        size: 0,
        modifiedAt: progress.updatedAt,
        fileType: FileType.video,
      ),
    );
  }

  Future<void> _openSearchDialog(
    BuildContext context,
    AppLocalizations strings,
    BrowserState state,
  ) async {
    final keyword = await showDialog<String>(
      context: context,
      builder: (_) => TvSearchDialog(
        strings: strings,
        initialKeyword: state.searchKeyword,
        isSearching: state.isSearching,
      ),
    );
    if (!mounted) return;
    if (keyword == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _coordinator.searchPillNode.context != null) {
          _coordinator.searchPillNode.requestFocus();
        }
      });
      return;
    }
    if (keyword.isEmpty) {
      _coordinator.parkFocusForDirectoryTransition();
      await ref.read(browserProvider.notifier).clearSearch();
    } else {
      _coordinator.resetBucketToAll();
      _coordinator.parkFocusForDirectoryTransition();
      await ref.read(browserProvider.notifier).search(keyword);
    }
  }

  Future<void> _openPairingDialog(
    BuildContext context,
    AppLocalizations strings,
  ) async {
    final repository = ref.read(coreRepositoryProvider);
    var pairingStarted = false;
    try {
      final session = await repository.startTvPairing();
      pairingStarted = true;
      if (!context.mounted) return;
      final pairingUrl = localizedTvPairingUrl(
        session.url,
        locale: Locale(strings.localeName),
      );
      var paired = await showDialog<ServerConfig>(
        context: context,
        builder: (_) => TvQrPairingDialog(
          pairingUrl: pairingUrl,
          pin: session.pin,
          l10n: strings,
          pollPairedServer: repository.takePairedTvServer,
        ),
      );
      paired ??= await repository.takePairedTvServer();
      if (!mounted) return;
      if (paired == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (_coordinator.pairPillNode.context != null) {
            _coordinator.pairPillNode.requestFocus();
          } else if (_coordinator.emptyActionNode.context != null) {
            _coordinator.emptyActionNode.requestFocus();
          }
        });
        return;
      }
      await ref.read(serverListProvider.notifier).save(paired);
      if (!mounted) return;
      _coordinator.parkFocusForDirectoryTransition();
      await ref.read(browserProvider.notifier).load(path: '/');
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.couldNotStartPairingServer(formatCoreError(error, strings)),
          ),
        ),
      );
    } finally {
      if (pairingStarted) {
        unawaited(
          repository.stopTvPairing().catchError((Object err) {
            debugPrint('TV pairing server cleanup error: $err');
          }),
        );
      }
    }
  }

  Future<void> _openSitePicker(
    BuildContext context,
    List<ServerConfig> servers,
    AppLocalizations strings,
  ) async {
    if (servers.isEmpty) {
      await _openPairingDialog(context, strings);
      return;
    }
    final result = await showDialog<TvSiteManagerResult>(
      context: context,
      builder: (_) => TvSiteManagerDialog(strings: strings),
    );
    if (!mounted) return;
    if (result == TvSiteManagerResult.scanToPair) {
      if (context.mounted) {
        await _openPairingDialog(context, strings);
      }
      return;
    }
    if (result != TvSiteManagerResult.switched) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _coordinator.sitePillNode.context != null) {
          _coordinator.sitePillNode.requestFocus();
        }
      });
    }
  }

  Future<void> _openFavoritesDialog(
    BuildContext context, {
    required AppLocalizations strings,
    required BrowserState state,
    required FileEntry? focusedEntry,
  }) async {
    final picked = await showDialog<FavoriteItem>(
      context: context,
      builder: (_) => TvFavoritesDialog(
        strings: strings,
        currentPath: state.path,
        isAtRoot: state.isAtRoot,
        focusedEntry: focusedEntry,
      ),
    );
    if (!mounted) return;
    if (picked != null) {
      _coordinator.openFavoriteItem(picked);
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _coordinator.favoritesPillNode.context != null) {
        _coordinator.favoritesPillNode.requestFocus();
      }
    });
  }

  Future<void> _openCardActionDialog(
    BuildContext context, {
    required AppLocalizations strings,
    required String serverId,
    required FileEntry entry,
    required FocusNode restoreNode,
    required VoidCallback onOpen,
  }) async {
    final isFavorite = ref
        .read(libraryProvider)
        .isFavorite(serverId, entry.path);
    final action = await showDialog<String>(
      context: context,
      builder: (_) => TvCardActionDialog(
        strings: strings,
        entry: entry,
        isFavorite: isFavorite,
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'favorite':
        _coordinator.toggleFavoriteEntry(serverId, entry, strings);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && restoreNode.context != null) {
            restoreNode.requestFocus();
          }
        });
      case 'open':
        onOpen();
      case 'refresh':
        _coordinator.parkFocusForDirectoryTransition();
        unawaited(ref.read(browserProvider.notifier).refresh());
      default:
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && restoreNode.context != null) {
            restoreNode.requestFocus();
          }
        });
    }
  }
}
