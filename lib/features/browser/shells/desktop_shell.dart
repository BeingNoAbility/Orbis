import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/platform/shortcut_matcher.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/local_openlist_provider.dart';
import 'package:orbis/core/providers/offline_download_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_chrome_widgets.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_context_menus.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_drag_drop.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_undo.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_viewport.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_hub_views.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_inspector_pane.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_sidebar.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_split_pane.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/widgets/breadcrumb_bar.dart';
import 'package:orbis/features/browser/widgets/orbis_dialogs.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/features/browser/widgets/orbis_share_dialog.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/features/transfers/offline_download_dialog.dart';
import 'package:orbis/features/transfers/transfers_panel.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:orbis/l10n/app_localizations.dart';

/// Wide-window 2B Modern Frosted / Fluent Mica Explorer shell:
/// - Ambient Mica gradient canvas with floating frosted-glass panels
/// - Single-pass BackdropFilter ONLY on outer panes (never inside scrolling items)
/// - Isolated multi-tab state (path, loaded pages/sort snapshot, selection,
///   back/forward history, local filter, and scroll offset per tab)
/// - Details table & Thumbnail Grid view toggle, Inspector pane, Transfer drawer
part 'desktop/desktop_shell_tabs.dart';
part 'desktop/desktop_shell_toolbar.dart';
part 'desktop/desktop_shell_content.dart';
part 'desktop/desktop_shell_actions.dart';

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
  final FocusScopeNode _primaryScopeNode = FocusScopeNode(
    debugLabel: 'desktop-primary-scope',
  );
  final FocusNode _primaryViewportFocus = FocusNode(
    debugLabel: 'desktop-primary-viewport',
  );
  final FocusScopeNode _splitScopeNode = FocusScopeNode(
    debugLabel: 'desktop-split-scope',
  );
  final ScrollController _scrollController = ScrollController();

  double _gridTileExtent = 184;

  DesktopViewMode get _viewMode => ref.read(browserGridViewProvider)
      ? DesktopViewMode.grid
      : DesktopViewMode.details;

  void _toggleViewMode() {
    ref.read(browserGridViewProvider.notifier).toggle();
  }

  final ValueNotifier<({double? size, double? modified})> _dragColWidths =
      ValueNotifier<({double? size, double? modified})>((
        size: null,
        modified: null,
      ));
  Timer? _colPersistTimer;
  final ValueNotifier<double?> _dragSplitRatio = ValueNotifier<double?>(null);
  Timer? _splitPersistTimer;
  bool _inspectorOpen = false;
  bool _splitViewOpen = false;
  bool _showHiddenFiles = false;
  bool _narrowPrimarySearchOpen = false;
  bool _restoringTabServer = false;
  bool _applyingNavEntry = false;
  int _navGeneration = 0;
  int _tabScrollRestoreGen = 0;
  ({
    int tabId,
    int gen,
    DesktopNavEntry target,
    DesktopNavEntry stackEntry,
    DesktopNavEntry origin,
    bool isBack,
  })?
  _pendingHistoryNav;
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
  void initState() {
    super.initState();
    // Hydrate initial tab from live browser state so rotating a tablet from
    // MobileShell (/Movies) into DesktopShell preserves the tab title & path.
    final initialBrowser = ref.read(browserProvider);
    final initialServerId = ref.read(activeServerIdProvider);
    _tabs[0]
      ..serverId = initialServerId
      ..path = initialBrowser.path;
    _lastPath = initialBrowser.path;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final capsOverride = ref.read(platformCapabilitiesOverrideProvider);
      final caps =
          capsOverride ??
          PlatformCapabilities.resolve(
            formFactor: AppFormFactor.desktop,
            platform: Theme.of(context).platform,
          );
      if (caps.supportsLocalOpenListSidecar) {
        unawaited(
          ref.read(localOpenListProvider.notifier).autoStartIfConfigured(),
        );
      }
    });
  }

  @override
  void dispose() {
    _colPersistTimer?.cancel();
    _dragColWidths.dispose();
    _splitPersistTimer?.cancel();
    _dragSplitRatio.dispose();
    _search.dispose();
    _searchFocus.dispose();
    _shellFocus.dispose();
    _primaryScopeNode.dispose();
    _primaryViewportFocus.dispose();
    _splitScopeNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _setSplitViewOpen(bool open) {
    if (_splitViewOpen == open) return;
    setState(() {
      _splitViewOpen = open;
      if (open) {
        _inspectorOpen = false;
      }
    });
    if (!open) {
      ref.read(secondaryPaneServerIdProvider.notifier).select(null);
    }
  }

  void _updateState(VoidCallback fn) => setState(fn);

  bool _isAnyTextFieldFocused() {
    if (_searchFocus.hasFocus) return true;
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<BrowserState>(browserProvider, (prev, next) {
      _syncSelectionForState(next);
      _syncActiveTab(next);
      _syncNavHistory(next);
      if (prev?.isSearching == true && !next.isSearching && !next.isLoading) {
        _clearFilterState(reloadIfSearching: false);
      }
      if (next.requiresPassword && prev?.requiresPassword != true) {
        final targetPath = next.effectiveErrorPath;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            unawaited(
              BrowserEntryActions.promptFolderPassword(
                context,
                ref,
                path: targetPath,
                paneId: BrowserPaneId.primary,
              ),
            );
          }
        });
      }
      if (next.requires2fa && prev?.requires2fa != true) {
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
                ),
              );
            }
          });
        }
      }
    });
    // When the active site changes (adding/deleting/switching a site), always
    // clear stale search filters, selection, and snapshot unless we are
    // restoring a saved tab's own server context.
    ref.listen<String?>(activeServerIdProvider, (prev, next) {
      if (prev == next || _restoringTabServer) return;
      _navGeneration += 1;
      _pendingHistoryNav = null;
      final defaultPath = next == null
          ? '/'
          : defaultRootPathForServer(
              serverId: next,
              localRoots: ref.read(localRootsProvider),
              isAndroid: ref.read(isAndroidHostProvider),
            );
      setState(() {
        _activeTab.serverId = next;
        _activeTab.path = defaultPath;
        _activeTab.snapshot = null;
        _activeTab.selectedPaths.clear();
        _activeTab.selectionAnchorPath = null;
        _activeTab.focusedIndex = null;
        _activeTab.localFilter = '';
        _activeTab.searchText = '';
        _lastPath = defaultPath;
        _search.clear();
      });
    });
    // Invalidate cached snapshots in non-active tabs and prune/rewrite tab
    // navigation history whenever any file action, Undo, Redo, or Delete
    // mutates, removes, or relocates directories on their site.
    ref.listen<DesktopFileUndoState>(desktopFileUndoProvider, (prev, next) {
      if (prev?.lastMutationEpoch == next.lastMutationEpoch) return;
      final sid = next.lastMutationServerId;
      if (sid != null &&
          (next.lastMutationDirs.isNotEmpty ||
              next.lastRemovedDirs.isNotEmpty ||
              next.lastRelocatedDirs.isNotEmpty)) {
        _syncTabsForDirectoryMutations(
          sid,
          affectedDirs: next.lastMutationDirs,
          removedDirs: next.lastRemovedDirs,
          relocatedDirs: next.lastRelocatedDirs,
        );
      }
    });
    final drawerOpen = ref.watch(transferDrawerProvider);
    final state = ref.watch(browserProvider);
    final perms = ref.watch(activeDirectoryPermissionsProvider);
    if (_activeTab.trackedNavEntry == null) {
      _syncNavHistory(state);
    }
    final inFiles = _section == DesktopContentSection.files;
    final visibleEntries = inFiles
        ? _visibleEntries(state)
        : const <FileEntry>[];
    final selected = inFiles ? _selectedEntries(state) : const <FileEntry>[];
    final inspectedEntry = inFiles
        ? (selected.length == 1
              ? selected.first
              : (selected.isEmpty && visibleEntries.isNotEmpty
                    ? visibleEntries.first
                    : null))
        : null;

    final customShortcuts = ref.watch(
      appSettingsProvider.select((s) => s.shortcuts),
    );
    SingleActivator bind(String id, SingleActivator fallback) =>
        ShortcutMatcher.parseActivator(customShortcuts[id]) ?? fallback;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        bind(
          'newTab',
          const SingleActivator(LogicalKeyboardKey.keyT, control: true),
        ): () {
          if (!_isAnyTextFieldFocused()) _openNewTab();
        },
        const SingleActivator(LogicalKeyboardKey.keyT, meta: true): () {
          if (!_isAnyTextFieldFocused()) _openNewTab();
        },
        bind(
          'closeTab',
          const SingleActivator(LogicalKeyboardKey.keyW, control: true),
        ): () {
          if (!_isAnyTextFieldFocused() && _tabs.length > 1) {
            _closeTab(_activeTabIndex);
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyW, meta: true): () {
          if (!_isAnyTextFieldFocused() && _tabs.length > 1) {
            _closeTab(_activeTabIndex);
          }
        },
      },
      child: Focus(
        focusNode: _shellFocus,
        autofocus: true,
        skipTraversal: true,
        onKeyEvent: (node, event) => _handleKeyEvent(context, event, state),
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
                final splitServerId =
                    ref.watch(secondaryPaneServerIdProvider) ?? kLocalServerId;
                final splitPath = ref.watch(
                  directoryPaneProvider(BrowserPaneId.secondary)
                      .select((s) => s.path),
                );
                final secondaryPerms = showSplit
                    ? (ref
                              .watch(
                                pathPermissionsProvider((
                                  serverId: splitServerId,
                                  path: splitPath,
                                )),
                              )
                              .value ??
                          loadingReadOnlyPermissions)
                    : loadingReadOnlyPermissions;
                final canCopyToSplit =
                    showSplit &&
                    activeServerId != null &&
                    canAcceptTransferInto(
                      srcServerId: activeServerId,
                      dstServerId: splitServerId,
                      isMove: false,
                      dstPerms: secondaryPerms,
                    );
                final canMoveToSplit =
                    showSplit &&
                    activeServerId != null &&
                    perms.canMove &&
                    canAcceptTransferInto(
                      srcServerId: activeServerId,
                      dstServerId: splitServerId,
                      isMove: true,
                      dstPerms: secondaryPerms,
                    );
                final showTransfers =
                    drawerOpen && (!showSplit || constraints.maxWidth >= 1560);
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
                final strings = ref.watch(appLocalizationsProvider);
                final statusCustomSummary = switch (_section) {
                  DesktopContentSection.files => null,
                  DesktopContentSection.hub => strings.cloudSitesLocalLocations(
                    serversList.length,
                    localRootsList.length,
                  ),
                  DesktopContentSection.favorites => strings.favorites(
                    libraryState.favorites.length,
                  ),
                  DesktopContentSection.history => strings.recentItems(
                    libraryState.history.length,
                  ),
                };
                return Padding(
                  padding: const EdgeInsets.all(AppTheme.gutter),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 238,
                        child: AppTheme.frostedPanel(
                          context,
                          enableBlur: false,
                          child: DesktopSiteSidebar(
                            section: _section,
                            transfersOpen: drawerOpen,
                            onSelectSection: _openSection,
                            onOpenLocation: _openLocation,
                            onMiddleClickLocation: (sid, path) =>
                                _openFolderInNewTab(serverId: sid, path: path),
                            onDropToLocation:
                                (payload, dstSid, dstDir, isMove) =>
                                    _handleDropIntoSidebar(
                                      context,
                                      payload,
                                      dstServerId: dstSid,
                                      dstDir: dstDir,
                                      isMove: isMove,
                                    ),
                            onToggleTransfers: _toggleTransferDrawer,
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
                        child: LayoutBuilder(
                          builder: (context, paneConstraints) {
                            final persistedSplitRatio = ref.watch(
                              appSettingsProvider.select(
                                (s) => s.desktopSplitRatio,
                              ),
                            );
                            final primaryPane = FocusScope(
                              node: _primaryScopeNode,
                              child: Listener(
                                behavior: HitTestBehavior.translucent,
                                onPointerDown: (event) {
                                  if (_splitScopeNode.hasFocus) {
                                    _primaryViewportFocus.requestFocus();
                                  }
                                  if (event.buttons == kBackMouseButton) {
                                    _navigateBack();
                                  } else if (event.buttons ==
                                      kForwardMouseButton) {
                                    _navigateForward();
                                  }
                                },
                                child: AppTheme.frostedPanel(
                                  context,
                                  elevated: true,
                                  enableBlur: false,
                                  child: Column(
                                    children: [
                                      DesktopTabStrip(
                                        tabs: _tabs,
                                        activeTabIndex: _activeTabIndex,
                                        onSwitchTab: _switchTab,
                                        onCloseTab: _closeTab,
                                        onNewTab: _openNewTab,
                                        splitViewOpen:
                                            inFiles && _splitViewOpen,
                                        onToggleSplitView: inFiles
                                            ? () {
                                                final next = !_splitViewOpen;
                                                _setSplitViewOpen(next);
                                                if (next &&
                                                    MediaQuery.sizeOf(context)
                                                            .width <
                                                        1560) {
                                                  ref
                                                      .read(
                                                        transferDrawerProvider
                                                            .notifier,
                                                      )
                                                      .setOpen(false);
                                                }
                                              }
                                            : null,
                                      ),
                                      const Divider(height: 1),
                                      _toolbar(context),
                                      const Divider(height: 1),
                                      if (inFiles && state.errorMessage != null)
                                        BrowserErrorBanner(
                                          paneId: BrowserPaneId.primary,
                                          error: state.error,
                                          rawError: state.errorMessage!,
                                          requiresPassword:
                                              state.requiresPassword,
                                          requires2fa: state.requires2fa,
                                          currentPath: state.path,
                                          failedTargetPath:
                                              state.pendingTargetPath,
                                        ),
                                      Expanded(child: _content(context)),
                                      if (_section ==
                                              DesktopContentSection.files &&
                                          _selectedPaths.isNotEmpty) ...[
                                        const Divider(height: 1),
                                        DesktopSelectionBar(
                                          selected: selected,
                                          canRename: perms.canRename,
                                          canMove: perms.canMove,
                                          canDelete: perms.canDelete,
                                          onCopy: () =>
                                              _stageEntriesToClipboard(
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
                                              canCopyToSplit &&
                                                  selected.isNotEmpty
                                              ? () => unawaited(
                                                  _transferToSplitPane(
                                                    context,
                                                    selected,
                                                    isMove: false,
                                                  ),
                                                )
                                              : null,
                                          onMoveToSplit:
                                              canMoveToSplit &&
                                                  selected.isNotEmpty
                                              ? () => unawaited(
                                                  _transferToSplitPane(
                                                    context,
                                                    selected,
                                                    isMove: true,
                                                  ),
                                                )
                                              : null,
                                          onDownload: () => unawaited(
                                            _batchDownload(
                                              context,
                                              ref,
                                              selected,
                                            ),
                                          ),
                                          onRename: (entry) => _promptRename(
                                            context,
                                            ref,
                                            entry,
                                          ),
                                          onDelete: () => unawaited(
                                            _confirmAndDelete(
                                              context,
                                              selected,
                                            ),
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
                                        onOpenTransfers: () {
                                          ref
                                              .read(
                                                transferDrawerProvider.notifier,
                                              )
                                              .setOpen(true);
                                          if (MediaQuery.sizeOf(context).width <
                                                  1560 &&
                                              _splitViewOpen) {
                                            _setSplitViewOpen(false);
                                          }
                                        },
                                        onSelectSpeedLimit: (bps) async {
                                          if (bps < 0) {
                                            await _promptCustomSpeedLimit(
                                              context,
                                            );
                                            return;
                                          }
                                          setState(() => _speedLimitBps = bps);
                                          await ref
                                              .read(
                                                transferListProvider.notifier,
                                              )
                                              .setSpeedLimit(bps);
                                        },
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                            return ValueListenableBuilder<double?>(
                              valueListenable: _dragSplitRatio,
                              builder: (context, dragRatio, _) {
                                const handleW = AppTheme.gutter;
                                final splitTotalWidth = math.max(
                                  0.0,
                                  paneConstraints.maxWidth - handleW,
                                );
                                final effectiveMin = math.min(
                                  280.0,
                                  splitTotalWidth / 2,
                                );
                                final ratio = (dragRatio ?? persistedSplitRatio)
                                    .clamp(0.25, 0.75);
                                final renderedPrimaryW = showSplit
                                    ? (splitTotalWidth * ratio).clamp(
                                        effectiveMin,
                                        splitTotalWidth - effectiveMin,
                                      )
                                    : paneConstraints.maxWidth;
                                final renderedSecondaryW = showSplit
                                    ? math.max(
                                        0.0,
                                        splitTotalWidth - renderedPrimaryW,
                                      )
                                    : 0.0;
                                return Row(
                                  children: [
                                    SizedBox(
                                      width: renderedPrimaryW,
                                      child: primaryPane,
                                    ),
                                    if (showSplit) ...[
                                      DesktopSplitResizeHandle(
                                        width: handleW,
                                        tooltip: strings.dragToResizeSplitPanes,
                                        onDragDelta: (dx) => _resizeSplitRatio(
                                          dx: dx,
                                          splitTotalWidth: splitTotalWidth,
                                          effectiveMin: effectiveMin,
                                        ),
                                        onReset: _resetSplitRatio,
                                      ),
                                      SizedBox(
                                        width: renderedSecondaryW,
                                        child: AppTheme.frostedPanel(
                                          context,
                                          elevated: true,
                                          enableBlur: false,
                                          child: DesktopSecondaryPane(
                                            primaryServerId: ref.watch(
                                              activeServerIdProvider,
                                            ),
                                            primaryPath: state.path,
                                            showHiddenFiles: _showHiddenFiles,
                                            focusScopeNode: _splitScopeNode,
                                            onOpenFolderInNewTab: (sid, path) =>
                                                _openFolderInNewTab(
                                                  serverId: sid,
                                                  path: path,
                                                ),
                                            onOpenEntry: (sid, entry) {
                                              if (!entry.isDir) {
                                                ScaffoldMessenger.maybeOf(
                                                  context,
                                                )?.hideCurrentSnackBar();
                                              }
                                              if (sid ==
                                                  ref.read(
                                                    activeServerIdProvider,
                                                  )) {
                                                widget.onOpenEntry(entry);
                                              } else if (GoRouter.maybeOf(
                                                    context,
                                                  ) !=
                                                  null) {
                                                BrowserEntryActions.openEntry(
                                                  context,
                                                  ref,
                                                  entry,
                                                  serverIdOverride: sid,
                                                );
                                              } else {
                                                widget.onOpenEntry(entry);
                                              }
                                            },
                                            onLocationChanged: (_, _) {},
                                            onTransferToPrimary:
                                                ({
                                                  required String srcServerId,
                                                  required String srcDir,
                                                  required List<String> names,
                                                  required bool isMove,
                                                }) => _transferEntriesToPrimary(
                                                  context,
                                                  srcServerId: srcServerId,
                                                  entriesByDir:
                                                      <String, List<String>>{
                                                        srcDir: names,
                                                      },
                                                  isMove: isMove,
                                                ),
                                            onTransferGroupsToPrimary:
                                                ({
                                                  required String srcServerId,
                                                  required Map<
                                                    String,
                                                    List<String>
                                                  >
                                                  entriesByDir,
                                                  required bool isMove,
                                                }) => _transferEntriesToPrimary(
                                                  context,
                                                  srcServerId: srcServerId,
                                                  entriesByDir: entriesByDir,
                                                  isMove: isMove,
                                                ),
                                            onClose: () =>
                                                _setSplitViewOpen(false),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                );
                              },
                            );
                          },
                        ),
                      ),
                      if (showInspector) ...[
                        const SizedBox(width: AppTheme.gutter),
                        SizedBox(
                          width: 284,
                          child: AppTheme.frostedPanel(
                            context,
                            enableBlur: false,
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
                                      ref.watch(isLocalStorageActiveProvider)
                                  ? null
                                  : () => _enqueueDownload(
                                      context,
                                      ref,
                                      inspectedEntry,
                                    ),
                              onShare:
                                  inspectedEntry == null || inspectedEntry.isDir
                                  ? null
                                  : () => unawaited(
                                      _openShareDialog(context, inspectedEntry),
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
                              onBatchDownload:
                                  ref.watch(isLocalStorageActiveProvider)
                                  ? null
                                  : () => unawaited(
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
                            enableBlur: false,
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
    );
  }
}
