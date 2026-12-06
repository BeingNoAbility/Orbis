import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/platform/shortcut_matcher.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_chrome_widgets.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_context_menus.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_inspector_pane.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_sidebar.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/widgets/breadcrumb_bar.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/features/transfers/transfers_panel.dart';
import 'package:orbis/src/rust/models.dart';

export 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart'
    show DesktopBrowserTab, DesktopViewMode;

/// Wide-window 2B Modern Frosted / Fluent Mica Explorer shell:
/// - Ambient Mica gradient canvas with floating frosted-glass panels
/// - Single-pass BackdropFilter ONLY on outer panes (never inside scrolling items)
/// - Isolated multi-tab state (path, loaded pages/sort snapshot, selection,
///   back/forward history, local filter, and scroll offset per tab)
/// - Details table & Thumbnail Grid view toggle, Inspector pane, Transfer drawer
class DesktopShell extends ConsumerStatefulWidget {
  /// Creates the shell.
  const DesktopShell({required this.onOpenEntry, super.key});

  /// Opens a file entry (routed to the matching preview page).
  final void Function(FileEntry entry) onOpenEntry;

  @override
  ConsumerState<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends ConsumerState<DesktopShell> {
  final TextEditingController _search = TextEditingController();
  final FocusNode _searchFocus = FocusNode(debugLabel: 'desktop-search');
  final FocusNode _shellFocus = FocusNode(debugLabel: 'desktop-shell');
  final ScrollController _scrollController = ScrollController();

  DesktopViewMode _viewMode = DesktopViewMode.details;
  double _gridTileExtent = 184;
  bool _inspectorOpen = false;
  DateTime? _lastEntryMenuAt;
  String? _lastTappedPath;
  DateTime? _lastTapAt;
  int _speedLimitBps = 0;

  int _nextTabId = 2;
  final List<DesktopBrowserTab> _tabs = <DesktopBrowserTab>[
    DesktopBrowserTab(id: 1, path: '/'),
  ];
  int _activeTabIndex = 0;
  String _lastPath = '/';

  DesktopBrowserTab get _activeTab {
    if (_activeTabIndex >= _tabs.length) {
      _activeTabIndex = _tabs.length - 1;
    }
    return _tabs[_activeTabIndex];
  }

  Set<String> get _selectedPaths => _activeTab.selectedPaths;

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    _shellFocus.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _captureActiveTabState() {
    final tab = _activeTab;
    final currentState = ref.read(browserProvider);
    tab.path = currentState.path;
    tab.serverId = ref.read(activeServerIdProvider);
    if (!currentState.isLoading) {
      tab.snapshot = currentState;
    }
    tab.searchText = _search.text;
    if (_scrollController.hasClients) {
      tab.scrollOffset = _scrollController.offset;
    }
  }

  void _restoreActiveTabState() {
    final target = _activeTab;
    _lastPath = target.path;
    _search.text = target.searchText;

    final currentServerId = ref.read(activeServerIdProvider);
    if (target.serverId != null && target.serverId != currentServerId) {
      ref.read(activeServerIdProvider.notifier).select(target.serverId!);
    }

    final savedSnapshot = target.snapshot;
    if (savedSnapshot != null && savedSnapshot.path == target.path) {
      ref.read(browserProvider.notifier).restoreSnapshot(savedSnapshot);
      final savedOffset = target.scrollOffset;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scrollController.hasClients) return;
        final max = _scrollController.position.maxScrollExtent;
        _scrollController.jumpTo(savedOffset.clamp(0.0, max));
      });
    } else {
      ref.read(browserProvider.notifier).navigateTo(target.path);
    }
  }

  void _syncActiveTab(BrowserState state) {
    final active = _activeTab;
    active.path = state.path;
    active.serverId = ref.read(activeServerIdProvider);
    if (!state.isLoading) {
      active.snapshot = state;
    }
  }

  void _openNewTab() {
    _captureActiveTabState();
    final currentServerId =
        _activeTab.serverId ?? ref.read(activeServerIdProvider);
    setState(() {
      _tabs.add(
        DesktopBrowserTab(
          id: _nextTabId++,
          serverId: currentServerId,
          path: '/',
        ),
      );
      _activeTabIndex = _tabs.length - 1;
      _search.clear();
      _lastPath = '/';
    });
    ref.read(browserProvider.notifier).navigateTo('/');
  }

  void _switchTab(int index) {
    if (index < 0 || index >= _tabs.length || index == _activeTabIndex) return;
    _captureActiveTabState();
    setState(() => _activeTabIndex = index);
    _restoreActiveTabState();
  }

  void _closeTab(int index) {
    if (_tabs.length <= 1 || index < 0 || index >= _tabs.length) return;
    final wasActive = index == _activeTabIndex;
    if (!wasActive) {
      _captureActiveTabState();
    }
    setState(() {
      _tabs.removeAt(index);
      if (_activeTabIndex >= _tabs.length) {
        _activeTabIndex = _tabs.length - 1;
      } else if (index < _activeTabIndex) {
        _activeTabIndex -= 1;
      }
    });
    if (wasActive) {
      _restoreActiveTabState();
    }
  }

  void _syncSelectionForState(BrowserState state) {
    if (state.path != _lastPath) {
      _lastPath = state.path;
      _activeTab.selectedPaths.clear();
      _activeTab.lastAnchorIndex = null;
      return;
    }
    final valid = state.entries.map((e) => e.path).toSet();
    _activeTab.selectedPaths.removeWhere((p) => !valid.contains(p));
  }

  List<FileEntry> _selectedEntries(BrowserState state) {
    if (_selectedPaths.isEmpty) return const <FileEntry>[];
    return state.entries
        .where((entry) => _selectedPaths.contains(entry.path))
        .toList();
  }

  void _handleRowTap(BrowserState state, int index, FileEntry entry) {
    final keys = HardwareKeyboard.instance.logicalKeysPressed;
    final ctrlOrMeta =
        keys.contains(LogicalKeyboardKey.controlLeft) ||
        keys.contains(LogicalKeyboardKey.controlRight) ||
        keys.contains(LogicalKeyboardKey.metaLeft) ||
        keys.contains(LogicalKeyboardKey.metaRight);
    final shift =
        keys.contains(LogicalKeyboardKey.shiftLeft) ||
        keys.contains(LogicalKeyboardKey.shiftRight);

    if (shift && _activeTab.lastAnchorIndex != null) {
      final anchor = _activeTab.lastAnchorIndex!;
      final start = anchor < index ? anchor : index;
      final end = anchor > index ? anchor : index;
      setState(() {
        for (var i = start; i <= end && i < state.entries.length; i++) {
          _selectedPaths.add(state.entries[i].path);
        }
      });
      return;
    }

    if (ctrlOrMeta) {
      setState(() {
        if (!_selectedPaths.add(entry.path)) {
          _selectedPaths.remove(entry.path);
        }
        _activeTab.lastAnchorIndex = index;
      });
      return;
    }

    final now = DateTime.now();
    final isDoubleClick =
        _lastTappedPath == entry.path &&
        _lastTapAt != null &&
        now.difference(_lastTapAt!).inMilliseconds <= 380;
    if (isDoubleClick) {
      _lastTappedPath = null;
      _lastTapAt = null;
      _open(entry);
      return;
    }
    _lastTappedPath = entry.path;
    _lastTapAt = now;
    setState(() {
      _selectedPaths
        ..clear()
        ..add(entry.path);
      _activeTab.lastAnchorIndex = index;
    });
  }

  void _selectAll(BrowserState state) {
    if (state.entries.isEmpty) return;
    setState(() {
      _selectedPaths
        ..clear()
        ..addAll(state.entries.map((e) => e.path));
      _activeTab.lastAnchorIndex = 0;
    });
  }

  void _clearSelection() {
    if (_selectedPaths.isEmpty) return;
    setState(() {
      _selectedPaths.clear();
      _activeTab.lastAnchorIndex = null;
    });
  }

  void _recordNavPath(String currentPath) {
    final tab = _activeTab;
    if (currentPath != tab.trackedNavPath) {
      tab.navBackStack.add(tab.trackedNavPath);
      if (tab.navBackStack.length > 40) tab.navBackStack.removeAt(0);
      tab.navForwardStack.clear();
      tab.trackedNavPath = currentPath;
    }
  }

  void _clearFilterState() {
    if (_search.text.isNotEmpty || _activeTab.localFilter.isNotEmpty) {
      _search.clear();
      setState(() {
        _activeTab.localFilter = '';
        _activeTab.searchText = '';
      });
    }
    if (ref.read(browserProvider).isSearching) {
      ref.read(browserProvider.notifier).clearSearch();
    }
  }

  void _navigateBack() {
    _clearFilterState();
    final tab = _activeTab;
    if (tab.navBackStack.isEmpty) {
      ref.read(browserProvider.notifier).goUp();
      return;
    }
    final prev = tab.navBackStack.removeLast();
    tab.navForwardStack.add(tab.trackedNavPath);
    tab.trackedNavPath = prev;
    ref.read(browserProvider.notifier).navigateTo(prev);
  }

  void _navigateForward() {
    _clearFilterState();
    final tab = _activeTab;
    if (tab.navForwardStack.isEmpty) return;
    final next = tab.navForwardStack.removeLast();
    tab.navBackStack.add(tab.trackedNavPath);
    tab.trackedNavPath = next;
    ref.read(browserProvider.notifier).navigateTo(next);
  }

  Future<void> _showContextMenu(
    BuildContext context,
    Offset globalPosition,
    FileEntry entry,
  ) async {
    _lastEntryMenuAt = DateTime.now();
    final action = await showDesktopEntryContextMenu(
      context: context,
      ref: ref,
      globalPosition: globalPosition,
      entry: entry,
    );
    if (!context.mounted || action == null) return;
    if (action == 'open') {
      _open(entry);
    } else if (action == 'pin') {
      final serverId = ref.read(activeServerIdProvider);
      if (serverId != null) {
        ref
            .read(libraryProvider.notifier)
            .toggleFavorite(serverId: serverId, entry: entry);
      }
    } else if (action == 'inspect') {
      setState(() {
        _selectedPaths
          ..clear()
          ..add(entry.path);
        _inspectorOpen = true;
      });
    } else {
      await _handleAction(context, ref, entry, action);
    }
  }

  Future<void> _showBlankContextMenu(
    BuildContext context,
    Offset globalPosition,
  ) async {
    final last = _lastEntryMenuAt;
    if (last != null && DateTime.now().difference(last).inMilliseconds < 250) {
      return;
    }
    final settings = ref.read(appSettingsProvider);
    final action = await showDesktopBlankContextMenu(
      context: context,
      ref: ref,
      globalPosition: globalPosition,
      viewMode: _viewMode,
    );
    if (!context.mounted || action == null) return;
    final state = ref.read(browserProvider);
    switch (action) {
      case 'refresh':
        await ref.read(browserProvider.notifier).refresh();
      case 'remote_paste':
        await _pasteRemoteClipboard(context);
      case 'new_folder':
        await _promptNewFolder(context, ref);
      case 'upload':
        await _promptUpload(context, ref, state.path);
      case 'toggle_view':
        setState(() {
          _viewMode = _viewMode == DesktopViewMode.details
              ? DesktopViewMode.grid
              : DesktopViewMode.details;
        });
      case 'toggle_grid_preview':
        ref
            .read(appSettingsProvider.notifier)
            .setGridInlinePreview(!settings.gridInlinePreview);
      case 'select_all':
        _selectAll(state);
    }
  }

  @override
  Widget build(BuildContext context) {
    final drawerOpen = ref.watch(transferDrawerProvider);
    final state = ref.watch(browserProvider);
    final notifier = ref.read(browserProvider.notifier);
    _syncSelectionForState(state);
    _syncActiveTab(state);
    _recordNavPath(state.path);
    final selected = _selectedEntries(state);
    final inspectedEntry = selected.length == 1
        ? selected.first
        : (state.entries.isNotEmpty ? state.entries.first : null);

    final customShortcuts = ref.watch(appSettingsProvider).shortcuts;
    SingleActivator bind(String id, SingleActivator fallback) =>
        ShortcutMatcher.parseActivator(customShortcuts[id]) ?? fallback;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        bind(
          'newTab',
          const SingleActivator(LogicalKeyboardKey.keyT, control: true),
        ): () {
          if (!_searchFocus.hasFocus) _openNewTab();
        },
        const SingleActivator(LogicalKeyboardKey.keyT, meta: true): () {
          if (!_searchFocus.hasFocus) _openNewTab();
        },
        bind(
          'closeTab',
          const SingleActivator(LogicalKeyboardKey.keyW, control: true),
        ): () {
          if (!_searchFocus.hasFocus && _tabs.length > 1) {
            _closeTab(_activeTabIndex);
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyW, meta: true): () {
          if (!_searchFocus.hasFocus && _tabs.length > 1) {
            _closeTab(_activeTabIndex);
          }
        },
        bind('refresh', const SingleActivator(LogicalKeyboardKey.f5)): () {
          notifier.refresh();
        },
        bind(
          'focusSearch',
          const SingleActivator(LogicalKeyboardKey.keyF, control: true),
        ): () {
          _searchFocus.requestFocus();
        },
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_selectedPaths.isNotEmpty) {
            _clearSelection();
          } else if (_search.text.isNotEmpty ||
              _activeTab.localFilter.isNotEmpty ||
              state.isSearching) {
            _clearFilterState();
          }
        },
        const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true):
            _navigateBack,
        const SingleActivator(LogicalKeyboardKey.arrowRight, alt: true):
            _navigateForward,
        const SingleActivator(LogicalKeyboardKey.f2): () {
          if (_searchFocus.hasFocus) return;
          final picked = _selectedEntries(state);
          if (picked.length == 1) {
            _promptRename(context, ref, picked.first);
          }
        },
      },
      child: Focus(
        focusNode: _shellFocus,
        autofocus: true,
        onKeyEvent: (node, event) => _handleKeyEvent(context, event, state),
        child: Listener(
          onPointerDown: (event) {
            if (event.buttons == kBackMouseButton) {
              _navigateBack();
            } else if (event.buttons == kForwardMouseButton) {
              _navigateForward();
            }
          },
          child: Scaffold(
            backgroundColor: Colors.transparent,
            body: AppTheme.micaBackdrop(
              context,
              child: Padding(
                padding: const EdgeInsets.all(AppTheme.gutter),
                child: Row(
                  children: [
                    SizedBox(
                      width: 238,
                      child: AppTheme.frostedPanel(
                        context,
                        child: DesktopSiteSidebar(
                          onOpenEntry: widget.onOpenEntry,
                          pinnedFolders: ref
                              .watch(libraryProvider)
                              .favoritesFor(ref.watch(activeServerIdProvider))
                              .where((f) => f.isDir)
                              .map((f) => f.toFileEntry())
                              .toList(growable: false),
                          onOpenPinned: (path) => ref
                              .read(browserProvider.notifier)
                              .navigateTo(path),
                        ),
                      ),
                    ),
                    const SizedBox(width: AppTheme.gutter),
                    Expanded(
                      child: AppTheme.frostedPanel(
                        context,
                        elevated: true,
                        child: Column(
                          children: [
                            DesktopTabStrip(
                              tabs: _tabs,
                              activeTabIndex: _activeTabIndex,
                              onSwitchTab: _switchTab,
                              onCloseTab: _closeTab,
                              onNewTab: _openNewTab,
                            ),
                            const Divider(height: 1),
                            _toolbar(context),
                            const Divider(height: 1),
                            Expanded(child: _content(context)),
                            if (_selectedPaths.isNotEmpty) ...[
                              const Divider(height: 1),
                              DesktopSelectionBar(
                                selected: selected,
                                onRename: (entry) =>
                                    _promptRename(context, ref, entry),
                                onDelete: () async {
                                  await ref
                                      .read(browserProvider.notifier)
                                      .delete(selected);
                                  _clearSelection();
                                },
                                onClear: _clearSelection,
                              ),
                            ],
                            const Divider(height: 1),
                            DesktopStatusBar(
                              state: state,
                              selected: selected,
                              speedLimitBps: _speedLimitBps,
                              onSelectSpeedLimit: (bps) async {
                                if (bps < 0) {
                                  await _promptCustomSpeedLimit(context);
                                  return;
                                }
                                setState(() => _speedLimitBps = bps);
                                await ref
                                    .read(transferListProvider.notifier)
                                    .setSpeedLimit(bps);
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (_inspectorOpen) ...[
                      const SizedBox(width: AppTheme.gutter),
                      SizedBox(
                        width: 284,
                        child: AppTheme.frostedPanel(
                          context,
                          child: DesktopInspectorPane(
                            entry: inspectedEntry,
                            onClose: () =>
                                setState(() => _inspectorOpen = false),
                            onOpen: inspectedEntry == null
                                ? null
                                : () => _open(inspectedEntry),
                            onDownload:
                                inspectedEntry == null || inspectedEntry.isDir
                                ? null
                                : () => _enqueueDownload(
                                    context,
                                    ref,
                                    inspectedEntry,
                                  ),
                            onRename: inspectedEntry == null
                                ? null
                                : () => _promptRename(
                                    context,
                                    ref,
                                    inspectedEntry,
                                  ),
                            onDelete: inspectedEntry == null
                                ? null
                                : () async {
                                    await ref
                                        .read(browserProvider.notifier)
                                        .delete(<FileEntry>[inspectedEntry]);
                                    _clearSelection();
                                  },
                          ),
                        ),
                      ),
                    ],
                    if (drawerOpen) ...[
                      const SizedBox(width: AppTheme.gutter),
                      SizedBox(
                        width: 304,
                        child: AppTheme.frostedPanel(
                          context,
                          child: const TransfersPanel(compact: true),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  KeyEventResult _handleKeyEvent(
    BuildContext context,
    KeyEvent event,
    BrowserState state,
  ) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final focusedWidget = FocusManager.instance.primaryFocus?.context?.widget;
    final editingText =
        _searchFocus.hasFocus ||
        focusedWidget is EditableText ||
        FocusManager.instance.primaryFocus?.context
                ?.findAncestorWidgetOfExactType<EditableText>() !=
            null;
    if (editingText) return KeyEventResult.ignored;

    final notifier = ref.read(browserProvider.notifier);
    final key = event.logicalKey;
    final isCtrl =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    if (isCtrl && key == LogicalKeyboardKey.keyA) {
      _selectAll(state);
      return KeyEventResult.handled;
    }
    if (isCtrl && key == LogicalKeyboardKey.keyC && _selectedPaths.isNotEmpty) {
      unawaited(_copySelectedFilesToOsClipboard(state));
      return KeyEventResult.handled;
    }
    if (isCtrl && key == LogicalKeyboardKey.keyV) {
      unawaited(_pasteRemoteClipboard(context));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.backspace) {
      _clearFilterState();
      if (!state.isAtRoot) {
        notifier.goUp();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      final picked = _selectedEntries(state);
      if (picked.length == 1) {
        _open(picked.first);
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.delete) {
      final picked = _selectedEntries(state);
      if (picked.isNotEmpty) {
        notifier.delete(picked);
        _clearSelection();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  Widget _toolbar(BuildContext context) {
    final state = ref.watch(browserProvider);
    final notifier = ref.read(browserProvider.notifier);
    final strings = ref.watch(appStringsProvider);
    final caps = PlatformCapabilities.resolve(
      formFactor: AppFormFactor.desktop,
      platform: Theme.of(context).platform,
    );
    final density = caps.isTouchPrimary
        ? VisualDensity.standard
        : VisualDensity.compact;
    final iconSize = caps.isTouchPrimary ? 21.0 : 18.0;
    return Container(
      height: caps.isTouchPrimary ? 60 : 54,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      color: AppTheme.chromeSurface(context),
      child: Row(
        children: [
          IconButton(
            tooltip: strings.backToParent,
            visualDensity: density,
            onPressed: state.isAtRoot ? null : notifier.goUp,
            icon: Icon(Icons.arrow_upward, size: iconSize),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: BreadcrumbBar(
              path: state.path,
              rootLabel: strings.isZh ? '根目录' : 'Home',
              onNavigate: notifier.navigateTo,
              onRefresh: notifier.refresh,
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: 248,
            height: caps.isTouchPrimary ? 40 : 34,
            child: TextField(
              controller: _search,
              focusNode: _searchFocus,
              decoration: InputDecoration(
                hintText: strings.isZh
                    ? '过滤本页，回车全库搜索…'
                    : 'Filter page · Enter to search all',
                prefixIcon: Icon(
                  state.isSearching ? Icons.travel_explore : Icons.search,
                  size: 16,
                  color: state.isSearching
                      ? Theme.of(context).colorScheme.primary
                      : null,
                ),
                contentPadding: const EdgeInsets.symmetric(vertical: 4),
                suffixIcon:
                    (state.isSearching || _activeTab.localFilter.isNotEmpty)
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_activeTab.localFilter.isNotEmpty &&
                              !state.isSearching)
                            IconButton(
                              tooltip: strings.isZh
                                  ? '回车执行服务端全库搜索'
                                  : 'Search entire server (Enter)',
                              iconSize: 16,
                              visualDensity: VisualDensity.compact,
                              onPressed: () =>
                                  notifier.search(_search.text.trim()),
                              icon: const Icon(Icons.keyboard_return_rounded),
                            ),
                          IconButton(
                            tooltip: strings.isZh ? '清除搜索' : 'Clear search',
                            iconSize: 16,
                            visualDensity: VisualDensity.compact,
                            onPressed: () {
                              _search.clear();
                              setState(() {
                                _activeTab.localFilter = '';
                                _activeTab.searchText = '';
                              });
                              notifier.clearSearch();
                            },
                            icon: const Icon(Icons.close),
                          ),
                        ],
                      )
                    : null,
              ),
              onChanged: (value) => setState(() {
                _activeTab.localFilter = value.trim();
                _activeTab.searchText = value;
              }),
              onSubmitted: notifier.search,
            ),
          ),
          const SizedBox(width: 6),
          IconButton(
            tooltip: _viewMode == DesktopViewMode.details
                ? strings.switchToGrid
                : strings.switchToList,
            visualDensity: density,
            onPressed: () {
              setState(() {
                _viewMode = _viewMode == DesktopViewMode.details
                    ? DesktopViewMode.grid
                    : DesktopViewMode.details;
              });
            },
            icon: Icon(
              _viewMode == DesktopViewMode.details
                  ? Icons.grid_view_outlined
                  : Icons.view_list_outlined,
              size: iconSize,
            ),
          ),
          IconButton(
            tooltip: strings.inspectorPane,
            visualDensity: density,
            onPressed: () => setState(() => _inspectorOpen = !_inspectorOpen),
            icon: Icon(
              _inspectorOpen ? Icons.info : Icons.info_outline,
              size: iconSize,
              color: _inspectorOpen
                  ? Theme.of(context).colorScheme.primary
                  : null,
            ),
          ),
          IconButton(
            tooltip: strings.uploadFile,
            visualDensity: density,
            onPressed: () => _promptUpload(context, ref, state.path),
            icon: Icon(Icons.upload_file_outlined, size: iconSize),
          ),
          IconButton(
            tooltip: strings.newFolder,
            visualDensity: density,
            onPressed: () => _promptNewFolder(context, ref),
            icon: Icon(Icons.create_new_folder_outlined, size: iconSize),
          ),
          IconButton(
            tooltip: strings.transfers,
            visualDensity: density,
            onPressed: () => ref.read(transferDrawerProvider.notifier).toggle(),
            icon: Icon(
              drawerOpenIcon(ref.watch(transferDrawerProvider)),
              size: iconSize,
              color: ref.watch(transferDrawerProvider)
                  ? Theme.of(context).colorScheme.primary
                  : null,
            ),
          ),
        ],
      ),
    );
  }

  static IconData drawerOpenIcon(bool open) =>
      open ? Icons.download_done : Icons.download_outlined;

  Widget _content(BuildContext context) {
    final state = ref.watch(browserProvider);
    final notifier = ref.read(browserProvider.notifier);
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];
    final strings = ref.watch(appStringsProvider);
    if (servers.isEmpty && !ref.watch(serverListProvider).isLoading) {
      return _buildNoSitesEmptyState(context, strings);
    }
    if (state.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    return Column(
      children: [
        DesktopSortHeader(
          field: state.sortField,
          ascending: state.ascending,
          onSort: notifier.sortBy,
        ),
        const Divider(height: 1),
        Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onSecondaryTapDown: (details) =>
                _showBlankContextMenu(context, details.globalPosition),
            child: state.entries.isEmpty
                ? Center(child: Text(strings.emptyFolder))
                : _viewMode == DesktopViewMode.details
                ? _buildDetailsList(context, state)
                : _buildThumbnailGrid(context, state),
          ),
        ),
      ],
    );
  }

  Widget _buildNoSitesEmptyState(BuildContext context, dynamic strings) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isZh = strings.isZh as bool;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppTheme.brandLogo(size: 72),
              const SizedBox(height: 16),
              Text(
                isZh ? '还没有连接任何媒体站点' : 'No Media Servers Connected Yet',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                isZh ? '添加 OpenList 或 WebDAV 站点即可开始高速浏览、串流播放与多线程传输。' : 'Connect an OpenList or WebDAV site to browse, stream, and transfer files at full speed.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 22),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: () => ServerFormDialog.show(context),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: Text(isZh ? '添加第一个站点' : 'Add First Site'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => context.push('/onboarding'),
                    icon: const Icon(Icons.auto_awesome_outlined, size: 17),
                    label: Text(isZh ? '打开首次启动向导' : 'Open Setup Wizard'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<FileEntry> _visibleEntries(BrowserState state) {
    final filter = _activeTab.localFilter;
    if (filter.isEmpty) return state.entries;
    final needle = filter.toLowerCase();
    return state.entries
        .where((e) => e.name.toLowerCase().contains(needle))
        .toList(growable: false);
  }

  Widget _buildDetailsList(BuildContext context, BrowserState state) {
    final entries = _visibleEntries(state);
    final showLoadMore = _activeTab.localFilter.isEmpty && state.hasMore;
    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.symmetric(vertical: 6),
      itemCount: entries.length + (showLoadMore ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= entries.length) {
          return DesktopLoadMoreRow(
            isLoading: state.isLoadingMore,
            onLoadMore: () => ref.read(browserProvider.notifier).loadMore(),
          );
        }
        final entry = entries[index];
        final isSelected = _selectedPaths.contains(entry.path);
        final isTouchTablet = PlatformCapabilities.resolve(
          formFactor: AppFormFactor.desktop,
          platform: Theme.of(context).platform,
        ).isTouchPrimary;
        return GestureDetector(
          onSecondaryTapDown: (details) =>
              _showContextMenu(context, details.globalPosition, entry),
          child: FileListTile(
            entry: entry,
            tabular: true,
            touchFriendly: isTouchTablet,
            selected: isSelected,
            onTap: () => _handleRowTap(state, index, entry),
            onAction: (action) => _handleAction(context, ref, entry, action),
          ),
        );
      },
    );
  }

  Widget _buildThumbnailGrid(BuildContext context, BrowserState state) {
    final entries = _visibleEntries(state);
    final showLoadMore = _activeTab.localFilter.isEmpty && state.hasMore;
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (showLoadMore &&
            !state.isLoadingMore &&
            notification.metrics.extentAfter < 600) {
          unawaited(ref.read(browserProvider.notifier).loadMore());
        }
        return false;
      },
      child: Listener(
        onPointerSignal: (signal) {
          if (signal is PointerScrollEvent) {
            final keys = HardwareKeyboard.instance.logicalKeysPressed;
            final ctrlOrMeta =
                keys.contains(LogicalKeyboardKey.controlLeft) ||
                keys.contains(LogicalKeyboardKey.controlRight) ||
                keys.contains(LogicalKeyboardKey.metaLeft) ||
                keys.contains(LogicalKeyboardKey.metaRight);
            if (ctrlOrMeta) {
              setState(() {
                _gridTileExtent =
                    (_gridTileExtent - signal.scrollDelta.dy * 0.25).clamp(
                      136,
                      260,
                    );
              });
            }
          }
        },
        child: GridView.builder(
          controller: _scrollController,
          padding: const EdgeInsets.all(14),
          gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: _gridTileExtent,
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            childAspectRatio: 0.90,
          ),
          itemCount: entries.length + (showLoadMore ? 1 : 0),
          itemBuilder: (context, index) {
            if (index >= entries.length) {
              return Center(
                child: state.isLoadingMore
                    ? const CircularProgressIndicator(strokeWidth: 2)
                    : OutlinedButton.icon(
                        onPressed: () =>
                            ref.read(browserProvider.notifier).loadMore(),
                        icon: const Icon(Icons.expand_more_rounded, size: 18),
                        label: Text(
                          ref.watch(appStringsProvider).isZh
                              ? '加载更多'
                              : 'Load more',
                        ),
                      ),
              );
            }
            final entry = entries[index];
            final isSelected = _selectedPaths.contains(entry.path);
            return RepaintBoundary(
              child: DesktopGridFileCard(
                entry: entry,
                selected: isSelected,
                onTap: () => _handleRowTap(state, index, entry),
                onSecondaryTapDown: (details) =>
                    _showContextMenu(context, details.globalPosition, entry),
              ),
            );
          },
        ),
      ),
    );
  }

  void _open(FileEntry entry) {
    if (entry.isDir) {
      _clearFilterState();
      _clearSelection();
      ref.read(browserProvider.notifier).enterDirectory(entry);
    } else {
      widget.onOpenEntry(entry);
    }
  }

  Future<void> _handleAction(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
    String action,
  ) async {
    switch (action) {
      case 'preview':
        widget.onOpenEntry(entry);
      case 'remote_copy':
        _stageRemoteClipboard(entry, isCut: false);
      case 'remote_cut':
        _stageRemoteClipboard(entry, isCut: true);
      case 'remote_paste':
        await _pasteRemoteClipboard(context);
      case 'remote_move':
        await _promptMoveEntry(context, entry);
      case 'open_external':
        await _openExternally(context, ref, entry);
      case 'copy_file':
        setState(() {
          _selectedPaths
            ..clear()
            ..add(entry.path);
        });
        await _copySelectedFilesToOsClipboard(ref.read(browserProvider));
      case 'copy_link':
        await _copyStreamLink(context, ref, entry);
      case 'download':
        await _enqueueDownload(context, ref, entry);
      case 'rename':
        await _promptRename(context, ref, entry);
      case 'delete':
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Confirm Delete'),
            content: Text('Delete "${entry.name}"? This cannot be undone.'),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: Text(ref.read(appStringsProvider).delete),
              ),
            ],
          ),
        );
        if (confirmed == true) {
          await ref.read(browserProvider.notifier).delete(<FileEntry>[entry]);
        }
    }
  }

  Future<void> _copySelectedFilesToOsClipboard(BrowserState state) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    final files = _selectedEntries(state).where((e) => !e.isDir).toList();
    if (files.isEmpty) return;
    final strings = ref.read(appStringsProvider);
    ref.read(transferDrawerProvider.notifier).setOpen(true);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.isZh
                ? '正在缓存 ${files.length} 个文件到剪贴板（详见右侧传输进度）…'
                : 'Caching ${files.length} file(s) to OS clipboard (see Transfers)…',
          ),
        ),
      );
    }
    try {
      final paths = <String>[];
      for (final file in files) {
        final local = await NativeFileBridge.cacheViaTransferQueue(
          ref: ref,
          serverId: serverId,
          entry: file,
        );
        paths.add(local);
      }
      final ok = await NativeFileBridge.copyFilesToOsClipboard(paths);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              ok
                  ? (strings.isZh
                        ? '已复制 ${paths.length} 个文件，可直接 Ctrl+V 粘贴到电脑文件夹'
                        : 'Copied ${paths.length} file(s) to OS clipboard — paste anywhere')
                  : (strings.isZh
                        ? '文件已缓存，但写入系统剪贴板失败'
                        : 'Cached locally, but OS clipboard copy failed'),
            ),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.toString())));
      }
    }
  }

  Future<void> _enqueueDownload(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
  ) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    final strings = ref.read(appStringsProvider);
    final defaultPath =
        '${Directory.systemTemp.path}${Platform.pathSeparator}${entry.name}';
    var target = await NativeFileBridge.pickSaveFilePath(
      suggestedName: entry.name,
      title: strings.isZh ? '选择保存位置' : 'Save File As',
    );
    if (target == null && context.mounted) {
      target = await promptDesktopTextDialog(
        context,
        title: strings.isZh ? '保存到本地路径' : 'Save File To',
        label: strings.isZh ? '完整保存路径' : 'Destination path',
        initial: defaultPath,
      );
    }
    if (target == null || target.trim().isEmpty) return;
    await ref
        .read(transferListProvider.notifier)
        .enqueueDownload(
          serverId: serverId,
          remotePath: entry.path,
          localPath: target,
        );
    ref.read(transferDrawerProvider.notifier).setOpen(true);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          strings.isZh
              ? '已加入下载队列：${entry.name} -> $target'
              : 'Queued download: ${entry.name}',
        ),
      ),
    );
  }

  void _stageRemoteClipboard(FileEntry entry, {required bool isCut}) {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    final state = ref.read(browserProvider);
    final selected = _selectedEntries(state);
    final targets = selected.any((e) => e.path == entry.path)
        ? selected
        : <FileEntry>[entry];
    final names = targets.map((e) => e.name).toList(growable: false);
    ref
        .read(remoteClipboardProvider.notifier)
        .setItems(
          serverId: serverId,
          srcDir: state.path,
          names: names,
          isCut: isCut,
        );
    final strings = ref.read(appStringsProvider);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.isZh
                ? '已${isCut ? '剪切' : '复制'} ${names.length} 项（进入目标文件夹后右键粘贴即可${isCut ? '移动' : '复制'}）'
                : '${isCut ? 'Cut' : 'Copied'} ${names.length} item(s) — paste in destination folder',
          ),
        ),
      );
    }
  }

  Future<void> _pasteRemoteClipboard(BuildContext context) async {
    final clip = ref.read(remoteClipboardProvider);
    if (clip == null) return;
    final ok = await ref.read(browserProvider.notifier).pasteFromClipboard();
    if (!ok || !context.mounted) return;
    final strings = ref.read(appStringsProvider);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          strings.isZh
              ? '已${clip.isCut ? '移动' : '复制'} ${clip.names.length} 项到当前目录'
              : '${clip.isCut ? 'Moved' : 'Copied'} ${clip.names.length} item(s) here',
        ),
      ),
    );
  }

  Future<void> _promptMoveEntry(BuildContext context, FileEntry entry) async {
    final strings = ref.read(appStringsProvider);
    final state = ref.read(browserProvider);
    final selected = _selectedEntries(state);
    final targets = selected.any((e) => e.path == entry.path)
        ? selected
        : <FileEntry>[entry];
    final dstDir = await promptDesktopTextDialog(
      context,
      title: strings.isZh ? '移动到目标目录' : 'Move to Directory',
      label: strings.isZh ? '目标目录路径（例如 /Movies）' : 'Target path (e.g. /Movies)',
      initial: state.path,
    );
    if (dstDir == null ||
        dstDir.trim().isEmpty ||
        dstDir.trim() == state.path) {
      return;
    }
    await ref
        .read(browserProvider.notifier)
        .moveItems(
          srcDir: state.path,
          dstDir: dstDir.trim(),
          names: targets.map((e) => e.name).toList(growable: false),
        );
    _clearSelection();
  }

  Future<void> _promptCustomSpeedLimit(BuildContext context) async {
    final strings = ref.read(appStringsProvider);
    final currentMb = _speedLimitBps > 0
        ? (_speedLimitBps / (1024 * 1024)).toStringAsFixed(1)
        : '';
    final raw = await promptDesktopTextDialog(
      context,
      title: strings.isZh ? '自定义传输限速' : 'Custom Transfer Speed Limit',
      label: strings.isZh
          ? '速率上限（MB/s，0 表示不限速）'
          : 'Limit in MB/s (0 = unlimited)',
      initial: currentMb,
    );
    if (raw == null) return;
    final parsed = double.tryParse(raw.trim());
    if (parsed == null || parsed < 0) return;
    final bps = parsed <= 0 ? 0 : (parsed * 1024 * 1024).round();
    setState(() => _speedLimitBps = bps);
    await ref.read(transferListProvider.notifier).setSpeedLimit(bps);
  }

  Future<void> _copyStreamLink(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
  ) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    final url = await ref
        .read(coreRepositoryProvider)
        .resolvePlaybackUrl(serverId: serverId, path: entry.path);
    await Clipboard.setData(ClipboardData(text: url));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Copied stream link: ${entry.name}')),
    );
  }

  Future<void> _openExternally(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
  ) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    final strings = ref.read(appStringsProvider);
    ref.read(transferDrawerProvider.notifier).setOpen(true);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.isZh
                ? '正在缓存 ${entry.name}（详见右侧传输进度），完成后自动调用本机应用打开…'
                : 'Caching ${entry.name} (see Transfers), will open with default app…',
          ),
        ),
      );
    }
    try {
      final localPath = await NativeFileBridge.cacheViaTransferQueue(
        ref: ref,
        serverId: serverId,
        entry: entry,
      );
      final ok = await NativeFileBridge.openWithNativeApp(localPath);
      if (!ok && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              strings.isZh
                  ? '无法调用系统默认应用打开 ${entry.name}'
                  : 'Could not open ${entry.name} in a native app',
            ),
          ),
        );
      }
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.toString())));
      }
    }
  }

  Future<void> _promptUpload(
    BuildContext context,
    WidgetRef ref,
    String currentDir,
  ) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    final localPath = await promptDesktopTextDialog(
      context,
      title: 'Upload local file',
      label: 'Local file path',
    );
    if (localPath == null || localPath.trim().isEmpty) return;
    final trimmed = localPath.trim();
    final name = trimmed.split(RegExp(r'[/\\]')).last;
    final remotePath = currentDir == '/' ? '/$name' : '$currentDir/$name';
    await ref
        .read(transferListProvider.notifier)
        .enqueueUpload(
          serverId: serverId,
          localPath: trimmed,
          remotePath: remotePath,
        );
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('Queued upload: $name')));
  }

  Future<void> _promptNewFolder(BuildContext context, WidgetRef ref) async {
    final name = await promptDesktopTextDialog(
      context,
      title: 'New folder',
      label: 'Name',
    );
    if (name == null || name.isEmpty) return;
    await ref.read(browserProvider.notifier).createFolder(name);
  }

  Future<void> _promptRename(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
  ) async {
    final name = await promptDesktopTextDialog(
      context,
      title: 'Rename',
      label: 'New name',
      initial: entry.name,
    );
    if (name == null || name.isEmpty) return;
    await ref.read(browserProvider.notifier).rename(entry, name);
  }
}
