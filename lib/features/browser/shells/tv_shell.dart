import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/tv_directory_helpers.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/library_lists.dart';
import 'package:orbis/features/browser/widgets/scannable_qr_code.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/src/rust/models.dart';

part 'tv/tv_shell_focus.dart';
part 'tv/tv_shell_dialogs.dart';
part 'tv/tv_shell_grid.dart';
part 'tv/tv_shell_widgets.dart';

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

  final ScrollController _gridScrollController = ScrollController(
    keepScrollOffset: false,
  );
  final FocusNode _loadingFocusNode = FocusNode(
    debugLabel: 'tv-loading-anchor',
    skipTraversal: true,
  );
  final FocusNode _emptyActionNode = FocusNode(debugLabel: 'tv-empty-action');
  final FocusNode _errorSecondaryActionNode = FocusNode(
    debugLabel: 'tv-error-secondary-action',
  );
  final FocusNode _sitePillNode = FocusNode(debugLabel: 'tv-hdr-site');
  final FocusNode _favoritesPillNode = FocusNode(
    debugLabel: 'tv-hdr-favorites',
  );
  final FocusNode _mediaFilterPillNode = FocusNode(debugLabel: 'tv-hdr-media');
  final FocusNode _searchPillNode = FocusNode(debugLabel: 'tv-hdr-search');
  final FocusNode _pairPillNode = FocusNode(debugLabel: 'tv-hdr-pair');
  final FocusNode _settingsPillNode = FocusNode(debugLabel: 'tv-hdr-settings');
  late final List<FocusNode> _bucketNodes = List<FocusNode>.generate(
    kTvJumpBuckets.length,
    (i) => FocusNode(debugLabel: 'tv-bucket-${kTvJumpBuckets[i]}'),
    growable: false,
  );

  final Map<String, int> _focusMemory = <String, int>{};
  final Map<int, FocusNode> _cardFocusNodes = <int, FocusNode>{};
  final ValueNotifier<int> _focusedIndexNotifier = ValueNotifier<int>(0);
  int? _pendingFocusIndex;
  int? _lastAttemptedFocusIndex;
  String? _pendingForwardTargetPath;
  int _lastCrossAxisCount = 6;
  double _lastRowExtent = 280.0;
  String? _lastServerId;
  String _lastPath = '';
  int _lastEntryCount = 0;
  int _lastVisibleCount = 0;
  bool _lastMediaOnly = true;
  bool _wasLoading = false;
  bool _lastWasSearching = false;
  String _selectedBucket = 'ALL';
  DateTime? _lastBackAttempt;
  DateTime? _lastBackHandledAt;

  // Cached natural Pinyin/Romaji buckets for the current media-filtered list.
  int _bucketCacheCount = -1;
  String _bucketCacheSignature = '';
  List<String> _cachedEntryBuckets = const <String>[];

  // Recent in-progress items for the unified TV Home shelf.
  String? _continueServerId;
  List<PlaybackProgress> _continueItems = const <PlaybackProgress>[];
  final List<FocusNode> _homeShelfNodes = <FocusNode>[];

  @override
  void initState() {
    super.initState();
    // Cap Flutter decoded image cache on 10-foot TV devices (typically 2-3 GB RAM)
    // so browsing large poster libraries does not bloat Java/native heap.
    if (PaintingBinding.instance.imageCache.maximumSizeBytes >
        64 * 1024 * 1024) {
      PaintingBinding.instance.imageCache.maximumSizeBytes = 64 * 1024 * 1024;
    }
    unawaited(
      ref
          .read(coreRepositoryProvider)
          .setProxyMemoryCap(_tvProxyMemoryCapBytes)
          .catchError((_) {}),
    );
  }

  @override
  void dispose() {
    _focusedIndexNotifier.dispose();
    _gridScrollController.dispose();
    _loadingFocusNode.dispose();
    _emptyActionNode.dispose();
    _errorSecondaryActionNode.dispose();
    _sitePillNode.dispose();
    _favoritesPillNode.dispose();
    _mediaFilterPillNode.dispose();
    _searchPillNode.dispose();
    _pairPillNode.dispose();
    _settingsPillNode.dispose();
    for (final node in _bucketNodes) {
      node.dispose();
    }
    for (final node in _homeShelfNodes) {
      node.dispose();
    }
    for (final node in _cardFocusNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _updateState(VoidCallback fn) => setState(fn);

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

  @override
  Widget build(BuildContext context) {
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
              ).then((_) => _scheduleTvFocusRestoreAfterModal()),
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
                ).then((_) => _scheduleTvFocusRestoreAfterModal()),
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
        final rawError = next.errorMessage!;
        final failedPath = next.pendingTargetPath;
        final currentPath = next.path;
        final serverType = ref.read(activeServerProvider)?.serverType;
        final strings = ref.read(appStringsProvider);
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
      final sid = _continueServerId ?? ref.read(activeServerIdProvider);
      if (mounted && sid != null) {
        unawaited(_loadContinueWatching(sid));
      }
    });
    final theme = Theme.of(context);
    final state = ref.watch(browserProvider);
    final mediaOnly = ref.watch(
      appSettingsProvider.select((s) => s.tvMediaOnlyFilter),
    );
    final strings = ref.watch(appStringsProvider);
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
    if (activeId != _lastServerId) {
      _lastServerId = activeId;
      _focusMemory.clear();
      _selectedBucket = 'ALL';
      _pendingFocusIndex = null;
      _lastAttemptedFocusIndex = null;
      _pendingForwardTargetPath = null;
      _focusedIndexNotifier.value = 0;
      _lastPath = '';
      _lastEntryCount = 0;
      _lastVisibleCount = 0;
    }
    if (activeServer?.id != _continueServerId) {
      final sid = activeServer?.id;
      _continueServerId = sid;
      _continueItems = const <PlaybackProgress>[];
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_loadContinueWatching(sid));
      });
    }

    final pathChanged = !state.isLoading && state.path != _lastPath;
    if (pathChanged) {
      _selectedBucket = 'ALL';
      _lastBackHandledAt = null;
      _pendingFocusIndex = null;
      _lastAttemptedFocusIndex = null;
    }
    final mediaEntries = filterTvMediaEntries(
      state.entries,
      mediaOnly: mediaOnly,
    );
    final siblingCoverPath = _findSiblingCoverPath(state.entries);
    final visibleEntries = _visibleEntriesFromMedia(mediaEntries, state);
    _syncFocusOnDirectoryChange(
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
        ? _naturalBucketsFor(mediaEntries).toSet()
        : const <String>{};
    final showHomeShelf =
        activeServer != null &&
        !state.isLoading &&
        state.isAtRoot &&
        !state.isSearching &&
        (_continueItems.isNotEmpty || validFavorites.isNotEmpty);
    _ensureHomeShelfNodes(
      showHomeShelf ? _continueItems.length + validFavorites.length : 0,
    );
    final hiddenByMediaFilter =
        mediaOnly && state.entries.isNotEmpty && mediaEntries.isEmpty;
    final showFavoritesPill = activeServer != null || validFavorites.isNotEmpty;

    final activeHeaderNodes = <FocusNode>[
      _sitePillNode,
      if (showFavoritesPill) _favoritesPillNode,
      if (activeServer != null) _mediaFilterPillNode,
      if (activeServer != null) _searchPillNode,
      _pairPillNode,
      _settingsPillNode,
    ];

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _handleBackStep(state, strings, allowExit: true);
        }
      },
      child: Focus(
        // Critical: never let the full-screen wrapper itself receive D-pad focus
        // (which previously caused invisible focus escape on Right/Left/Down).
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (node, event) {
          // Note: Android TV remote BACK (`LogicalKeyboardKey.goBack`) is
          // handled exclusively by `PopScope` above to avoid double-popping.
          if (event is KeyDownEvent &&
              (event.logicalKey == LogicalKeyboardKey.escape ||
                  event.logicalKey == LogicalKeyboardKey.backspace)) {
            _handleBackStep(state, strings, allowExit: false);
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
                  Color(0xFF13223D),
                  Color(0xFF0A101D),
                  Color(0xFF060911),
                ],
              ),
            ),
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(32, 18, 32, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Fixed 44dp top bar prevents any focus-border layout jitter.
                    SizedBox(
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
                            _TvHeaderPill(
                              focusNode: _sitePillNode,
                              compact: !isExtraWideTv,
                              icon: Icons.cloud_outlined,
                              label:
                                  activeServer?.name ?? (strings.l10n.noServer),
                              highlighted: activeServer != null,
                              maxLabelWidth: isExtraWideTv
                                  ? 156
                                  : (isWideTv ? 128 : 104),
                              onDirectionalKey: (e) => _handleHeaderKeyEvent(
                                current: _sitePillNode,
                                headerNodes: activeHeaderNodes,
                                event: e,
                                showHomeShelf: showHomeShelf,
                                showIndexStrip: showIndexStrip,
                                visibleCount: visibleEntries.length,
                              ),
                              onPressed: () => unawaited(
                                _openSitePicker(
                                  context,
                                  servers,
                                  activeId,
                                  strings,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                state.isSearching
                                    ? (strings.l10n.search(state.searchKeyword))
                                    : state.path == '/'
                                    ? (strings.l10n.home)
                                    : formatMiddleEllipsisPath(
                                        state.path,
                                        maxChars: isWideTv ? 44 : 26,
                                      ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: state.isSearching
                                      ? AppTheme.focusRing
                                      : Colors.white60,
                                  fontSize: 15,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            if (showFavoritesPill) ...[
                              _TvHeaderPill(
                                focusNode: _favoritesPillNode,
                                compact: !isExtraWideTv,
                                icon: validFavorites.isNotEmpty
                                    ? Icons.star_rounded
                                    : Icons.star_outline_rounded,
                                label: isWideTv
                                    ? (validFavorites.isEmpty
                                          ? strings.favoritesTitle
                                          : '${strings.favoritesTitle} ${validFavorites.length}')
                                    : (validFavorites.isEmpty
                                          ? ''
                                          : '${validFavorites.length}'),
                                tooltip: strings.favoritesTitle,
                                highlighted: validFavorites.isNotEmpty,
                                onDirectionalKey: (e) => _handleHeaderKeyEvent(
                                  current: _favoritesPillNode,
                                  headerNodes: activeHeaderNodes,
                                  event: e,
                                  showHomeShelf: showHomeShelf,
                                  showIndexStrip: showIndexStrip,
                                  visibleCount: visibleEntries.length,
                                ),
                                onPressed: () {
                                  final focusedEntry = visibleEntries.isEmpty
                                      ? null
                                      : visibleEntries[_focusedIndexNotifier
                                            .value
                                            .clamp(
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
                              _TvHeaderPill(
                                focusNode: _mediaFilterPillNode,
                                compact: !isExtraWideTv,
                                icon: mediaOnly
                                    ? Icons.movie_filter_rounded
                                    : Icons.folder_copy_outlined,
                                label: mediaOnly
                                    ? (isWideTv
                                          ? (strings.l10n.media)
                                          : (strings.l10n.media2))
                                    : (strings.l10n.all),
                                tooltip: mediaOnly
                                    ? (strings.l10n.mediaOnlyFilterOnClick)
                                    : (strings.l10n.showingAllFilesClickFor),
                                highlighted: mediaOnly,
                                onDirectionalKey: (e) => _handleHeaderKeyEvent(
                                  current: _mediaFilterPillNode,
                                  headerNodes: activeHeaderNodes,
                                  event: e,
                                  showHomeShelf: showHomeShelf,
                                  showIndexStrip: showIndexStrip,
                                  visibleCount: visibleEntries.length,
                                ),
                                onPressed: () {
                                  ref
                                      .read(appSettingsProvider.notifier)
                                      .setTvMediaOnlyFilter(!mediaOnly);
                                },
                              ),
                              const SizedBox(width: 6),
                              _TvHeaderPill(
                                focusNode: _searchPillNode,
                                compact: !isExtraWideTv,
                                icon: state.isSearching
                                    ? Icons.search_off_rounded
                                    : Icons.search_rounded,
                                label: isWideTv
                                    ? (state.isSearching
                                          ? (strings.l10n.clear)
                                          : (strings.l10n.search2))
                                    : '',
                                tooltip: strings.l10n.search3,
                                highlighted: state.isSearching,
                                onDirectionalKey: (e) => _handleHeaderKeyEvent(
                                  current: _searchPillNode,
                                  headerNodes: activeHeaderNodes,
                                  event: e,
                                  showHomeShelf: showHomeShelf,
                                  showIndexStrip: showIndexStrip,
                                  visibleCount: visibleEntries.length,
                                ),
                                onPressed: () {
                                  if (state.isSearching) {
                                    unawaited(
                                      ref
                                          .read(browserProvider.notifier)
                                          .clearSearch(),
                                    );
                                  } else {
                                    unawaited(
                                      _openSearchDialog(
                                        context,
                                        strings,
                                        state,
                                      ),
                                    );
                                  }
                                },
                              ),
                              const SizedBox(width: 6),
                            ],
                            _TvHeaderPill(
                              focusNode: _pairPillNode,
                              compact: !isExtraWideTv,
                              icon: Icons.qr_code_2_rounded,
                              label: strings.l10n.scanToPair,
                              onDirectionalKey: (e) => _handleHeaderKeyEvent(
                                current: _pairPillNode,
                                headerNodes: activeHeaderNodes,
                                event: e,
                                showHomeShelf: showHomeShelf,
                                showIndexStrip: showIndexStrip,
                                visibleCount: visibleEntries.length,
                              ),
                              onPressed: () => unawaited(
                                _openPairingDialog(context, strings),
                              ),
                            ),
                            const SizedBox(width: 6),
                            _TvHeaderPill(
                              focusNode: _settingsPillNode,
                              compact: !isExtraWideTv,
                              icon: Icons.settings_outlined,
                              label: isWideTv ? strings.settingsTitle : '',
                              tooltip: strings.settingsTitle,
                              onDirectionalKey: (e) => _handleHeaderKeyEvent(
                                current: _settingsPillNode,
                                headerNodes: activeHeaderNodes,
                                event: e,
                                showHomeShelf: showHomeShelf,
                                showIndexStrip: showIndexStrip,
                                visibleCount: visibleEntries.length,
                              ),
                              onPressed: () => context.push('/settings'),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    // Silent always-mounted focus anchor that holds D-pad focus
                    // during directory loading transitions so unmounting the
                    // GridView never bounces focus onto top-bar pills (e.g. Search).
                    Focus(
                      focusNode: _loadingFocusNode,
                      skipTraversal: true,
                      onKeyEvent: (_, event) {
                        if (!state.isLoading) return KeyEventResult.ignored;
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
                    ),
                    if (state.isLoading) ...[
                      const SizedBox(height: 108),
                      const SizedBox(height: 12),
                    ] else if (visibleEntries.isNotEmpty) ...[
                      RepaintBoundary(
                        child: ValueListenableBuilder<int>(
                          valueListenable: _focusedIndexNotifier,
                          builder: (context, focusedIdx, _) {
                            final clamped = focusedIdx.clamp(
                              0,
                              visibleEntries.length - 1,
                            );
                            final focusedEntry = visibleEntries[clamped];
                            return _TvHeroBanner(
                              entry: focusedEntry,
                              fallbackCoverPath:
                                  !focusedEntry.isDir &&
                                      focusedEntry.fileType == FileType.video
                                  ? siblingCoverPath
                                  : null,
                              isZh: strings.isZh,
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (showHomeShelf) ...[
                      _TvHomeShelf(
                        continueItems: _continueItems,
                        favoriteItems: validFavorites,
                        servers: servers,
                        nodes: _homeShelfNodes,
                        isZh: strings.isZh,
                        onMoveUp: () => _sitePillNode.requestFocus(),
                        onMoveDown: () {
                          if (showIndexStrip) {
                            _focusSelectedBucketChip();
                          } else {
                            _focusPrimaryContentOrEmpty(visibleEntries.length);
                          }
                        },
                        onSelectContinue: (progress) {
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
                        },
                        onSelectFavorite: _openFavoriteItem,
                      ),
                      const SizedBox(height: 10),
                    ],
                    if (showIndexStrip) ...[
                      _TvAlphabetStrip(
                        selectedBucket: _selectedBucket,
                        populatedBuckets: populatedBuckets,
                        hasMore: state.hasMore,
                        isZh: strings.isZh,
                        nodes: _bucketNodes,
                        onSelect: _selectBucket,
                        onMoveUp: () {
                          if (showHomeShelf && _homeShelfNodes.isNotEmpty) {
                            TvLinearFocusHelper.focusAndReveal(
                              _homeShelfNodes.first,
                            );
                          } else {
                            _sitePillNode.requestFocus();
                          }
                        },
                        onMoveDown: () =>
                            _focusPrimaryContentOrEmpty(visibleEntries.length),
                      ),
                      const SizedBox(height: 10),
                    ],
                    Expanded(
                      child: _buildTvContentArea(
                        context: context,
                        state: state,
                        strings: strings,
                        activeServer: activeServer,
                        library: library,
                        visibleEntries: visibleEntries,
                        hiddenByMediaFilter: hiddenByMediaFilter,
                        showIndexStrip: showIndexStrip,
                        showHomeShelf: showHomeShelf,
                        siblingCoverPath: siblingCoverPath,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        ValueListenableBuilder<int>(
                          valueListenable: _focusedIndexNotifier,
                          builder: (context, focusedIdx, _) {
                            final clamped = visibleEntries.isEmpty
                                ? 0
                                : focusedIdx.clamp(
                                    0,
                                    visibleEntries.length - 1,
                                  );
                            final totalDisplay =
                                _selectedBucket == 'ALL' &&
                                    mediaEntries.length ==
                                        state.entries.length &&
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
                            strings.l10n.dPadToMoveOk,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: Colors.white54,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
