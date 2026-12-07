import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/platform/shortcut_matcher.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/offline_download_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_chrome_widgets.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_context_menus.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_hub_views.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_inspector_pane.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_sidebar.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_split_pane.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/widgets/breadcrumb_bar.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/orbis_destination_picker_dialog.dart';
import 'package:orbis/features/browser/widgets/orbis_dialogs.dart';
import 'package:orbis/features/browser/widgets/orbis_share_dialog.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/features/transfers/offline_download_dialog.dart';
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
  double? _dragSizeColWidth;
  double? _dragModifiedColWidth;
  Timer? _colPersistTimer;
  bool _inspectorOpen = false;
  bool _splitViewOpen = false;
  String _splitServerId = kLocalServerId;
  String _splitPath = '/';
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

  DesktopContentSection get _section => _activeTab.section;

  Set<String> get _selectedPaths => _activeTab.selectedPaths;

  @override
  void dispose() {
    _colPersistTimer?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    _shellFocus.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _resizeDesktopColumns({double? sizeDelta, double? modifiedDelta}) {
    final settings = ref.read(appSettingsProvider);
    var sizeW = _dragSizeColWidth ?? settings.desktopSizeColWidth;
    var modW = _dragModifiedColWidth ?? settings.desktopModifiedColWidth;
    if (sizeDelta != null) {
      // Dragging the Name | Size handle left widens Size; right widens Name.
      sizeW = (sizeW - sizeDelta).clamp(72.0, 220.0);
    }
    if (modifiedDelta != null) {
      // Dragging the Size | Modified handle left widens Modified; right widens Size.
      modW = (modW - modifiedDelta).clamp(116.0, 280.0);
    }
    setState(() {
      _dragSizeColWidth = sizeW;
      _dragModifiedColWidth = modW;
    });
    _colPersistTimer?.cancel();
    _colPersistTimer = Timer(const Duration(milliseconds: 220), () {
      if (!mounted) return;
      ref
          .read(appSettingsProvider.notifier)
          .setDesktopColumnWidths(sizeWidth: sizeW, modifiedWidth: modW);
    });
  }

  void _resetDesktopColumns() {
    _colPersistTimer?.cancel();
    setState(() {
      _dragSizeColWidth = 108;
      _dragModifiedColWidth = 172;
    });
    ref
        .read(appSettingsProvider.notifier)
        .setDesktopColumnWidths(sizeWidth: 108, modifiedWidth: 172);
  }

  void _toggleTransferDrawer() {
    final opening = !ref.read(transferDrawerProvider);
    ref.read(transferDrawerProvider.notifier).setOpen(opening);
    if (opening && MediaQuery.sizeOf(context).width < 1480) {
      setState(() => _inspectorOpen = false);
    }
  }

  void _captureActiveTabState() {
    final tab = _activeTab;
    if (tab.section != DesktopContentSection.files) return;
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
    if (target.section != DesktopContentSection.files) return;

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
    if (active.section != DesktopContentSection.files) return;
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

  void _syncNavHistory(BrowserState state) {
    final tab = _activeTab;
    final current = tab.section == DesktopContentSection.files
        ? DesktopNavEntry(
            section: DesktopContentSection.files,
            serverId: ref.read(activeServerIdProvider),
            path: state.path,
          )
        : DesktopNavEntry(section: tab.section);
    final tracked = tab.trackedNavEntry;
    if (tracked == null) {
      tab.trackedNavEntry = current;
      return;
    }
    if (current != tracked) {
      tab.navBackStack.add(tracked);
      if (tab.navBackStack.length > 40) tab.navBackStack.removeAt(0);
      tab.navForwardStack.clear();
      tab.trackedNavEntry = current;
    }
  }

  void _applyNavEntry(DesktopNavEntry target, {required bool recordHistory}) {
    final tab = _activeTab;
    final current =
        tab.trackedNavEntry ??
        (tab.section == DesktopContentSection.files
            ? DesktopNavEntry(
                section: DesktopContentSection.files,
                serverId: ref.read(activeServerIdProvider),
                path: ref.read(browserProvider).path,
              )
            : DesktopNavEntry(section: tab.section));
    if (target == current) return;

    if (recordHistory) {
      tab.navBackStack.add(current);
      if (tab.navBackStack.length > 40) tab.navBackStack.removeAt(0);
      tab.navForwardStack.clear();
    }
    tab.trackedNavEntry = target;
    _clearFilterState();

    setState(() {
      tab.section = target.section;
      tab.selectedPaths.clear();
      tab.lastAnchorIndex = null;
      if (target.section == DesktopContentSection.files) {
        tab.path = target.path;
        if (target.serverId != null) {
          tab.serverId = target.serverId;
        }
      }
    });

    if (target.section == DesktopContentSection.files) {
      final currentSid = ref.read(activeServerIdProvider);
      final targetSid = target.serverId ?? currentSid;
      final serverChanged = targetSid != null && targetSid != currentSid;
      if (serverChanged) {
        ref.read(activeServerIdProvider.notifier).select(targetSid);
      }
      final currentPath = ref.read(browserProvider).path;
      if (serverChanged || currentPath != target.path) {
        unawaited(ref.read(browserProvider.notifier).navigateTo(target.path));
      }
    }
  }

  void _openSection(DesktopContentSection next) {
    if (next == DesktopContentSection.files) {
      final sid = _activeTab.serverId ?? ref.read(activeServerIdProvider);
      final path = _activeTab.path.isNotEmpty ? _activeTab.path : '/';
      _applyNavEntry(
        DesktopNavEntry(
          section: DesktopContentSection.files,
          serverId: sid,
          path: path,
        ),
        recordHistory: true,
      );
      return;
    }
    _applyNavEntry(DesktopNavEntry(section: next), recordHistory: true);
  }

  void _openLocation(String serverId, String path) {
    _applyNavEntry(
      DesktopNavEntry(
        section: DesktopContentSection.files,
        serverId: serverId,
        path: path,
      ),
      recordHistory: true,
    );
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
    final tab = _activeTab;
    if (tab.navBackStack.isEmpty) {
      if (tab.section != DesktopContentSection.files) {
        _openSection(DesktopContentSection.files);
      } else {
        _clearFilterState();
        final state = ref.read(browserProvider);
        if (!state.isAtRoot) {
          ref.read(browserProvider.notifier).goUp();
        }
      }
      return;
    }
    final current =
        tab.trackedNavEntry ??
        (tab.section == DesktopContentSection.files
            ? DesktopNavEntry(
                section: DesktopContentSection.files,
                serverId: ref.read(activeServerIdProvider),
                path: ref.read(browserProvider).path,
              )
            : DesktopNavEntry(section: tab.section));
    final prev = tab.navBackStack.removeLast();
    tab.navForwardStack.add(current);
    _applyNavEntry(prev, recordHistory: false);
  }

  void _navigateForward() {
    final tab = _activeTab;
    if (tab.navForwardStack.isEmpty) return;
    final current =
        tab.trackedNavEntry ??
        (tab.section == DesktopContentSection.files
            ? DesktopNavEntry(
                section: DesktopContentSection.files,
                serverId: ref.read(activeServerIdProvider),
                path: ref.read(browserProvider).path,
              )
            : DesktopNavEntry(section: tab.section));
    final next = tab.navForwardStack.removeLast();
    tab.navBackStack.add(current);
    _applyNavEntry(next, recordHistory: false);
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
    final supportsOfflineDl = ref.read(activeOfflineToolsProvider).isNotEmpty;
    final action = await showDesktopBlankContextMenu(
      context: context,
      ref: ref,
      globalPosition: globalPosition,
      viewMode: _viewMode,
      supportsOfflineDl: supportsOfflineDl,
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
      case 'offline_download':
        await showOfflineDownloadDialog(
          context: context,
          ref: ref,
          targetPath: state.path,
        );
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
    final perms = ref.watch(activeDirectoryPermissionsProvider);
    _syncSelectionForState(state);
    _syncActiveTab(state);
    _syncNavHistory(state);
    final inFiles = _section == DesktopContentSection.files;
    final selected = inFiles ? _selectedEntries(state) : const <FileEntry>[];
    final inspectedEntry = inFiles
        ? (selected.length == 1
              ? selected.first
              : (selected.isEmpty && state.entries.isNotEmpty
                    ? state.entries.first
                    : null))
        : null;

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
          if (_section == DesktopContentSection.files) {
            notifier.refresh();
          }
        },
        bind(
          'focusSearch',
          const SingleActivator(LogicalKeyboardKey.keyF, control: true),
        ): () {
          if (_section == DesktopContentSection.files) {
            _searchFocus.requestFocus();
          }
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
              child: LayoutBuilder(
                builder: (context, constraints) {
                  // On 1366px-class laptops, avoid squeezing the center file
                  // pane by rendering Inspector and Transfers mutually
                  // exclusively when width < 1480px.
                  final canShowBothSidePanes = constraints.maxWidth >= 1480;
                  final showSplit =
                      inFiles && _splitViewOpen && constraints.maxWidth >= 960;
                  final activeServerId = ref.watch(activeServerIdProvider);
                  final secondaryPerms = showSplit
                      ? (ref
                                .watch(
                                  pathPermissionsProvider((
                                    serverId: _splitServerId,
                                    path: _splitPath,
                                  )),
                                )
                                .value ??
                            defaultAccountPermissions)
                      : defaultAccountPermissions;
                  final canCopyToSplit =
                      showSplit &&
                      activeServerId != null &&
                      canAcceptTransferInto(
                        srcServerId: activeServerId,
                        dstServerId: _splitServerId,
                        isMove: false,
                        dstPerms: secondaryPerms,
                      );
                  final showTransfers =
                      drawerOpen &&
                      (!showSplit || constraints.maxWidth >= 1560);
                  final showInspector =
                      inFiles &&
                      _inspectorOpen &&
                      !showSplit &&
                      (canShowBothSidePanes || !showTransfers);
                  final serversList =
                      ref.watch(serverListProvider).value ??
                      const <ServerConfig>[];
                  final localRootsList = ref.watch(localRootsProvider);
                  final libraryState = ref.watch(libraryProvider);
                  final strings = ref.watch(appStringsProvider);
                  final statusCustomSummary = switch (_section) {
                    DesktopContentSection.files => null,
                    DesktopContentSection.hub =>
                      strings.isZh
                          ? '${serversList.length} 个云端站点 · ${localRootsList.length} 个本机位置'
                          : '${serversList.length} cloud sites · ${localRootsList.length} local locations',
                    DesktopContentSection.favorites =>
                      strings.isZh
                          ? '共 ${libraryState.favorites.length} 项收藏'
                          : '${libraryState.favorites.length} favorites',
                    DesktopContentSection.history =>
                      strings.isZh
                          ? '共 ${libraryState.history.length} 条访问记录'
                          : '${libraryState.history.length} recent items',
                  };
                  return Padding(
                    padding: const EdgeInsets.all(AppTheme.gutter),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 238,
                          child: AppTheme.frostedPanel(
                            context,
                            child: DesktopSiteSidebar(
                              section: _section,
                              transfersOpen: drawerOpen,
                              onSelectSection: _openSection,
                              onOpenLocation: _openLocation,
                              onToggleTransfers: _toggleTransferDrawer,
                              onOpenEntry: widget.onOpenEntry,
                              pinnedFolders: libraryState
                                  .favoritesFor(activeServerId)
                                  .where((f) => f.isDir)
                                  .map((f) => f.toFileEntry())
                                  .toList(growable: false),
                              onOpenPinned: (path) {
                                final sid = activeServerId;
                                if (sid != null) {
                                  _openLocation(sid, path);
                                }
                              },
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
                                  splitViewOpen: inFiles && _splitViewOpen,
                                  onToggleSplitView: inFiles
                                      ? () {
                                          setState(() {
                                            _splitViewOpen = !_splitViewOpen;
                                            if (_splitViewOpen) {
                                              _inspectorOpen = false;
                                            }
                                          });
                                        }
                                      : null,
                                ),
                                const Divider(height: 1),
                                _toolbar(context),
                                const Divider(height: 1),
                                if (inFiles && state.errorMessage != null)
                                  _buildErrorBanner(
                                    context,
                                    state.errorMessage!,
                                  ),
                                Expanded(child: _content(context)),
                                if (_section == DesktopContentSection.files &&
                                    _selectedPaths.isNotEmpty) ...[
                                  const Divider(height: 1),
                                  DesktopSelectionBar(
                                    selected: selected,
                                    canRename: perms.canRename,
                                    canMove: perms.canMove,
                                    canDelete: perms.canDelete,
                                    onCopy: () => _stageEntriesToClipboard(
                                      selected,
                                      isCut: false,
                                    ),
                                    onCopyTo: selected.isNotEmpty
                                        ? () => unawaited(
                                            _promptMoveEntry(
                                              context,
                                              selected.first,
                                              isCopy: true,
                                            ),
                                          )
                                        : null,
                                    onCut: () => _stageEntriesToClipboard(
                                      selected,
                                      isCut: true,
                                    ),
                                    onMoveTo: selected.isNotEmpty
                                        ? () => unawaited(
                                            _promptMoveEntry(
                                              context,
                                              selected.first,
                                            ),
                                          )
                                        : null,
                                    onCopyToSplit:
                                        canCopyToSplit && selected.isNotEmpty
                                        ? () => unawaited(
                                            _transferToSplitPane(
                                              context,
                                              selected,
                                              isMove: false,
                                            ),
                                          )
                                        : null,
                                    onDownload: () => unawaited(
                                      _batchDownload(context, ref, selected),
                                    ),
                                    onRename: (entry) =>
                                        _promptRename(context, ref, entry),
                                    onDelete: () => unawaited(
                                      _confirmAndDelete(context, selected),
                                    ),
                                    onClear: _clearSelection,
                                  ),
                                ],
                                const Divider(height: 1),
                                DesktopStatusBar(
                                  state: state,
                                  selected: selected,
                                  speedLimitBps: _speedLimitBps,
                                  customSummary: statusCustomSummary,
                                  onOpenTransfers: () => ref
                                      .read(transferDrawerProvider.notifier)
                                      .setOpen(true),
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
                        if (showSplit) ...[
                          const SizedBox(width: AppTheme.gutter),
                          Expanded(
                            child: AppTheme.frostedPanel(
                              context,
                              elevated: true,
                              child: DesktopSecondaryPane(
                                primaryServerId: ref.watch(
                                  activeServerIdProvider,
                                ),
                                primaryPath: state.path,
                                onLocationChanged: (sid, path) {
                                  if (_splitServerId == sid &&
                                      _splitPath == path) {
                                    return;
                                  }
                                  if (mounted) {
                                    setState(() {
                                      _splitServerId = sid;
                                      _splitPath = path;
                                    });
                                  } else {
                                    _splitServerId = sid;
                                    _splitPath = path;
                                  }
                                },
                                onTransferToPrimary:
                                    ({
                                      required String srcServerId,
                                      required String srcDir,
                                      required List<String> names,
                                      required bool isMove,
                                    }) async {
                                      final dstSid = ref.read(
                                        activeServerIdProvider,
                                      );
                                      if (dstSid == null) return;
                                      final queued = await ref
                                          .read(browserProvider.notifier)
                                          .transferItemsTo(
                                            srcServerId: srcServerId,
                                            srcDir: srcDir,
                                            dstServerId: dstSid,
                                            dstDir: ref
                                                .read(browserProvider)
                                                .path,
                                            names: names,
                                            isMove: isMove,
                                          );
                                      if (queued > 0) {
                                        ref
                                            .read(
                                              transferDrawerProvider.notifier,
                                            )
                                            .setOpen(true);
                                      }
                                    },
                                onClose: () =>
                                    setState(() => _splitViewOpen = false),
                              ),
                            ),
                          ),
                        ],
                        if (showInspector) ...[
                          const SizedBox(width: AppTheme.gutter),
                          SizedBox(
                            width: 284,
                            child: AppTheme.frostedPanel(
                              context,
                              child: DesktopInspectorPane(
                                entry: inspectedEntry,
                                selectedEntries: selected,
                                canRename: perms.canRename,
                                canDelete: perms.canDelete,
                                onClose: () =>
                                    setState(() => _inspectorOpen = false),
                                onOpen: inspectedEntry == null
                                    ? null
                                    : () => _open(inspectedEntry),
                                onDownload:
                                    inspectedEntry == null ||
                                        inspectedEntry.isDir
                                    ? null
                                    : () => _enqueueDownload(
                                        context,
                                        ref,
                                        inspectedEntry,
                                      ),
                                onShare:
                                    inspectedEntry == null ||
                                        inspectedEntry.isDir
                                    ? null
                                    : () => unawaited(
                                        _openShareDialog(
                                          context,
                                          inspectedEntry,
                                        ),
                                      ),
                                isFavorite:
                                    inspectedEntry != null &&
                                    activeServerId != null &&
                                    libraryState.isFavorite(
                                      activeServerId,
                                      inspectedEntry.path,
                                    ),
                                onToggleFavorite:
                                    inspectedEntry == null ||
                                        activeServerId == null
                                    ? null
                                    : () => ref
                                          .read(libraryProvider.notifier)
                                          .toggleFavorite(
                                            serverId: activeServerId,
                                            entry: inspectedEntry,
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
                                    : () => unawaited(
                                        _confirmAndDelete(context, <FileEntry>[
                                          inspectedEntry,
                                        ]),
                                      ),
                                onBatchDownload: () => unawaited(
                                  _batchDownload(context, ref, selected),
                                ),
                                onBatchDelete: () => unawaited(
                                  _confirmAndDelete(context, selected),
                                ),
                              ),
                            ),
                          ),
                        ],
                        if (showTransfers) ...[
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
                  );
                },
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
    final shortcuts = ref.read(appSettingsProvider).shortcuts;
    bool hit(String id, String fallback) =>
        ShortcutMatcher.matchesEvent(event, shortcuts[id] ?? fallback);

    if (hit('toggleTransfers', 'Ctrl+J')) {
      _toggleTransferDrawer();
      return KeyEventResult.handled;
    }
    if (_section != DesktopContentSection.files) {
      return KeyEventResult.ignored;
    }
    if (hit('toggleInspector', 'Ctrl+I')) {
      final next = !_inspectorOpen;
      setState(() => _inspectorOpen = next);
      if (next && MediaQuery.sizeOf(context).width < 1480) {
        ref.read(transferDrawerProvider.notifier).setOpen(false);
      }
      return KeyEventResult.handled;
    }
    if (hit('toggleSplitView', 'Ctrl+\\')) {
      setState(() {
        _splitViewOpen = !_splitViewOpen;
        if (_splitViewOpen) _inspectorOpen = false;
      });
      return KeyEventResult.handled;
    }
    if (hit('toggleViewMode', 'Ctrl+Shift+V')) {
      setState(() {
        _viewMode = _viewMode == DesktopViewMode.details
            ? DesktopViewMode.grid
            : DesktopViewMode.details;
      });
      return KeyEventResult.handled;
    }

    if (hit('selectAll', 'Ctrl+A')) {
      _selectAll(state);
      return KeyEventResult.handled;
    }
    if (hit('copy', 'Ctrl+C') && _selectedPaths.isNotEmpty) {
      _stageEntriesToClipboard(_selectedEntries(state), isCut: false);
      return KeyEventResult.handled;
    }
    if (hit('cut', 'Ctrl+X') && _selectedPaths.isNotEmpty) {
      if (ref.read(activeDirectoryPermissionsProvider).canMove) {
        _stageEntriesToClipboard(_selectedEntries(state), isCut: true);
      }
      return KeyEventResult.handled;
    }
    if (hit('paste', 'Ctrl+V')) {
      final clip = ref.read(remoteClipboardProvider);
      final activeId = ref.read(activeServerIdProvider);
      final perms = ref.read(activeDirectoryPermissionsProvider);
      if (canPasteRemoteClipboard(
        clip: clip,
        activeServerId: activeId,
        activePerms: perms,
      )) {
        unawaited(_pasteRemoteClipboard(context));
      }
      return KeyEventResult.handled;
    }
    if (hit('newFolder', 'Ctrl+Shift+N')) {
      if (ref.read(activeDirectoryPermissionsProvider).canWrite) {
        unawaited(_promptNewFolder(context, ref));
      }
      return KeyEventResult.handled;
    }
    if (hit('rename', 'F2')) {
      final picked = _selectedEntries(state);
      if (picked.length == 1 &&
          ref.read(activeDirectoryPermissionsProvider).canRename) {
        unawaited(_promptRename(context, ref, picked.first));
      }
      return KeyEventResult.handled;
    }
    if (hit('goUp', 'Backspace')) {
      _clearFilterState();
      if (!state.isAtRoot) {
        notifier.goUp();
      } else {
        _openSection(DesktopContentSection.hub);
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      final picked = _selectedEntries(state);
      if (picked.length == 1) {
        _open(picked.first);
        return KeyEventResult.handled;
      }
    }
    if (hit('delete', 'Delete')) {
      final picked = _selectedEntries(state);
      if (picked.isNotEmpty &&
          ref.read(activeDirectoryPermissionsProvider).canDelete) {
        unawaited(_confirmAndDelete(context, picked));
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  Widget _buildErrorBanner(BuildContext context, String rawError) {
    final strings = ref.watch(appStringsProvider);
    final activeServer = ref.watch(activeServerProvider);
    final scheme = Theme.of(context).colorScheme;
    final message = formatCoreError(
      rawError,
      strings,
      serverType: activeServer?.serverType,
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      color: scheme.errorContainer,
      child: Row(
        children: [
          Icon(
            Icons.error_outline_rounded,
            size: 18,
            color: scheme.onErrorContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: scheme.onErrorContainer,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          TextButton(
            onPressed: () => ref.read(browserProvider.notifier).refresh(),
            child: Text(strings.refresh),
          ),
          IconButton(
            tooltip: strings.cancel,
            visualDensity: VisualDensity.compact,
            onPressed: () => ref.read(browserProvider.notifier).dismissError(),
            icon: Icon(
              Icons.close_rounded,
              size: 16,
              color: scheme.onErrorContainer,
            ),
          ),
        ],
      ),
    );
  }

  Widget _toolbar(BuildContext context) {
    final state = ref.watch(browserProvider);
    final notifier = ref.read(browserProvider.notifier);
    final strings = ref.watch(appStringsProvider);
    final perms = ref.watch(activeDirectoryPermissionsProvider);
    final activeServer = ref.watch(activeServerProvider);
    final isLocal = ref.watch(isLocalStorageActiveProvider);
    final drawerOpen = ref.watch(transferDrawerProvider);
    final transfers = ref.watch(transferListProvider).value ?? const [];
    final runningTransfers = transfers
        .where((t) => t.status == TransferStatus.running)
        .length;
    final scheme = Theme.of(context).colorScheme;
    final caps = PlatformCapabilities.resolve(
      formFactor: AppFormFactor.desktop,
      platform: Theme.of(context).platform,
    );
    final density = caps.isTouchPrimary
        ? VisualDensity.standard
        : VisualDensity.compact;
    final iconSize = caps.isTouchPrimary ? 21.0 : 18.0;
    final rootCrumbLabel = isLocal
        ? (strings.isZh ? '本机存储' : 'Local')
        : (activeServer?.name ?? (strings.isZh ? '根目录' : 'Home'));
    final inFiles = _section == DesktopContentSection.files;
    final activeServerId = ref.watch(activeServerIdProvider);
    final pathSegments = state.path
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    final canFavoriteCurrentDir =
        inFiles && activeServerId != null && pathSegments.isNotEmpty;
    final isCurrentDirStarred =
        canFavoriteCurrentDir &&
        ref.watch(libraryProvider).isFavorite(activeServerId, state.path);
    final canGoBack =
        _activeTab.navBackStack.isNotEmpty || !inFiles || !state.isAtRoot;
    final canGoForward = _activeTab.navForwardStack.isNotEmpty;

    return Container(
      height: caps.isTouchPrimary ? 60 : 54,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      color: AppTheme.chromeSurface(context),
      child: Row(
        children: [
          IconButton(
            tooltip: strings.isZh ? '后退 (Alt+←)' : 'Back (Alt+Left)',
            visualDensity: density,
            onPressed: canGoBack ? _navigateBack : null,
            icon: Icon(Icons.arrow_back_rounded, size: iconSize),
          ),
          IconButton(
            tooltip: strings.isZh ? '前进 (Alt+→)' : 'Forward (Alt+Right)',
            visualDensity: density,
            onPressed: canGoForward ? _navigateForward : null,
            icon: Icon(Icons.arrow_forward_rounded, size: iconSize),
          ),
          if (inFiles)
            IconButton(
              tooltip: state.isAtRoot
                  ? (strings.isZh ? '返回全部位置' : 'All Locations')
                  : strings.backToParent,
              visualDensity: density,
              onPressed: state.isAtRoot
                  ? () => _openSection(DesktopContentSection.hub)
                  : notifier.goUp,
              icon: Icon(Icons.arrow_upward, size: iconSize),
            ),
          const SizedBox(width: 4),
          Expanded(
            flex: 3,
            child: inFiles
                ? BreadcrumbBar(
                    path: state.path,
                    hubLabel: strings.isZh ? '全部位置' : 'All',
                    onOpenHub: () => _openSection(DesktopContentSection.hub),
                    rootLabel: rootCrumbLabel,
                    onNavigate: notifier.navigateTo,
                    onRefresh: notifier.refresh,
                    isFavorite: isCurrentDirStarred,
                    favoriteTooltip: isCurrentDirStarred
                        ? (strings.isZh
                              ? '取消收藏当前目录'
                              : 'Remove folder from Favorites')
                        : (strings.isZh
                              ? '将当前目录加入收藏夹'
                              : 'Add folder to Favorites'),
                    onToggleFavorite: canFavoriteCurrentDir
                        ? () {
                            final folderEntry = FileEntry(
                              name: pathSegments.last,
                              path: state.path,
                              isDir: true,
                              size: 0,
                              modifiedAt:
                                  DateTime.now().millisecondsSinceEpoch ~/ 1000,
                              fileType: FileType.directory,
                            );
                            ref
                                .read(libraryProvider.notifier)
                                .toggleFavorite(
                                  serverId: activeServerId,
                                  entry: folderEntry,
                                );
                          }
                        : null,
                  )
                : Row(
                    children: [
                      Icon(
                        switch (_section) {
                          DesktopContentSection.hub => Icons.apps_rounded,
                          DesktopContentSection.favorites => Icons.star_rounded,
                          DesktopContentSection.history =>
                            Icons.history_rounded,
                          DesktopContentSection.files => Icons.folder_outlined,
                        },
                        size: 17,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        switch (_section) {
                          DesktopContentSection.hub =>
                            strings.isZh ? '全部位置' : 'All Locations',
                          DesktopContentSection.favorites =>
                            strings.isZh ? '收藏夹' : 'Favorites',
                          DesktopContentSection.history =>
                            strings.isZh ? '最近访问' : 'Recent History',
                          DesktopContentSection.files => rootCrumbLabel,
                        },
                        style: Theme.of(context).textTheme.titleSmall
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
          ),
          if (inFiles && perms.isReadOnly) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: scheme.secondaryContainer.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(AppTheme.radiusSm),
              ),
              child: Text(
                strings.isZh ? '只读' : 'Read-only',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: scheme.onSecondaryContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
          if (inFiles) ...[
            const SizedBox(width: 8),
            Flexible(
              flex: 2,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: 248,
                  minWidth: 120,
                  maxHeight: caps.isTouchPrimary ? 40 : 34,
                ),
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
                      color: state.isSearching ? scheme.primary : null,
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
                                  icon: const Icon(
                                    Icons.keyboard_return_rounded,
                                  ),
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
                  onSubmitted: (query) => notifier.search(query),
                ),
              ),
            ),
            const SizedBox(width: 4),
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
              onPressed: () {
                final next = !_inspectorOpen;
                setState(() => _inspectorOpen = next);
                if (next && MediaQuery.sizeOf(context).width < 1480) {
                  ref.read(transferDrawerProvider.notifier).setOpen(false);
                }
              },
              icon: Icon(
                _inspectorOpen ? Icons.info : Icons.info_outline,
                size: iconSize,
                color: _inspectorOpen ? scheme.primary : null,
              ),
            ),
            if (ref.watch(activeOfflineToolsProvider).isNotEmpty &&
                perms.canOfflineDl)
              IconButton(
                tooltip: strings.isZh ? '云端离线下载' : 'Cloud Offline Download',
                visualDensity: density,
                onPressed: () => showOfflineDownloadDialog(
                  context: context,
                  ref: ref,
                  targetPath: state.path,
                ),
                icon: Icon(Icons.cloud_download_outlined, size: iconSize),
              ),
            IconButton(
              tooltip: perms.canWrite
                  ? strings.uploadFile
                  : (strings.isZh ? '只读账号无法上传' : 'Read-only account'),
              visualDensity: density,
              onPressed: perms.canWrite
                  ? () => _promptUpload(context, ref, state.path)
                  : null,
              icon: Icon(Icons.upload_file_outlined, size: iconSize),
            ),
            IconButton(
              tooltip: perms.canWrite
                  ? strings.newFolder
                  : (strings.isZh ? '只读账号无法新建文件夹' : 'Read-only account'),
              visualDensity: density,
              onPressed: perms.canWrite
                  ? () => _promptNewFolder(context, ref)
                  : null,
              icon: Icon(Icons.create_new_folder_outlined, size: iconSize),
            ),
          ],
          const SizedBox(width: 4),
          // Unambiguous frosted pill for the Transfer Queue drawer (replaces
          // the easily-confused bare download arrow icon).
          Tooltip(
            message: strings.transfers,
            child: Material(
              color: drawerOpen
                  ? scheme.primary.withValues(alpha: 0.16)
                  : AppTheme.panelSurface(context).withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(AppTheme.radiusMd),
              child: InkWell(
                borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                onTap: _toggleTransferDrawer,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                    border: Border.all(
                      color: drawerOpen
                          ? scheme.primary.withValues(alpha: 0.42)
                          : AppTheme.hairline(context),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        drawerOpenIcon(drawerOpen),
                        size: 16,
                        color: drawerOpen
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        strings.isZh ? '传输' : 'Queue',
                        style: Theme.of(context).textTheme.labelMedium
                            ?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: drawerOpen
                                  ? scheme.primary
                                  : scheme.onSurface,
                            ),
                      ),
                      if (runningTransfers > 0) ...[
                        const SizedBox(width: 5),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: AppTheme.accent,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '$runningTransfers',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  static IconData drawerOpenIcon(bool open) => Icons.swap_vert_rounded;

  Widget _content(BuildContext context) {
    final state = ref.watch(browserProvider);
    final notifier = ref.read(browserProvider.notifier);
    final settings = ref.watch(appSettingsProvider);
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];
    final isLocal = ref.watch(isLocalStorageActiveProvider);
    final strings = ref.watch(appStringsProvider);

    if (_section == DesktopContentSection.hub) {
      return DesktopAllLocationsHubView(
        onOpenSite: (server) => _openLocation(server.id, '/'),
        onOpenLocalRoot: (root) => _openLocation(kLocalServerId, root.path),
      );
    }
    if (_section == DesktopContentSection.favorites ||
        _section == DesktopContentSection.history) {
      return DesktopLibraryView(
        activeTab: _section == DesktopContentSection.favorites ? 0 : 1,
        onChangeTab: (tab) => _openSection(
          tab == 0
              ? DesktopContentSection.favorites
              : DesktopContentSection.history,
        ),
        onOpenFolder: (serverId, path) => _openLocation(serverId, path),
        onOpenFile: (serverId, entry) {
          ref.read(activeServerIdProvider.notifier).select(serverId);
          widget.onOpenEntry(entry);
        },
      );
    }

    if (!isLocal &&
        servers.isEmpty &&
        !ref.watch(serverListProvider).isLoading) {
      return _buildNoSitesEmptyState(context, strings);
    }
    if (state.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    final sizeColW = _dragSizeColWidth ?? settings.desktopSizeColWidth;
    final modColW = _dragModifiedColWidth ?? settings.desktopModifiedColWidth;
    return LayoutBuilder(
      builder: (context, constraints) {
        // Keep Name column comfortably readable even inside narrow Split View.
        final maxExtra = (constraints.maxWidth - 220).clamp(160.0, 520.0);
        var effSizeW = sizeColW;
        var effModW = modColW;
        if (effSizeW + effModW > maxExtra) {
          final ratio = maxExtra / (effSizeW + effModW);
          effSizeW = (effSizeW * ratio).clamp(64.0, 220.0);
          effModW = (effModW * ratio).clamp(96.0, 280.0);
        }
        return Column(
          children: [
            DesktopSortHeader(
              field: state.sortField,
              ascending: state.ascending,
              sizeWidth: effSizeW,
              modifiedWidth: effModW,
              onSort: notifier.sortBy,
              onResizeSize: (dx) => _resizeDesktopColumns(sizeDelta: dx),
              onResizeModified: (dx) =>
                  _resizeDesktopColumns(modifiedDelta: dx),
              onResetColumnWidths: _resetDesktopColumns,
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
                    ? _buildDetailsList(
                        context,
                        state,
                        sizeColWidth: effSizeW,
                        modifiedColWidth: effModW,
                      )
                    : _buildThumbnailGrid(context, state),
              ),
            ),
          ],
        );
      },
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

  Widget _buildDetailsList(
    BuildContext context,
    BrowserState state, {
    required double sizeColWidth,
    required double modifiedColWidth,
  }) {
    final entries = _visibleEntries(state);
    final strings = ref.watch(appStringsProvider);
    final showLoadMore = _activeTab.localFilter.isEmpty && state.hasMore;
    final isTouchTablet = PlatformCapabilities.resolve(
      formFactor: AppFormFactor.desktop,
      platform: Theme.of(context).platform,
    ).isTouchPrimary;
    final rowExtent = (isTouchTablet ? 50.0 : AppTheme.desktopRowHeight) + 4.0;

    return Scrollbar(
      controller: _scrollController,
      interactive: true,
      child: ListView.builder(
        controller: _scrollController,
        padding: const EdgeInsets.symmetric(vertical: 6),
        itemExtent: rowExtent,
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
          return GestureDetector(
            onSecondaryTapDown: (details) =>
                _showContextMenu(context, details.globalPosition, entry),
            child: FileListTile(
              entry: entry,
              strings: strings,
              tabular: true,
              touchFriendly: isTouchTablet,
              sizeColumnWidth: sizeColWidth,
              modifiedColumnWidth: modifiedColWidth,
              selected: isSelected,
              onTap: () => _handleRowTap(state, index, entry),
              onMorePressed: (pos) => _showContextMenu(context, pos, entry),
            ),
          );
        },
      ),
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
        child: Scrollbar(
          controller: _scrollController,
          interactive: true,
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
      case 'remote_copy_to':
        await _promptMoveEntry(context, entry, isCopy: true);
      case 'open_external':
        await _openExternally(context, ref, entry);
      case 'share_link':
        await _openShareDialog(context, entry);
      case 'copy_link':
        await _copyStreamLink(context, ref, entry);
      case 'download':
        await _enqueueDownload(context, ref, entry);
      case 'rename':
        await _promptRename(context, ref, entry);
      case 'delete':
        await _confirmAndDelete(context, <FileEntry>[entry]);
    }
  }

  Future<void> _confirmAndDelete(
    BuildContext context,
    List<FileEntry> entries,
  ) async {
    if (entries.isEmpty) return;
    final strings = ref.read(appStringsProvider);
    final confirmed = await confirmDeleteEntries(
      context: context,
      strings: strings,
      entries: entries,
    );
    if (!confirmed) return;
    await ref.read(browserProvider.notifier).delete(entries);
    _clearSelection();
  }

  Future<void> _batchDownload(
    BuildContext context,
    WidgetRef ref,
    List<FileEntry> entries,
  ) async {
    final files = entries.where((e) => !e.isDir).toList(growable: false);
    if (files.isEmpty) return;
    if (files.length == 1) {
      await _enqueueDownload(context, ref, files.first);
      return;
    }
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    final strings = ref.read(appStringsProvider);
    final dirPath = await NativeFileBridge.pickDirectoryPath(
      title: strings.isZh ? '选择批量下载保存目录' : 'Choose Download Folder',
    );
    if (dirPath == null || dirPath.trim().isEmpty) return;
    for (final file in files) {
      await ref
          .read(transferListProvider.notifier)
          .enqueueDownload(
            serverId: serverId,
            remotePath: file.path,
            localPath: '$dirPath${Platform.pathSeparator}${file.name}',
          );
    }
    ref.read(transferDrawerProvider.notifier).setOpen(true);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          strings.isZh
              ? '已将 ${files.length} 个文件加入下载队列'
              : 'Queued ${files.length} file(s) for download',
        ),
      ),
    );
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
    final outcome = await NativeFileBridge.pickSaveFileOutcome(
      suggestedName: entry.name,
      title: strings.isZh ? '选择保存位置' : 'Save File As',
    );
    if (outcome.status == NativePickerStatus.cancelled) return;
    var target = outcome.singlePath;
    if (outcome.status == NativePickerStatus.unavailable && context.mounted) {
      target = await showOrbisTextDialog(
        context: context,
        strings: strings,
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

  void _stageEntriesToClipboard(
    List<FileEntry> targets, {
    required bool isCut,
  }) {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null || targets.isEmpty) return;
    final state = ref.read(browserProvider);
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
                ? '已${isCut ? '剪切' : '复制'} ${names.length} 项（进入目标文件夹后按 Ctrl+V 或右键粘贴）'
                : '${isCut ? 'Cut' : 'Copied'} ${names.length} item(s) — press Ctrl+V or paste in destination',
          ),
        ),
      );
    }
  }

  void _stageRemoteClipboard(FileEntry entry, {required bool isCut}) {
    final state = ref.read(browserProvider);
    final selected = _selectedEntries(state);
    final targets = selected.any((e) => e.path == entry.path)
        ? selected
        : <FileEntry>[entry];
    _stageEntriesToClipboard(targets, isCut: isCut);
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

  Future<void> _transferToSplitPane(
    BuildContext context,
    List<FileEntry> targets, {
    required bool isMove,
  }) async {
    final srcSid = ref.read(activeServerIdProvider);
    if (srcSid == null || targets.isEmpty) return;
    final state = ref.read(browserProvider);
    final strings = ref.read(appStringsProvider);
    final queued = await ref
        .read(browserProvider.notifier)
        .transferItemsTo(
          srcServerId: srcSid,
          srcDir: state.path,
          dstServerId: _splitServerId,
          dstDir: _splitPath,
          names: targets.map((e) => e.name).toList(growable: false),
          isMove: isMove,
        );
    _clearSelection();
    if (queued > 0) {
      ref.read(transferDrawerProvider.notifier).setOpen(true);
    }
    if (!context.mounted || queued < 0) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          queued > 0
              ? (strings.isZh
                    ? '已将 $queued 个文件加入传输队列'
                    : 'Queued $queued file(s) for transfer')
              : (strings.isZh
                    ? '已${isMove ? '移动' : '复制'} ${targets.length} 项到右栏'
                    : '${isMove ? 'Moved' : 'Copied'} ${targets.length} item(s) to right pane'),
        ),
      ),
    );
  }

  Future<void> _promptMoveEntry(
    BuildContext context,
    FileEntry entry, {
    bool isCopy = false,
  }) async {
    final srcServerId = ref.read(activeServerIdProvider);
    if (srcServerId == null) return;
    final strings = ref.read(appStringsProvider);
    final state = ref.read(browserProvider);
    final selected = _selectedEntries(state);
    final targets = selected.any((e) => e.path == entry.path)
        ? selected
        : <FileEntry>[entry];
    final choice = await showOrbisDestinationPickerDialog(
      context: context,
      ref: ref,
      currentServerId: srcServerId,
      currentPath: state.path,
      isMove: !isCopy,
    );
    if (choice == null) return;
    if (choice.serverId == srcServerId &&
        choice.dirPath == state.path &&
        !isCopy) {
      return;
    }
    final names = targets.map((e) => e.name).toList(growable: false);
    final queued = await ref
        .read(browserProvider.notifier)
        .transferItemsTo(
          srcServerId: srcServerId,
          srcDir: state.path,
          dstServerId: choice.serverId,
          dstDir: choice.dirPath,
          names: names,
          isMove: !isCopy,
        );
    _clearSelection();
    if (queued > 0) {
      ref.read(transferDrawerProvider.notifier).setOpen(true);
    }
    if (!context.mounted || queued < 0) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          queued > 0
              ? (strings.isZh
                    ? '已将 $queued 个任务加入传输队列 -> ${choice.serverName}'
                    : 'Queued $queued transfer(s) -> ${choice.serverName}')
              : (strings.isZh
                    ? '已${isCopy ? '复制' : '移动'} ${names.length} 项到 ${choice.serverName} · ${choice.dirPath}'
                    : '${isCopy ? 'Copied' : 'Moved'} ${names.length} item(s) to ${choice.serverName}'),
        ),
      ),
    );
  }

  Future<void> _promptCustomSpeedLimit(BuildContext context) async {
    final strings = ref.read(appStringsProvider);
    final currentMb = _speedLimitBps > 0
        ? (_speedLimitBps / (1024 * 1024)).toStringAsFixed(1)
        : '';
    final raw = await showOrbisTextDialog(
      context: context,
      strings: strings,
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

  Future<void> _openShareDialog(BuildContext context, FileEntry entry) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    await showOrbisShareDialog(
      context: context,
      ref: ref,
      serverId: serverId,
      entry: entry,
    );
  }

  Future<void> _copyStreamLink(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
  ) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    final strings = ref.read(appStringsProvider);
    final url = await ref
        .read(coreRepositoryProvider)
        .resolvePlaybackUrl(serverId: serverId, path: entry.path);
    await Clipboard.setData(ClipboardData(text: url));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          strings.isZh
              ? '已复制本机代理流地址（仅供本机播放器）：${entry.name}'
              : 'Copied local proxy stream URL: ${entry.name}',
        ),
      ),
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
    final strings = ref.read(appStringsProvider);
    final outcome = await NativeFileBridge.pickOpenFilePaths(
      title: strings.isZh ? '选择要上传的文件' : 'Select Files to Upload',
    );
    if (outcome.status == NativePickerStatus.cancelled) return;
    List<String> localPaths = outcome.paths;
    if (outcome.status == NativePickerStatus.unavailable && context.mounted) {
      final manual = await showOrbisTextDialog(
        context: context,
        strings: strings,
        title: strings.uploadFile,
        label: strings.isZh ? '本地文件路径' : 'Local file path',
      );
      if (manual == null || manual.trim().isEmpty) return;
      localPaths = <String>[manual.trim()];
    }
    if (localPaths.isEmpty) return;
    for (final raw in localPaths) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      final name = trimmed.split(RegExp(r'[/\\]')).last;
      final remotePath = currentDir == '/' ? '/$name' : '$currentDir/$name';
      await ref
          .read(transferListProvider.notifier)
          .enqueueUpload(
            serverId: serverId,
            localPath: trimmed,
            remotePath: remotePath,
          );
    }
    ref.read(transferDrawerProvider.notifier).setOpen(true);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          strings.isZh
              ? '已将 ${localPaths.length} 个文件加入上传队列'
              : 'Queued ${localPaths.length} file(s) for upload',
        ),
      ),
    );
  }

  Future<void> _promptNewFolder(BuildContext context, WidgetRef ref) async {
    final strings = ref.read(appStringsProvider);
    final name = await showOrbisTextDialog(
      context: context,
      strings: strings,
      title: strings.newFolder,
      label: strings.isZh ? '文件夹名称' : 'Folder name',
    );
    if (name == null || name.isEmpty) return;
    await ref.read(browserProvider.notifier).createFolder(name);
  }

  Future<void> _promptRename(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
  ) async {
    final strings = ref.read(appStringsProvider);
    final name = await showOrbisTextDialog(
      context: context,
      strings: strings,
      title: strings.rename,
      label: strings.isZh ? '新名称' : 'New name',
      initial: entry.name,
    );
    if (name == null || name.isEmpty || name == entry.name) return;
    await ref.read(browserProvider.notifier).rename(entry, name);
  }
}
