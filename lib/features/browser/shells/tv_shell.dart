import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/tv_directory_helpers.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/scannable_qr_code.dart';
import 'package:orbis/src/rust/models.dart';

/// Android TV shell: genuine 10-foot Dark Cinema living-room interface
/// calibrated for standard 960x540 dp (xhdpi 2.0x) TV screens and D-pad remotes:
/// - 16 MiB proxy RingBuffer memory cap on mount
/// - Per-directory focus memory stack
/// - Top bar with Orbis wordmark, remote-friendly site switcher, QR pairing & Settings
/// - Lush 116dp Cinema Hero Spotlight for the focused item
/// - RepaintBoundary-isolated 10-foot cards with radiant focus border (60fps on ARM TV boxes)
/// - Full Chinese / English localization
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

  final Map<String, int> _focusMemory = <String, int>{};
  final Map<int, FocusNode> _cardFocusNodes = <int, FocusNode>{};
  int _focusedIndex = 0;
  String _lastPath = '';
  int _lastEntryCount = 0;
  String _selectedBucket = 'ALL';
  DateTime? _lastBackAttempt;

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

  void _pruneFocusNodes(int activeCount) {
    final obsoleteKeys = _cardFocusNodes.keys
        .where((index) => index >= activeCount)
        .toList(growable: false);
    for (final key in obsoleteKeys) {
      _cardFocusNodes.remove(key)?.dispose();
    }
  }

  void _syncFocusOnDirectoryChange(BrowserState state) {
    if (state.isLoading) return;
    final pathChanged = state.path != _lastPath;
    final becameNonEmpty = _lastEntryCount == 0 && state.entries.isNotEmpty;
    if (!pathChanged && !becameNonEmpty) {
      _lastEntryCount = state.entries.length;
      return;
    }
    _lastPath = state.path;
    _lastEntryCount = state.entries.length;
    if (pathChanged) {
      _selectedBucket = 'ALL';
    }
    final visible = _visibleEntries(state);
    _pruneFocusNodes(visible.length);
    if (visible.isEmpty) {
      _focusedIndex = 0;
      return;
    }
    final remembered =
        _focusMemory[state.path] ?? resolveTvInitialFocusIndex(visible);
    final targetIndex = remembered.clamp(0, visible.length - 1);
    _focusedIndex = targetIndex;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _nodeForIndex(targetIndex).requestFocus();
    });
  }

  List<FileEntry> _visibleEntries(BrowserState state) {
    if (_selectedBucket == 'ALL' || state.isSearching) {
      return state.entries;
    }
    return filterEntriesByBucket(state.entries, _selectedBucket);
  }

  void _selectBucket(String bucket) {
    if (_selectedBucket == bucket) return;
    setState(() {
      _selectedBucket = bucket;
      _focusedIndex = 0;
    });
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

  void _handleTvBack(bool didPop, BrowserState state, AppStrings strings) {
    if (didPop) return;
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
    final now = DateTime.now();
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
      await showDialog<void>(
        context: context,
        builder: (_) => TvQrPairingDialog(
          pairingUrl: session.url,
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
                        fontSize: 12,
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
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = ref.watch(browserProvider);
    final strings = ref.watch(appStringsProvider);
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];
    final activeId = ref.watch(activeServerIdProvider);
    final activeServer = servers
        .where((s) => s.id == activeId)
        .cast<ServerConfig?>()
        .firstOrNull;

    _syncFocusOnDirectoryChange(state);
    final visibleEntries = _visibleEntries(state);
    final focusedEntry =
        visibleEntries.isNotEmpty &&
            _focusedIndex >= 0 &&
            _focusedIndex < visibleEntries.length
        ? visibleEntries[_focusedIndex]
        : null;
    final isWideTv = MediaQuery.sizeOf(context).width >= 940;
    final showIndexStrip =
        activeServer != null && !state.isSearching && state.total >= 50;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) =>
          _handleTvBack(didPop, state, strings),
      child: Focus(
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent &&
              (event.logicalKey == LogicalKeyboardKey.escape ||
                  event.logicalKey == LogicalKeyboardKey.backspace ||
                  event.logicalKey == LogicalKeyboardKey.goBack)) {
            if (!state.isAtRoot) {
              ref.read(browserProvider.notifier).goUp();
              return KeyEventResult.handled;
            }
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
                padding: const EdgeInsets.fromLTRB(32, 20, 32, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        AppTheme.brandLogo(size: 38),
                        const SizedBox(width: 12),
                        Text(
                          'Orbis',
                          style: theme.textTheme.headlineSmall?.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.4,
                          ),
                        ),
                        const SizedBox(width: 14),
                        _TvHeaderPill(
                          icon: Icons.cloud_outlined,
                          label:
                              activeServer?.name ??
                              (strings.isZh ? '未连接站点' : 'No Server'),
                          highlighted: activeServer != null,
                          maxLabelWidth: isWideTv ? 176 : 112,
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
                                : state.path,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: state.isSearching
                                  ? AppTheme.focusRing
                                  : Colors.white54,
                              fontSize: 14,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (activeServer != null) ...[
                          _TvHeaderPill(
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
                            onPressed: () {
                              if (state.isSearching) {
                                unawaited(
                                  ref
                                      .read(browserProvider.notifier)
                                      .clearSearch(),
                                );
                              } else {
                                unawaited(
                                  _openSearchDialog(context, strings, state),
                                );
                              }
                            },
                          ),
                          const SizedBox(width: 8),
                        ],
                        _TvHeaderPill(
                          icon: Icons.qr_code_2_rounded,
                          label: strings.isZh ? '扫码配对' : 'Scan to pair',
                          onPressed: () =>
                              unawaited(_openPairingDialog(context, strings)),
                        ),
                        const SizedBox(width: 8),
                        _TvHeaderPill(
                          icon: Icons.settings_outlined,
                          label: isWideTv ? strings.settingsTitle : '',
                          tooltip: 'Settings',
                          onPressed: () => context.push('/settings'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    if (focusedEntry != null)
                      RepaintBoundary(
                        child: _TvHeroBanner(
                          entry: focusedEntry,
                          isZh: strings.isZh,
                        ),
                      ),
                    if (focusedEntry != null) const SizedBox(height: 12),
                    if (showIndexStrip) ...[
                      _TvAlphabetStrip(
                        selectedBucket: _selectedBucket,
                        isZh: strings.isZh,
                        onSelect: _selectBucket,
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
                                  Icon(
                                    activeServer == null
                                        ? Icons.qr_code_scanner_rounded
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
                                        : _selectedBucket != 'ALL'
                                        ? (strings.isZh
                                              ? '当前已加载页中暂无 "$_selectedBucket" 开头项（可使用顶栏搜索）'
                                              : 'No "$_selectedBucket" items in loaded pages (use Search above)')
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
                                  ],
                                ],
                              ),
                            )
                          : NotificationListener<ScrollNotification>(
                              onNotification: (notification) {
                                if (_selectedBucket == 'ALL' &&
                                    state.hasMore &&
                                    !state.isLoadingMore &&
                                    notification.metrics.extentAfter < 600) {
                                  unawaited(
                                    ref
                                        .read(browserProvider.notifier)
                                        .loadMore(),
                                  );
                                }
                                return false;
                              },
                              child: GridView.builder(
                                padding: const EdgeInsets.fromLTRB(6, 6, 6, 14),
                                gridDelegate:
                                    const SliverGridDelegateWithMaxCrossAxisExtent(
                                      maxCrossAxisExtent: 230,
                                      mainAxisSpacing: 16,
                                      crossAxisSpacing: 16,
                                      childAspectRatio: 0.84,
                                    ),
                                itemCount:
                                    visibleEntries.length +
                                    (_selectedBucket == 'ALL' && state.hasMore
                                        ? 1
                                        : 0),
                                itemBuilder: (context, index) {
                                  if (index >= visibleEntries.length) {
                                    return const Center(
                                      child: CircularProgressIndicator(),
                                    );
                                  }
                                  final entry = visibleEntries[index];
                                  return RepaintBoundary(
                                    child: _TvCard(
                                      entry: entry,
                                      isZh: strings.isZh,
                                      autofocus: index == _focusedIndex,
                                      focusNode: _nodeForIndex(index),
                                      onFocused: () {
                                        if (_selectedBucket == 'ALL') {
                                          _focusMemory[state.path] = index;
                                        }
                                        setState(() => _focusedIndex = index);
                                        if (_selectedBucket == 'ALL' &&
                                            state.hasMore &&
                                            !state.isLoadingMore &&
                                            index >=
                                                visibleEntries.length - 10) {
                                          unawaited(
                                            ref
                                                .read(browserProvider.notifier)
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
                            ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Text(
                          '${visibleEntries.isEmpty ? 0 : _focusedIndex + 1} / '
                          '${_selectedBucket == 'ALL' && state.total > visibleEntries.length ? state.total : visibleEntries.length}',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: AppTheme.focusRing,
                            fontWeight: FontWeight.w700,
                          ),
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
                              color: Colors.white38,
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
          width: 1.2,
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
                    fontSize: 21,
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
                          fontSize: 11,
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
                          fontSize: 13,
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
                    fontSize: 13,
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

class _TvHeaderPill extends StatefulWidget {
  const _TvHeaderPill({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.tooltip,
    this.highlighted = false,
    this.autofocus = false,
    this.maxLabelWidth = 120,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final String? tooltip;
  final bool highlighted;
  final bool autofocus;
  final double maxLabelWidth;

  @override
  State<_TvHeaderPill> createState() => _TvHeaderPillState();
}

class _TvHeaderPillState extends State<_TvHeaderPill> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final pill = Focus(
      autofocus: widget.autofocus,
      onFocusChange: (focused) => setState(() => _focused = focused),
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.select ||
                event.logicalKey == LogicalKeyboardKey.enter)) {
          widget.onPressed();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: InkWell(
        canRequestFocus: false,
        onTap: widget.onPressed,
        borderRadius: BorderRadius.circular(999),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          decoration: BoxDecoration(
            color: _focused
                ? AppTheme.focusRing.withValues(alpha: 0.24)
                : widget.highlighted
                ? Colors.white.withValues(alpha: 0.1)
                : Colors.white.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: _focused
                  ? AppTheme.focusRing
                  : Colors.white.withValues(alpha: 0.14),
              width: _focused ? 2 : 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                widget.icon,
                size: 17,
                color: _focused ? AppTheme.focusRing : Colors.white70,
              ),
              if (widget.label.isNotEmpty) ...[
                const SizedBox(width: 7),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: widget.maxLabelWidth),
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: _focused ? Colors.white : Colors.white70,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    if (widget.tooltip != null) {
      return Tooltip(message: widget.tooltip!, child: pill);
    }
    return pill;
  }
}

class _TvCard extends StatefulWidget {
  const _TvCard({
    required this.entry,
    required this.isZh,
    required this.onSelect,
    required this.onFocused,
    this.autofocus = false,
    this.focusNode,
  });

  final FileEntry entry;
  final bool isZh;
  final VoidCallback onSelect;
  final VoidCallback onFocused;
  final bool autofocus;
  final FocusNode? focusNode;

  @override
  State<_TvCard> createState() => _TvCardState();
}

class _TvCardState extends State<_TvCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Focus(
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      onFocusChange: (focused) {
        setState(() => _focused = focused);
        if (focused) widget.onFocused();
      },
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.select ||
                event.logicalKey == LogicalKeyboardKey.enter ||
                event.logicalKey == LogicalKeyboardKey.gameButtonA)) {
          widget.onSelect();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: GestureDetector(
        onTap: widget.onSelect,
        child: AnimatedScale(
          scale: _focused ? 1.04 : 1,
          duration: const Duration(milliseconds: 120),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            decoration: BoxDecoration(
              color: _focused
                  ? const Color(0xFF1A2842)
                  : const Color(0xFF111827).withValues(alpha: 0.9),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: _focused
                    ? AppTheme.focusRing
                    : Colors.white.withValues(alpha: 0.08),
                width: _focused ? 2.4 : 1,
              ),
            ),
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      EntryArtwork(
                        entry: widget.entry,
                        borderRadius: 12,
                        iconSize: 48,
                        darkFallback: true,
                        focused: _focused,
                      ),
                      if (!widget.entry.isDir)
                        Positioned(
                          right: 6,
                          bottom: 6,
                          child: _TvExtensionBadge(name: widget.entry.name),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    widget.entry.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      fontSize: 14,
                    ),
                  ),
                ),
                const SizedBox(height: 3),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    widget.entry.isDir
                        ? (widget.isZh ? '文件夹' : 'Folder')
                        : '${formatFileSize(widget.entry.size)}  ·  '
                              '${formatModifiedAt(widget.entry.modifiedAt)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: _focused ? Colors.white70 : Colors.white54,
                      fontSize: 11,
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

/// Horizontal D-pad focusable quick-index strip (`ALL`, `#`, `A`..`Z`, `CJK`)
/// shown in large TV media libraries (50+ entries) for fast remote navigation.
class _TvAlphabetStrip extends StatelessWidget {
  const _TvAlphabetStrip({
    required this.selectedBucket,
    required this.isZh,
    required this.onSelect,
  });

  final String selectedBucket;
  final bool isZh;
  final ValueChanged<String> onSelect;

  String _labelFor(String bucket) {
    if (bucket == 'ALL') return isZh ? '全部' : 'All';
    if (bucket == 'CJK') return isZh ? '中文/日文' : 'CJK';
    return bucket;
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 36,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: kTvJumpBuckets.length,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (context, index) {
          final bucket = kTvJumpBuckets[index];
          return _TvBucketChip(
            label: _labelFor(bucket),
            selected: selectedBucket == bucket,
            onPressed: () => onSelect(bucket),
          );
        },
      ),
    );
  }
}

class _TvBucketChip extends StatefulWidget {
  const _TvBucketChip({
    required this.label,
    required this.selected,
    required this.onPressed,
  });

  final String label;
  final bool selected;
  final VoidCallback onPressed;

  @override
  State<_TvBucketChip> createState() => _TvBucketChipState();
}

class _TvBucketChipState extends State<_TvBucketChip> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return Focus(
      onFocusChange: (focused) => setState(() => _focused = focused),
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.select ||
                event.logicalKey == LogicalKeyboardKey.enter ||
                event.logicalKey == LogicalKeyboardKey.gameButtonA)) {
          widget.onPressed();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: InkWell(
        canRequestFocus: false,
        onTap: widget.onPressed,
        borderRadius: BorderRadius.circular(10),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 100),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: widget.selected
                ? AppTheme.focusRing
                : _focused
                ? AppTheme.focusRing.withValues(alpha: 0.24)
                : Colors.white.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: _focused
                  ? Colors.white
                  : widget.selected
                  ? AppTheme.focusRing
                  : Colors.white.withValues(alpha: 0.12),
              width: _focused ? 2 : 1,
            ),
          ),
          child: Center(
            child: Text(
              widget.label,
              style: TextStyle(
                color: widget.selected
                    ? const Color(0xFF07111F)
                    : (_focused ? Colors.white : Colors.white70),
                fontSize: 12,
                fontWeight: widget.selected || _focused
                    ? FontWeight.w800
                    : FontWeight.w600,
              ),
            ),
          ),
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
          fontSize: 10,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.6,
        ),
      ),
    );
  }
}
