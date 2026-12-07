import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/tv_directory_helpers.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/scannable_qr_code.dart';
import 'package:orbis/src/rust/models.dart';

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

  final ScrollController _gridScrollController = ScrollController();
  final FocusNode _sitePillNode = FocusNode(debugLabel: 'tv-hdr-site');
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
  String _lastPath = '';
  int _lastEntryCount = 0;
  bool _lastMediaOnly = true;
  String _selectedBucket = 'ALL';
  DateTime? _lastBackAttempt;
  DateTime? _lastBackHandledAt;

  // Cached natural Pinyin/Romaji buckets for the current media-filtered list.
  int _bucketCacheCount = -1;
  String _bucketCacheSignature = '';
  List<String> _cachedEntryBuckets = const <String>[];

  @override
  void initState() {
    super.initState();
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
    _sitePillNode.dispose();
    _mediaFilterPillNode.dispose();
    _searchPillNode.dispose();
    _pairPillNode.dispose();
    _settingsPillNode.dispose();
    for (final node in _bucketNodes) {
      node.dispose();
    }
    for (final node in _cardFocusNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  FocusNode _nodeForIndex(int index) {
    return _cardFocusNodes.putIfAbsent(
      index,
      () => FocusNode(debugLabel: 'tv-card-$index'),
    );
  }

  void _pruneFocusNodes(int activeCount, {int? keepAround}) {
    final obsoleteKeys = _cardFocusNodes.entries
        .where((e) {
          if (e.value.hasFocus) return false;
          if (e.key >= activeCount) return true;
          if (keepAround != null &&
              e.key != 0 &&
              (e.key - keepAround).abs() > 80) {
            return true;
          }
          return false;
        })
        .map((e) => e.key)
        .toList(growable: false);
    for (final key in obsoleteKeys) {
      _cardFocusNodes.remove(key)?.dispose();
    }
  }

  List<String> _naturalBucketsFor(List<FileEntry> mediaEntries) {
    final sig = mediaEntries.isEmpty
        ? ''
        : '${mediaEntries.first.path}|${mediaEntries.last.path}|${mediaEntries.length}';
    if (_bucketCacheCount == mediaEntries.length &&
        _bucketCacheSignature == sig &&
        _cachedEntryBuckets.length == mediaEntries.length) {
      return _cachedEntryBuckets;
    }
    _bucketCacheCount = mediaEntries.length;
    _bucketCacheSignature = sig;
    if (mediaEntries.isEmpty) {
      _cachedEntryBuckets = const <String>[];
      return _cachedEntryBuckets;
    }
    try {
      final names = mediaEntries.map((e) => e.name).toList(growable: false);
      _cachedEntryBuckets = ref
          .read(coreRepositoryProvider)
          .classifyEntryBuckets(names);
    } catch (_) {
      _cachedEntryBuckets = mediaEntries
          .map((e) => initialBucketForName(e.name))
          .toList(growable: false);
    }
    return _cachedEntryBuckets;
  }

  List<FileEntry> _visibleEntriesFromMedia(
    List<FileEntry> mediaEntries,
    BrowserState state,
  ) {
    if (_selectedBucket == 'ALL' || state.isSearching) {
      return mediaEntries;
    }
    final buckets = _naturalBucketsFor(mediaEntries);
    return filterEntriesByNaturalBuckets(
      mediaEntries,
      buckets,
      _selectedBucket,
    );
  }

  void _syncFocusOnDirectoryChange(
    BrowserState state, {
    required List<FileEntry> visible,
    required bool mediaOnly,
  }) {
    if (state.isLoading) return;
    final pathChanged = state.path != _lastPath;
    final becameNonEmpty = _lastEntryCount == 0 && state.entries.isNotEmpty;
    final filterChanged = mediaOnly != _lastMediaOnly;
    if (!pathChanged && !becameNonEmpty && !filterChanged) {
      _lastEntryCount = state.entries.length;
      return;
    }
    _lastPath = state.path;
    _lastEntryCount = state.entries.length;
    _lastMediaOnly = mediaOnly;
    if (pathChanged) {
      _selectedBucket = 'ALL';
      _lastBackHandledAt = null;
    }
    _pruneFocusNodes(visible.length);
    if (visible.isEmpty) {
      _focusedIndexNotifier.value = 0;
      return;
    }
    // Always restore parent focus position when returning, or start cleanly at
    // index 0 when entering a new directory (never auto-jump to another file).
    final remembered = _focusMemory[state.path] ?? 0;
    final targetIndex = remembered.clamp(0, visible.length - 1);
    _focusedIndexNotifier.value = targetIndex;
    if (pathChanged || becameNonEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (targetIndex == 0 &&
            _gridScrollController.hasClients &&
            _gridScrollController.offset > 0) {
          _gridScrollController.jumpTo(0);
        }
        _nodeForIndex(targetIndex).requestFocus();
      });
    }
  }

  void _selectBucket(String bucket) {
    if (_selectedBucket == bucket) return;
    _focusedIndexNotifier.value = 0;
    setState(() {
      _selectedBucket = bucket;
    });
    if (_gridScrollController.hasClients && _gridScrollController.offset > 0) {
      _gridScrollController.jumpTo(0);
    }
    if (bucket != 'ALL') {
      final current = ref.read(browserProvider);
      if (current.hasMore && !current.isLoading && !current.isLoadingMore) {
        unawaited(ref.read(browserProvider.notifier).loadAllForFilter());
      }
    }
  }

  void _focusFirstGridItem(int visibleCount) {
    if (visibleCount <= 0) return;
    if (_gridScrollController.hasClients && _gridScrollController.offset > 0) {
      _gridScrollController.jumpTo(0);
    }
    _focusedIndexNotifier.value = 0;
    final firstNode = _nodeForIndex(0);
    if (firstNode.context != null) {
      firstNode.requestFocus();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _nodeForIndex(0).requestFocus();
      });
    }
  }

  void _focusSelectedBucketChip() {
    final idx = kTvJumpBuckets
        .indexOf(_selectedBucket)
        .clamp(0, _bucketNodes.length - 1);
    _bucketNodes[idx].requestFocus();
  }

  KeyEventResult _handleHeaderKeyEvent({
    required FocusNode current,
    required List<FocusNode> headerNodes,
    required KeyEvent event,
    required bool showIndexStrip,
    required int visibleCount,
  }) {
    return TvLinearFocusHelper.handleRowKey(
      event,
      current: current,
      nodes: headerNodes,
      onMoveDown: () {
        if (showIndexStrip) {
          _focusSelectedBucketChip();
        } else {
          _focusFirstGridItem(visibleCount);
        }
      },
      clampHorizontal: true,
      clampUp: true,
      clampDown: true,
    );
  }

  Future<void> _openSearchDialog(
    BuildContext context,
    AppStrings strings,
    BrowserState state,
  ) async {
    final controller = TextEditingController(text: state.searchKeyword);
    final keyword = await showDialog<String>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: const Color(0xFF141B29),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
        ),
        title: Row(
          children: [
            const Icon(Icons.search_rounded, color: AppTheme.focusRing),
            const SizedBox(width: 10),
            Text(
              strings.isZh ? '搜索媒体库' : 'Search Media Library',
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 440,
          child: TextField(
            controller: controller,
            autofocus: true,
            style: const TextStyle(color: Colors.white),
            decoration: InputDecoration(
              hintText: strings.isZh
                  ? '输入片名 / 番剧关键字，按确认键搜索'
                  : 'Type movie or anime title and press Enter',
              hintStyle: const TextStyle(color: Colors.white38),
              prefixIcon: const Icon(Icons.search, color: Colors.white54),
            ),
            onSubmitted: (val) => Navigator.of(dialogCtx).pop(val.trim()),
          ),
        ),
        actions: [
          if (state.isSearching)
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(''),
              child: Text(strings.isZh ? '清除搜索' : 'Clear'),
            ),
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: Text(strings.cancel),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogCtx).pop(controller.text.trim()),
            child: Text(strings.isZh ? '搜索' : 'Search'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (!mounted || keyword == null) return;
    if (keyword.isEmpty) {
      await ref.read(browserProvider.notifier).clearSearch();
    } else {
      setState(() => _selectedBucket = 'ALL');
      await ref.read(browserProvider.notifier).search(keyword);
    }
  }

  void _handleBackStep(
    BrowserState state,
    AppStrings strings, {
    required bool allowExit,
  }) {
    final now = DateTime.now();
    // Guard against duplicate key+system-pop delivery on the same remote press.
    if (_lastBackHandledAt != null &&
        now.difference(_lastBackHandledAt!) <
            const Duration(milliseconds: 180)) {
      return;
    }
    _lastBackHandledAt = now;

    if (state.isSearching) {
      unawaited(ref.read(browserProvider.notifier).clearSearch());
      return;
    }
    if (_selectedBucket != 'ALL') {
      _selectBucket('ALL');
      return;
    }
    if (!state.isAtRoot) {
      unawaited(ref.read(browserProvider.notifier).goUp());
      return;
    }
    if (!allowExit) return;

    if (_lastBackAttempt != null &&
        now.difference(_lastBackAttempt!) < const Duration(seconds: 2)) {
      SystemNavigator.pop();
      return;
    }
    _lastBackAttempt = now;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(
            strings.isZh ? '再按一次返回退出 Orbis' : 'Press BACK again to exit Orbis',
          ),
        ),
      );
  }

  void _enterDir(BrowserState state, int index, FileEntry entry) {
    _focusMemory[state.path] = index;
    ref.read(browserProvider.notifier).enterDirectory(entry);
  }

  Future<void> _openPairingDialog(
    BuildContext context,
    AppStrings strings,
  ) async {
    try {
      final session = await ref.read(coreRepositoryProvider).startTvPairing();
      if (!context.mounted) return;
      final pairingUrl = localizedTvPairingUrl(session.url, isZh: strings.isZh);
      await showDialog<void>(
        context: context,
        builder: (_) => TvQrPairingDialog(
          pairingUrl: pairingUrl,
          pin: session.pin,
          isZh: strings.isZh,
        ),
      );
      if (!mounted) return;
      await ref.read(serverListProvider.notifier).reload();
      final activeId = ref.read(activeServerIdProvider);
      if (mounted && activeId != null) {
        await ref.read(browserProvider.notifier).load(path: '/');
      }
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.isZh
                ? '无法启动扫码配对服务：$error'
                : 'Could not start pairing server: $error',
          ),
        ),
      );
    }
  }

  Future<void> _openSitePicker(
    BuildContext context,
    List<ServerConfig> servers,
    String? activeId,
    AppStrings strings,
  ) async {
    if (servers.isEmpty) {
      await _openPairingDialog(context, strings);
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF141B29),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
        ),
        title: Text(
          strings.isZh ? '切换媒体站点' : 'Switch Media Server',
          style: const TextStyle(
            color: Colors.white,
            fontSize: 22,
            fontWeight: FontWeight.w700,
          ),
        ),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final server in servers)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(
                          color: server.id == activeId
                              ? AppTheme.focusRing
                              : Colors.white.withValues(alpha: 0.08),
                          width: 1.5,
                        ),
                      ),
                      tileColor: server.id == activeId
                          ? AppTheme.focusRing.withValues(alpha: 0.16)
                          : Colors.white.withValues(alpha: 0.04),
                      leading: Icon(
                        server.serverType == ServerType.openList
                            ? Icons.cloud_outlined
                            : Icons.storage_rounded,
                        color: server.id == activeId
                            ? AppTheme.focusRing
                            : Colors.white70,
                      ),
                      title: Text(
                        server.name,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                        ),
                      ),
                      subtitle: Text(
                        server.baseUrl,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 12.5,
                        ),
                      ),
                      trailing: server.id == activeId
                          ? const Icon(
                              Icons.check_circle_rounded,
                              color: AppTheme.focusRing,
                            )
                          : null,
                      onTap: () {
                        ref
                            .read(activeServerIdProvider.notifier)
                            .select(server.id);
                        Navigator.of(dialogContext).pop();
                      },
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<bool>(browserProvider.select((s) => s.requiresPassword), (
      prev,
      next,
    ) {
      if (next && prev != true) {
        final targetPath = ref.read(browserProvider).path;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            unawaited(
              BrowserEntryActions.promptFolderPassword(
                context,
                ref,
                path: targetPath,
              ),
            );
          }
        });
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
    final activeId = ref.watch(activeServerIdProvider);
    final activeServer = servers
        .where((s) => s.id == activeId)
        .cast<ServerConfig?>()
        .firstOrNull;

    final pathChanged = !state.isLoading && state.path != _lastPath;
    if (pathChanged) {
      _selectedBucket = 'ALL';
      _lastBackHandledAt = null;
    }
    final mediaEntries = filterTvMediaEntries(
      state.entries,
      mediaOnly: mediaOnly,
    );
    final visibleEntries = _visibleEntriesFromMedia(mediaEntries, state);
    _syncFocusOnDirectoryChange(
      state,
      visible: visibleEntries,
      mediaOnly: mediaOnly,
    );
    final isWideTv = MediaQuery.sizeOf(context).width >= 940;
    final showIndexStrip =
        activeServer != null &&
        !state.isSearching &&
        (state.total >= 50 || mediaEntries.length >= 50);
    final hiddenByMediaFilter =
        mediaOnly && state.entries.isNotEmpty && mediaEntries.isEmpty;

    final activeHeaderNodes = <FocusNode>[
      _sitePillNode,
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
                              compact: !isWideTv,
                              icon: Icons.cloud_outlined,
                              label:
                                  activeServer?.name ??
                                  (strings.isZh ? '未连接站点' : 'No Server'),
                              highlighted: activeServer != null,
                              maxLabelWidth: isWideTv ? 156 : 104,
                              onDirectionalKey: (e) => _handleHeaderKeyEvent(
                                current: _sitePillNode,
                                headerNodes: activeHeaderNodes,
                                event: e,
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
                                    ? (strings.isZh
                                          ? '搜索：${state.searchKeyword}'
                                          : 'Search: ${state.searchKeyword}')
                                    : state.path == '/'
                                    ? (strings.isZh ? '根目录' : 'Home')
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
                            const SizedBox(width: 8),
                            if (activeServer != null) ...[
                              _TvHeaderPill(
                                focusNode: _mediaFilterPillNode,
                                compact: !isWideTv,
                                icon: mediaOnly
                                    ? Icons.movie_filter_rounded
                                    : Icons.folder_copy_outlined,
                                label: mediaOnly
                                    ? (strings.isZh
                                          ? (isWideTv ? '仅媒体' : '媒体')
                                          : 'Media')
                                    : (strings.isZh ? '全部' : 'All'),
                                tooltip: mediaOnly
                                    ? (strings.isZh
                                          ? '当前仅显示媒体文件，点击显示全部'
                                          : 'Media-only filter on; click to show all')
                                    : (strings.isZh
                                          ? '当前显示全部文件，点击仅显示媒体'
                                          : 'Showing all files; click for media only'),
                                highlighted: mediaOnly,
                                onDirectionalKey: (e) => _handleHeaderKeyEvent(
                                  current: _mediaFilterPillNode,
                                  headerNodes: activeHeaderNodes,
                                  event: e,
                                  showIndexStrip: showIndexStrip,
                                  visibleCount: visibleEntries.length,
                                ),
                                onPressed: () {
                                  ref
                                      .read(appSettingsProvider.notifier)
                                      .setTvMediaOnlyFilter(!mediaOnly);
                                },
                              ),
                              const SizedBox(width: 8),
                              _TvHeaderPill(
                                focusNode: _searchPillNode,
                                compact: !isWideTv,
                                icon: state.isSearching
                                    ? Icons.search_off_rounded
                                    : Icons.search_rounded,
                                label: isWideTv
                                    ? (state.isSearching
                                          ? (strings.isZh ? '退出搜索' : 'Clear')
                                          : (strings.isZh ? '搜索' : 'Search'))
                                    : '',
                                tooltip: strings.isZh ? '搜索媒体库' : 'Search',
                                highlighted: state.isSearching,
                                onDirectionalKey: (e) => _handleHeaderKeyEvent(
                                  current: _searchPillNode,
                                  headerNodes: activeHeaderNodes,
                                  event: e,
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
                              const SizedBox(width: 8),
                            ],
                            _TvHeaderPill(
                              focusNode: _pairPillNode,
                              compact: !isWideTv,
                              icon: Icons.qr_code_2_rounded,
                              label: strings.isZh ? '扫码配对' : 'Scan to pair',
                              onDirectionalKey: (e) => _handleHeaderKeyEvent(
                                current: _pairPillNode,
                                headerNodes: activeHeaderNodes,
                                event: e,
                                showIndexStrip: showIndexStrip,
                                visibleCount: visibleEntries.length,
                              ),
                              onPressed: () => unawaited(
                                _openPairingDialog(context, strings),
                              ),
                            ),
                            const SizedBox(width: 8),
                            _TvHeaderPill(
                              focusNode: _settingsPillNode,
                              compact: !isWideTv,
                              icon: Icons.settings_outlined,
                              label: isWideTv ? strings.settingsTitle : '',
                              tooltip: 'Settings',
                              onDirectionalKey: (e) => _handleHeaderKeyEvent(
                                current: _settingsPillNode,
                                headerNodes: activeHeaderNodes,
                                event: e,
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
                    if (visibleEntries.isNotEmpty) ...[
                      RepaintBoundary(
                        child: ValueListenableBuilder<int>(
                          valueListenable: _focusedIndexNotifier,
                          builder: (context, focusedIdx, _) {
                            final clamped = focusedIdx.clamp(
                              0,
                              visibleEntries.length - 1,
                            );
                            return _TvHeroBanner(
                              entry: visibleEntries[clamped],
                              isZh: strings.isZh,
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (showIndexStrip) ...[
                      _TvAlphabetStrip(
                        selectedBucket: _selectedBucket,
                        isZh: strings.isZh,
                        nodes: _bucketNodes,
                        onSelect: _selectBucket,
                        onMoveUp: () => _sitePillNode.requestFocus(),
                        onMoveDown: () =>
                            _focusFirstGridItem(visibleEntries.length),
                      ),
                      const SizedBox(height: 10),
                    ],
                    Expanded(
                      child: state.isLoading
                          ? const Center(child: CircularProgressIndicator())
                          : visibleEntries.isEmpty
                          ? Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (_selectedBucket != 'ALL' &&
                                      state.isLoadingMore)
                                    const SizedBox(
                                      width: 36,
                                      height: 36,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 3,
                                      ),
                                    )
                                  else
                                    Icon(
                                      activeServer == null
                                          ? Icons.qr_code_scanner_rounded
                                          : hiddenByMediaFilter
                                          ? Icons.movie_filter_outlined
                                          : Icons.folder_open_rounded,
                                      size: 56,
                                      color: Colors.white38,
                                    ),
                                  const SizedBox(height: 14),
                                  Text(
                                    activeServer == null
                                        ? (strings.isZh
                                              ? '使用右上角「扫码配对」添加 OpenList / WebDAV 站点'
                                              : 'Use "Scan to pair" above to add an OpenList / WebDAV site')
                                        : _selectedBucket != 'ALL' &&
                                              state.isLoadingMore
                                        ? (strings.isZh
                                              ? '正在加载完整目录索引，请稍候…'
                                              : 'Loading full directory index…')
                                        : hiddenByMediaFilter
                                        ? (strings.isZh
                                              ? '当前目录暂无媒体文件（已隐藏 ${state.entries.length} 个非媒体文件）'
                                              : 'No media files here (${state.entries.length} non-media files hidden)')
                                        : _selectedBucket != 'ALL'
                                        ? (strings.isZh
                                              ? '此目录中暂无 "$_selectedBucket" 开头项'
                                              : 'No "$_selectedBucket" items in this folder')
                                        : (strings.isZh
                                              ? '此目录暂无内容'
                                              : 'This folder is empty'),
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 17,
                                    ),
                                  ),
                                  if (activeServer == null) ...[
                                    const SizedBox(height: 20),
                                    _TvHeaderPill(
                                      icon: Icons.qr_code_2_rounded,
                                      label: strings.isZh
                                          ? '扫码配对添加站点'
                                          : 'Scan QR to Add Site',
                                      highlighted: true,
                                      autofocus: true,
                                      onPressed: () => unawaited(
                                        _openPairingDialog(context, strings),
                                      ),
                                    ),
                                  ] else if (hiddenByMediaFilter) ...[
                                    const SizedBox(height: 18),
                                    _TvHeaderPill(
                                      icon: Icons.folder_copy_outlined,
                                      label: strings.isZh
                                          ? '切换为显示全部文件'
                                          : 'Show All Files',
                                      highlighted: true,
                                      autofocus: true,
                                      onPressed: () => ref
                                          .read(appSettingsProvider.notifier)
                                          .setTvMediaOnlyFilter(false),
                                    ),
                                  ],
                                ],
                              ),
                            )
                          : LayoutBuilder(
                              builder: (context, constraints) {
                                final gridWidth = (constraints.maxWidth - 12)
                                    .clamp(240.0, 4000.0);
                                final crossAxisCount =
                                    ((gridWidth + 16) / (230 + 16))
                                        .ceil()
                                        .clamp(2, 8);
                                return NotificationListener<ScrollNotification>(
                                  onNotification: (notification) {
                                    if (_selectedBucket == 'ALL' &&
                                        state.hasMore &&
                                        !state.isLoadingMore &&
                                        notification.metrics.extentAfter <
                                            600) {
                                      unawaited(
                                        ref
                                            .read(browserProvider.notifier)
                                            .loadMore(),
                                      );
                                    }
                                    return false;
                                  },
                                  child: GridView.builder(
                                    controller: _gridScrollController,
                                    padding: const EdgeInsets.fromLTRB(
                                      6,
                                      6,
                                      6,
                                      14,
                                    ),
                                    gridDelegate:
                                        SliverGridDelegateWithFixedCrossAxisCount(
                                          crossAxisCount: crossAxisCount,
                                          mainAxisSpacing: 16,
                                          crossAxisSpacing: 16,
                                          childAspectRatio: 0.84,
                                        ),
                                    itemCount:
                                        visibleEntries.length +
                                        (_selectedBucket == 'ALL' &&
                                                state.hasMore
                                            ? 1
                                            : 0),
                                    itemBuilder: (context, index) {
                                      if (index >= visibleEntries.length) {
                                        return const Center(
                                          child: CircularProgressIndicator(),
                                        );
                                      }
                                      final entry = visibleEntries[index];
                                      final lastRow =
                                          (visibleEntries.length - 1) ~/
                                          crossAxisCount;
                                      final myRow = index ~/ crossAxisCount;
                                      final myCol = index % crossAxisCount;
                                      return RepaintBoundary(
                                        child: _TvCard(
                                          entry: entry,
                                          isZh: strings.isZh,
                                          focusNode: _nodeForIndex(index),
                                          onDirectionalKey: (event) {
                                            if (event is! KeyDownEvent) {
                                              return KeyEventResult.ignored;
                                            }
                                            final key = event.logicalKey;
                                            if (key ==
                                                    LogicalKeyboardKey
                                                        .arrowUp &&
                                                myRow == 0) {
                                              if (showIndexStrip) {
                                                _focusSelectedBucketChip();
                                              } else {
                                                _sitePillNode.requestFocus();
                                              }
                                              return KeyEventResult.handled;
                                            }
                                            if (key ==
                                                    LogicalKeyboardKey
                                                        .arrowLeft &&
                                                myCol == 0) {
                                              return KeyEventResult.handled;
                                            }
                                            if (key ==
                                                    LogicalKeyboardKey
                                                        .arrowRight &&
                                                (myCol == crossAxisCount - 1 ||
                                                    index ==
                                                        visibleEntries.length -
                                                            1)) {
                                              return KeyEventResult.handled;
                                            }
                                            if (key ==
                                                    LogicalKeyboardKey
                                                        .arrowDown &&
                                                index + crossAxisCount >=
                                                    visibleEntries.length) {
                                              if (myRow < lastRow) {
                                                _nodeForIndex(
                                                  visibleEntries.length - 1,
                                                ).requestFocus();
                                              }
                                              return KeyEventResult.handled;
                                            }
                                            return KeyEventResult.ignored;
                                          },
                                          onFocused: () {
                                            if (_selectedBucket == 'ALL') {
                                              _focusMemory[state.path] = index;
                                            }
                                            if (_focusedIndexNotifier.value !=
                                                index) {
                                              _focusedIndexNotifier.value =
                                                  index;
                                            }
                                            if (_cardFocusNodes.length > 160) {
                                              _pruneFocusNodes(
                                                visibleEntries.length,
                                                keepAround: index,
                                              );
                                            }
                                            if (_selectedBucket == 'ALL' &&
                                                state.hasMore &&
                                                !state.isLoadingMore &&
                                                index >=
                                                    visibleEntries.length -
                                                        10) {
                                              unawaited(
                                                ref
                                                    .read(
                                                      browserProvider.notifier,
                                                    )
                                                    .loadMore(),
                                              );
                                            }
                                          },
                                          onSelect: () {
                                            if (entry.isDir) {
                                              _enterDir(state, index, entry);
                                            } else {
                                              widget.onOpenEntry(entry);
                                            }
                                          },
                                        ),
                                      );
                                    },
                                  ),
                                );
                              },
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
                            strings.isZh
                                ? '方向键移动焦点  ·  确认键播放 / 打开  ·  返回键回到上级'
                                : 'D-pad to move  ·  OK to open  ·  BACK to go up',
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

/// Focusable 10-foot Cinema Hero Spotlight displaying the focused item.
class _TvHeroBanner extends StatelessWidget {
  const _TvHeroBanner({required this.entry, required this.isZh});

  final FileEntry entry;
  final bool isZh;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final typeBadge = entry.isDir
        ? (isZh ? '目录' : 'FOLDER')
        : entry.fileType.name.toUpperCase();
    final actionText = entry.isDir
        ? (isZh ? '按确认键打开' : 'OPEN')
        : (isZh ? '按确认键播放 / 查看' : 'PLAY / VIEW');

    return Container(
      height: 108,
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: <Color>[
            const Color(0xFF17253F).withValues(alpha: 0.92),
            const Color(0xFF101829).withValues(alpha: 0.88),
          ],
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: AppTheme.focusRing.withValues(alpha: 0.28),
          width: 1.5,
        ),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 64,
            height: 64,
            child: EntryArtwork(
              entry: entry,
              borderRadius: 14,
              iconSize: 32,
              darkFallback: true,
              focused: true,
            ),
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  entry.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleLarge?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                    fontSize: 22,
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        typeBadge,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.6,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        entry.isDir
                            ? (isZh ? '进入文件夹浏览媒体' : 'Enter folder to browse')
                            : '${formatFileSize(entry.size)}  ·  ${formatModifiedAt(entry.modifiedAt)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: Colors.white60,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: AppTheme.focusRing,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  entry.isDir
                      ? Icons.folder_open_rounded
                      : Icons.play_arrow_rounded,
                  size: 18,
                  color: const Color(0xFF07111F),
                ),
                const SizedBox(width: 6),
                Text(
                  actionText,
                  style: const TextStyle(
                    color: Color(0xFF07111F),
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.4,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TvHeaderPill extends StatelessWidget {
  const _TvHeaderPill({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.focusNode,
    this.onDirectionalKey,
    this.tooltip,
    this.highlighted = false,
    this.compact = false,
    this.autofocus = false,
    this.maxLabelWidth = 120,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final FocusNode? focusNode;
  final KeyEventResult Function(KeyEvent event)? onDirectionalKey;
  final String? tooltip;
  final bool highlighted;
  final bool compact;
  final bool autofocus;
  final double maxLabelWidth;

  @override
  Widget build(BuildContext context) {
    return TvFocusableSurface(
      focusNode: focusNode,
      autofocus: autofocus,
      tooltip: tooltip,
      height: 40,
      borderRadius: 999,
      borderWidth: 2,
      padding: EdgeInsets.symmetric(horizontal: compact ? 9 : 14),
      backgroundColor: highlighted
          ? Colors.white.withValues(alpha: 0.11)
          : Colors.white.withValues(alpha: 0.06),
      focusedBackgroundColor: AppTheme.focusRing.withValues(alpha: 0.24),
      borderColor: highlighted
          ? Colors.white.withValues(alpha: 0.22)
          : Colors.white.withValues(alpha: 0.12),
      focusedBorderColor: AppTheme.focusRing,
      onDirectionalKey: onDirectionalKey,
      onPressed: onPressed,
      builder: (context, focused) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 18,
            color: focused ? AppTheme.focusRing : Colors.white70,
          ),
          if (label.isNotEmpty) ...[
            const SizedBox(width: 7),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxLabelWidth),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: focused ? Colors.white : Colors.white70,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _TvCard extends StatelessWidget {
  const _TvCard({
    required this.entry,
    required this.isZh,
    required this.onSelect,
    required this.onFocused,
    this.focusNode,
    this.onDirectionalKey,
  });

  final FileEntry entry;
  final bool isZh;
  final VoidCallback onSelect;
  final VoidCallback onFocused;
  final FocusNode? focusNode;
  final KeyEventResult Function(KeyEvent event)? onDirectionalKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return TvFocusableSurface(
      focusNode: focusNode,
      borderRadius: 18,
      borderWidth: 2.2,
      padding: const EdgeInsets.all(10),
      backgroundColor: const Color(0xFF111827).withValues(alpha: 0.9),
      focusedBackgroundColor: const Color(0xFF1A2842),
      borderColor: Colors.white.withValues(alpha: 0.09),
      focusedBorderColor: AppTheme.focusRing,
      onFocusChange: (focused) {
        if (focused) onFocused();
      },
      onDirectionalKey: onDirectionalKey,
      onPressed: onSelect,
      builder: (context, focused) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                EntryArtwork(
                  entry: entry,
                  borderRadius: 12,
                  iconSize: 48,
                  darkFallback: true,
                  focused: focused,
                ),
                if (!entry.isDir)
                  Positioned(
                    right: 6,
                    bottom: 6,
                    child: _TvExtensionBadge(name: entry.name),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              entry.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleSmall?.copyWith(
                color: Colors.white,
                fontWeight: FontWeight.w700,
                fontSize: 15,
              ),
            ),
          ),
          const SizedBox(height: 3),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              entry.isDir
                  ? (isZh ? '文件夹' : 'Folder')
                  : '${formatFileSize(entry.size)}  ·  '
                        '${formatModifiedAt(entry.modifiedAt)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: focused ? Colors.white70 : Colors.white54,
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Interactive LAN QR Pairing dialog displayed on Android TV.
class TvQrPairingDialog extends StatelessWidget {
  /// Creates the pairing dialog.
  const TvQrPairingDialog({
    required this.pairingUrl,
    required this.pin,
    this.isZh = false,
    super.key,
  });

  /// Ephemeral LAN URL hosted by Rust `PairingServer`.
  final String pairingUrl;

  /// One-time 6-digit PIN verified by `PairingServer`.
  final String pin;

  /// Whether to render Simplified Chinese copy.
  final bool isZh;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final formattedPin = pin.length == 6
        ? '${pin.substring(0, 3)} ${pin.substring(3)}'
        : pin;
    return AlertDialog(
      backgroundColor: const Color(0xFF141B29),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
      ),
      title: Row(
        children: [
          const Icon(Icons.qr_code_scanner_rounded, color: AppTheme.focusRing),
          const SizedBox(width: 10),
          Text(
            isZh ? '手机扫码添加站点' : 'Scan to Pair with Phone',
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 480,
        child: Row(
          children: [
            ScannableQrCode(data: pairingUrl, size: 164),
            const SizedBox(width: 22),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    isZh
                        ? '1. 手机与电视连接同一 Wi-Fi\n'
                              '2. 扫码或浏览器打开下方地址\n'
                              '3. 输入一次性配对码推送站点配置'
                        : '1. Connect phone to the same Wi-Fi\n'
                              '2. Scan QR or open URL in browser\n'
                              '3. Enter PIN to push OpenList / WebDAV config',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: Colors.white70,
                      height: 1.55,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    isZh ? '一次性配对码' : 'ONE-TIME PIN',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: Colors.white38,
                      letterSpacing: 1.2,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    formattedPin,
                    style: theme.textTheme.headlineMedium?.copyWith(
                      color: AppTheme.focusRing,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 4,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    pairingUrl,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: Colors.white54,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(isZh ? '关闭' : 'Close'),
        ),
      ],
    );
  }
}

/// Horizontal D-pad focusable quick-index strip (`ALL`, `#`, `A`..`Z`)
/// using natural Pinyin + Japanese Kana Romaji bucketing for large libraries.
class _TvAlphabetStrip extends StatelessWidget {
  const _TvAlphabetStrip({
    required this.selectedBucket,
    required this.isZh,
    required this.nodes,
    required this.onSelect,
    required this.onMoveUp,
    required this.onMoveDown,
  });

  final String selectedBucket;
  final bool isZh;
  final List<FocusNode> nodes;
  final ValueChanged<String> onSelect;
  final VoidCallback onMoveUp;
  final VoidCallback onMoveDown;

  String _labelFor(String bucket) {
    if (bucket == 'ALL') return isZh ? '全部' : 'All';
    return bucket;
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 36,
      child: FocusTraversalGroup(
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: kTvJumpBuckets.length,
          separatorBuilder: (_, _) => const SizedBox(width: 6),
          itemBuilder: (context, index) {
            final bucket = kTvJumpBuckets[index];
            final selected = selectedBucket == bucket;
            return TvFocusableSurface(
              focusNode: nodes[index],
              height: 36,
              borderRadius: 10,
              borderWidth: 2,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              backgroundColor: selected
                  ? AppTheme.focusRing
                  : Colors.white.withValues(alpha: 0.06),
              focusedBackgroundColor: selected
                  ? AppTheme.focusRing
                  : AppTheme.focusRing.withValues(alpha: 0.24),
              borderColor: selected
                  ? AppTheme.focusRing
                  : Colors.white.withValues(alpha: 0.12),
              focusedBorderColor: Colors.white,
              onPressed: () => onSelect(bucket),
              onDirectionalKey: (event) => TvLinearFocusHelper.handleRowKey(
                event,
                current: nodes[index],
                nodes: nodes,
                onMoveUp: onMoveUp,
                onMoveDown: onMoveDown,
                clampHorizontal: true,
                clampUp: true,
                clampDown: true,
              ),
              builder: (context, focused) => Center(
                child: Text(
                  _labelFor(bucket),
                  style: TextStyle(
                    color: selected
                        ? const Color(0xFF07111F)
                        : (focused ? Colors.white : Colors.white70),
                    fontSize: 13,
                    // Constant font weight prevents horizontal reflow across A-Z chips on focus.
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Compact uppercase extension badge overlaid on TV file cards so long
/// identical filenames (e.g. `.mkv` vs `.ass`) are unmistakable from 10 feet.
class _TvExtensionBadge extends StatelessWidget {
  const _TvExtensionBadge({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final dot = name.lastIndexOf('.');
    if (dot < 0 || dot >= name.length - 1) return const SizedBox.shrink();
    final ext = name.substring(dot + 1).toUpperCase();
    if (ext.length > 5) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: const Color(0xCC070C16),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
      ),
      child: Text(
        ext,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.6,
        ),
      ),
    );
  }
}
