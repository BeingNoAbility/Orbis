import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/platform/shortcut_matcher.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/local_openlist_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_chrome_widgets.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_undo.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_viewport.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_pane_action_coordinator.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_pane_menu_dispatcher.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_shell_content.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_shell_panels.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_shell_toolbar.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_controller.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/widgets/orbis_dialogs.dart';
import 'package:orbis/features/transfers/transfers_panel.dart';
import 'package:orbis/src/rust/models.dart';

/// Wide-window Modern Frosted / Fluent Mica Explorer shell with multi-tab
/// state, split view, inspector pane, and transfer drawer.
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

  final ValueNotifier<({double? size, double? modified})> _dragColWidths =
      ValueNotifier<({double? size, double? modified})>((
        size: null,
        modified: null,
      ));
  final ValueNotifier<double?> _dragSplitRatio = ValueNotifier<double?>(null);
  final ValueNotifier<int> _secondaryClearSelectionTrigger = ValueNotifier<int>(
    0,
  );

  late final DesktopTabController _tabController = DesktopTabController(
    onStateChanged: () {
      if (mounted) setState(() {});
    },
  );

  Timer? _colPersistTimer;
  Timer? _splitPersistTimer;
  double _gridTileExtent = 184;
  bool _inspectorOpen = false;
  bool _splitViewOpen = false;
  bool _showHiddenFiles = false;
  bool _narrowPrimarySearchOpen = false;
  DateTime? _lastEntryMenuAt;
  int _speedLimitBps = 0;

  DesktopViewMode get _viewMode => ref.read(browserGridViewProvider)
      ? DesktopViewMode.grid
      : DesktopViewMode.details;

  void _toggleViewMode() => ref.read(browserGridViewProvider.notifier).toggle();

  bool _isMounted() => mounted;

  @override
  void initState() {
    super.initState();
    _tabController.initFromBrowser(ref);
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
    _secondaryClearSelectionTrigger.dispose();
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
      if (open) _inspectorOpen = false;
    });
    if (!open) {
      ref.read(secondaryPaneServerIdProvider.notifier).select(null);
    }
  }

  void _toggleInspector(BuildContext context) {
    final next = !_inspectorOpen;
    setState(() => _inspectorOpen = next);
    if (next && _splitViewOpen) _setSplitViewOpen(false);
    if (next && MediaQuery.sizeOf(context).width < 1480) {
      ref.read(transferDrawerProvider.notifier).setOpen(false);
    }
  }

  void _toggleTransferDrawer() {
    final opening = !ref.read(transferDrawerProvider);
    ref.read(transferDrawerProvider.notifier).setOpen(opening);
    if (opening) {
      final width = MediaQuery.sizeOf(context).width;
      if (width < 1480 && _inspectorOpen) {
        setState(() => _inspectorOpen = false);
      }
      if (width < 1560 && _splitViewOpen) _setSplitViewOpen(false);
    }
  }

  bool _isAnyTextFieldFocused() {
    if (_searchFocus.hasFocus) return true;
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  void _clearFilterState({bool reloadIfSearching = true}) {
    final activeTab = _tabController.activeTab;
    if (_search.text.isNotEmpty || activeTab.localFilter.isNotEmpty) {
      _search.clear();
      if (mounted) {
        setState(() {
          activeTab.localFilter = '';
          activeTab.searchText = '';
        });
      } else {
        activeTab.localFilter = '';
        activeTab.searchText = '';
      }
    }
    if (reloadIfSearching && ref.read(browserProvider).isSearching) {
      unawaited(ref.read(browserProvider.notifier).clearSearch());
    }
  }

  void _resizeDesktopColumns({double? sizeDelta, double? modifiedDelta}) {
    final settings = ref.read(appSettingsProvider);
    final current = _dragColWidths.value;
    var sizeW = current.size ?? settings.desktopSizeColWidth;
    var modW = current.modified ?? settings.desktopModifiedColWidth;
    if (sizeDelta != null) {
      sizeW = (sizeW - sizeDelta).clamp(72.0, 220.0);
    }
    if (modifiedDelta != null) {
      modW = (modW - modifiedDelta).clamp(116.0, 280.0);
    }
    _dragColWidths.value = (size: sizeW, modified: modW);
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
    _dragColWidths.value = (size: 108, modified: 172);
    ref
        .read(appSettingsProvider.notifier)
        .setDesktopColumnWidths(sizeWidth: 108, modifiedWidth: 172);
  }

  void _resizeSplitRatio({
    required double dx,
    required double splitTotalWidth,
    required double effectiveMin,
  }) {
    if (splitTotalWidth <= 0) return;
    final maxPrimaryW = splitTotalWidth - effectiveMin;
    if (maxPrimaryW <= effectiveMin) return;
    final currentRatio =
        (_dragSplitRatio.value ??
                ref.read(appSettingsProvider).desktopSplitRatio)
            .clamp(0.25, 0.75);
    final currentPrimaryW = (splitTotalWidth * currentRatio).clamp(
      effectiveMin,
      maxPrimaryW,
    );
    final nextPrimaryW = (currentPrimaryW + dx).clamp(
      effectiveMin,
      maxPrimaryW,
    );
    final nextRatio = (nextPrimaryW / splitTotalWidth).clamp(0.25, 0.75);
    _dragSplitRatio.value = nextRatio;
    _splitPersistTimer?.cancel();
    _splitPersistTimer = Timer(const Duration(milliseconds: 220), () {
      if (!mounted) return;
      ref.read(appSettingsProvider.notifier).setDesktopSplitRatio(nextRatio);
      _dragSplitRatio.value = null;
    });
  }

  void _resetSplitRatio() {
    _splitPersistTimer?.cancel();
    _dragSplitRatio.value = null;
    ref.read(appSettingsProvider.notifier).setDesktopSplitRatio(0.5);
  }

  void _open(FileEntry entry) {
    BrowserEntryActions.openEntry(
      context,
      ref,
      entry,
      onOpenEntry: widget.onOpenEntry,
      onEnteredDir: () {
        if (!mounted) return;
        _clearFilterState(reloadIfSearching: false);
        _tabController.clearSelection();
      },
    );
  }

  Future<void> _promptCustomSpeedLimit(BuildContext context) async {
    final strings = ref.read(appLocalizationsProvider);
    final currentMb = _speedLimitBps > 0
        ? (_speedLimitBps / (1024 * 1024)).toStringAsFixed(1)
        : '';
    final raw = await showOrbisTextDialog(
      context: context,
      strings: strings,
      title: strings.customTransferSpeedLimit,
      label: strings.limitInMbS0,
      initial: currentMb,
    );
    if (raw == null || !mounted) return;
    final parsed = double.tryParse(raw.trim());
    if (parsed == null || parsed < 0) return;
    final bps = parsed <= 0 ? 0 : (parsed * 1024 * 1024).round();
    setState(() => _speedLimitBps = bps);
    await ref.read(transferListProvider.notifier).setSpeedLimit(bps);
  }

  Future<void> _transferToSplitPane(
    BuildContext context,
    List<FileEntry> targets, {
    required bool isMove,
  }) async {
    final srcSid = ref.read(activeServerIdProvider);
    final splitServerId = ref.read(secondaryPaneServerIdProvider);
    final splitPath = ref
        .read(directoryPaneProvider(BrowserPaneId.secondary))
        .path;
    if (srcSid == null || splitServerId == null || targets.isEmpty) return;
    final grouped = BrowserEntryActions.groupEntriesByParentDir(
      targets,
      fallbackDir: ref.read(browserProvider).path,
    );
    await DesktopPaneActionCoordinator.transferBetweenPanes(
      context,
      ref,
      srcServerId: srcSid,
      entriesByDir: grouped,
      dstServerId: splitServerId,
      dstDir: splitPath,
      isMove: isMove,
      targetIsRightPane: true,
      onCompleted: _tabController.clearSelection,
    );
  }

  void _registerListeners(BuildContext context) {
    ref.listen<BrowserState>(browserProvider, (prev, next) {
      final isLocal = ref.read(isLocalStorageActiveProvider);
      _tabController.syncSelectionForState(
        next,
        isLocal: isLocal,
        showHiddenFiles: _showHiddenFiles,
      );
      _tabController.syncActiveTab(ref, next);
      _tabController.syncNavHistory(
        ref,
        next,
        onClearFilter: () => _clearFilterState(reloadIfSearching: false),
      );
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
    ref.listen<String?>(activeServerIdProvider, (prev, next) {
      if (prev == next) return;
      _tabController.handleActiveServerChanged(
        ref,
        next,
        searchController: _search,
      );
    });
    ref.listen<DesktopFileUndoState>(desktopFileUndoProvider, (prev, next) {
      if (prev?.lastMutationEpoch == next.lastMutationEpoch) return;
      final sid = next.lastMutationServerId;
      if (sid != null &&
          (next.lastMutationDirs.isNotEmpty ||
              next.lastRemovedDirs.isNotEmpty ||
              next.lastRelocatedDirs.isNotEmpty)) {
        _tabController.syncTabsForDirectoryMutations(
          ref,
          sid,
          affectedDirs: next.lastMutationDirs,
          removedDirs: next.lastRemovedDirs,
          relocatedDirs: next.lastRelocatedDirs,
          isMounted: _isMounted,
        );
      }
    });
    ref.listen<AsyncValue<DirUpdatedEvent>>(dirUpdatesStreamProvider, (
      _,
      next,
    ) {
      final event = next.value;
      if (event != null) _tabController.handleDirUpdated(event);
    });
    ref.listen<AsyncValue<List<ServerConfig>>>(serverListProvider, (
      prev,
      next,
    ) {
      final list = next.value;
      if (list != null) {
        _tabController.handleServerListChanged(
          ref,
          list,
          previousServers: prev?.value,
          searchController: _search,
          isMounted: _isMounted,
        );
      }
    });
    ref.listen<Map<String, int>>(serverSessionEpochProvider, (prev, next) {
      for (final entry in next.entries) {
        if ((prev?[entry.key] ?? 0) != entry.value) {
          _tabController.invalidateSnapshotsForServer(entry.key);
        }
      }
    });
    ref.listen<bool>(localOpenListProvider.select((s) => s.isRunning), (
      prev,
      running,
    ) {
      if (prev == true && !running) {
        _tabController.invalidateSnapshotsForServer(kLocalOpenListServerId);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    _registerListeners(context);
    final drawerOpen = ref.watch(transferDrawerProvider);
    final state = ref.watch(browserProvider);
    final perms = ref.watch(activeDirectoryPermissionsProvider);
    final isLocal = ref.watch(isLocalStorageActiveProvider);
    if (_tabController.activeTab.trackedNavEntry == null) {
      _tabController.syncNavHistory(
        ref,
        state,
        onClearFilter: () => _clearFilterState(reloadIfSearching: false),
      );
    }
    final inFiles = _tabController.section == DesktopContentSection.files;
    final visibleEntries = inFiles
        ? DesktopPaneActionCoordinator.filterVisibleEntries(
            state: state,
            isLocal: isLocal,
            showHiddenFiles: _showHiddenFiles,
            localFilter: _tabController.activeTab.localFilter,
          )
        : const <FileEntry>[];
    final selected = inFiles
        ? _tabController.selectedEntries(
            state,
            isLocal: isLocal,
            showHiddenFiles: _showHiddenFiles,
          )
        : const <FileEntry>[];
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

    void openNewTab() {
      if (!_isAnyTextFieldFocused()) {
        _tabController.openNewTab(
          ref,
          searchController: _search,
          scrollController: _scrollController,
        );
      }
    }

    void closeCurrentTab() {
      if (!_isAnyTextFieldFocused() && _tabController.tabs.length > 1) {
        _tabController.closeTab(
          ref,
          _tabController.activeTabIndex,
          searchController: _search,
          scrollController: _scrollController,
          isMounted: _isMounted,
        );
      }
    }

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        bind(
          'newTab',
          const SingleActivator(LogicalKeyboardKey.keyT, control: true),
        ): openNewTab,
        const SingleActivator(LogicalKeyboardKey.keyT, meta: true): openNewTab,
        bind(
          'closeTab',
          const SingleActivator(LogicalKeyboardKey.keyW, control: true),
        ): closeCurrentTab,
        const SingleActivator(LogicalKeyboardKey.keyW, meta: true):
            closeCurrentTab,
      },
      child: Focus(
        focusNode: _shellFocus,
        autofocus: true,
        skipTraversal: true,
        onKeyEvent: (node, event) =>
            _dispatchKeyEvent(context, event, state, selected),
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: AppTheme.micaBackdrop(
            context,
            child: LayoutBuilder(
              builder: (context, constraints) => _buildWorkspaceLayout(
                context,
                constraints: constraints,
                state: state,
                perms: perms,
                inFiles: inFiles,
                drawerOpen: drawerOpen,
                selected: selected,
                inspectedEntry: inspectedEntry,
              ),
            ),
          ),
        ),
      ),
    );
  }

  bool _isSplitVisible(BuildContext context) =>
      _tabController.section == DesktopContentSection.files &&
      _splitViewOpen &&
      MediaQuery.sizeOf(context).width >= 960;

  KeyEventResult _dispatchKeyEvent(
    BuildContext context,
    KeyEvent event,
    BrowserState state,
    List<FileEntry> selected,
  ) {
    return handleDesktopShellKeyEvent(
      context,
      event,
      DesktopShellKeyContext(
        ref: ref,
        state: state,
        section: _tabController.section,
        searchController: _search,
        searchFocus: _searchFocus,
        shellFocus: _shellFocus,
        primaryScopeNode: _primaryScopeNode,
        primaryViewportFocus: _primaryViewportFocus,
        splitScopeNode: _splitScopeNode,
        splitViewOpen: _splitViewOpen,
        splitVisible: _isSplitVisible(context),
        narrowPrimarySearchOpen: _narrowPrimarySearchOpen,
        activeLocalFilter: _tabController.activeTab.localFilter,
        selectedPaths: _tabController.selectedPaths,
        selectedEntries: selected,
        onClearFilter: _clearFilterState,
        onCloseNarrowSearch: () =>
            setState(() => _narrowPrimarySearchOpen = false),
        onOpenNarrowSearch: () {
          if (!_narrowPrimarySearchOpen) {
            setState(() => _narrowPrimarySearchOpen = true);
          }
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _searchFocus.requestFocus();
          });
        },
        onToggleTransfers: _toggleTransferDrawer,
        onSetSplitViewOpen: _setSplitViewOpen,
        onToggleInspector: () => _toggleInspector(context),
        onToggleViewMode: _toggleViewMode,
        onNavigateBack: () => _tabController.navigateBack(
          ref,
          onClearFilter: _clearFilterState,
          isMounted: _isMounted,
        ),
        onNavigateForward: () => _tabController.navigateForward(
          ref,
          onClearFilter: _clearFilterState,
          isMounted: _isMounted,
        ),
        onOpenHub: () => _tabController.openSection(
          ref,
          DesktopContentSection.hub,
          onClearFilter: _clearFilterState,
          isMounted: _isMounted,
        ),
        onClearSelection: _tabController.clearSelection,
        onSelectAll: () => _tabController.selectAll(
          state,
          isLocal: ref.read(isLocalStorageActiveProvider),
          showHiddenFiles: _showHiddenFiles,
        ),
        onPasteClipboard: () => unawaited(
          DesktopPaneActionCoordinator.pasteRemoteClipboard(
            context,
            ref,
            paneId: BrowserPaneId.primary,
          ),
        ),
        onOpenEntry: _open,
      ),
    );
  }

  Widget _buildWorkspaceLayout(
    BuildContext context, {
    required BoxConstraints constraints,
    required BrowserState state,
    required AccountPermissions perms,
    required bool inFiles,
    required bool drawerOpen,
    required List<FileEntry> selected,
    required FileEntry? inspectedEntry,
  }) {
    final canShowBothSidePanes = constraints.maxWidth >= 1480;
    final mountSplit = _splitViewOpen && constraints.maxWidth >= 960;
    final showSplit = inFiles && mountSplit;
    final activeServerId = ref.watch(activeServerIdProvider);
    final splitServerId =
        ref.watch(secondaryPaneServerIdProvider) ?? kLocalServerId;
    final splitPath = ref.watch(
      directoryPaneProvider(BrowserPaneId.secondary).select((s) => s.path),
    );
    final (
      canCopy: canCopyToSplit,
      canMove: canMoveToSplit,
    ) = resolveCrossPaneTransferCapabilities(
      ref,
      srcServerId: activeServerId,
      srcPerms: perms,
      dstServerId: splitServerId,
      dstPath: splitPath,
      splitOpen: showSplit,
      watch: true,
    );
    final showTransfers =
        drawerOpen && (!showSplit || constraints.maxWidth >= 1560);
    final showInspector =
        inFiles &&
        _inspectorOpen &&
        !showSplit &&
        (canShowBothSidePanes || !showTransfers);
    final serversList =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];
    final localRootsList = ref.watch(localRootsProvider);
    final libraryState = ref.watch(libraryProvider);
    final strings = ref.watch(appLocalizationsProvider);
    final statusCustomSummary = switch (_tabController.section) {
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
          DesktopSidebarPanelHost(
            activeServerId: activeServerId,
            drawerOpen: drawerOpen,
            libraryState: libraryState,
            tabController: _tabController,
            searchController: _search,
            scrollController: _scrollController,
            onClearFilter: _clearFilterState,
            onClearSecondarySelection: () =>
                _secondaryClearSelectionTrigger.value += 1,
            onToggleTransfers: _toggleTransferDrawer,
            isMounted: _isMounted,
          ),
          const SizedBox(width: AppTheme.gutter),
          Expanded(
            child: LayoutBuilder(
              builder: (context, paneConstraints) => DesktopCenterSplitHost(
                paneConstraints: paneConstraints,
                strings: strings,
                state: state,
                inFiles: inFiles,
                mountSplit: mountSplit,
                showSplit: showSplit,
                showHiddenFiles: _showHiddenFiles,
                dragSplitRatio: _dragSplitRatio,
                splitScopeNode: _splitScopeNode,
                clearSecondarySelectionTrigger: _secondaryClearSelectionTrigger,
                primaryPane: _buildPrimaryPane(
                  context,
                  state: state,
                  perms: perms,
                  inFiles: inFiles,
                  canCopyToSplit: canCopyToSplit,
                  canMoveToSplit: canMoveToSplit,
                  selected: selected,
                  statusCustomSummary: statusCustomSummary,
                ),
                onResizeSplitRatio: _resizeSplitRatio,
                onResetSplitRatio: _resetSplitRatio,
                onOpenFolderInNewTab: (sid, path) =>
                    _tabController.openFolderInNewTab(
                      ref,
                      serverId: sid,
                      path: path,
                      searchController: _search,
                      scrollController: _scrollController,
                    ),
                onOpenPrimaryEntry: widget.onOpenEntry,
                onCloseSplit: () => _setSplitViewOpen(false),
              ),
            ),
          ),
          if (showInspector) ...[
            const SizedBox(width: AppTheme.gutter),
            DesktopInspectorPanelHost(
              inspectedEntry: inspectedEntry,
              selected: selected,
              perms: perms,
              activeServerId: activeServerId,
              libraryState: libraryState,
              state: state,
              onClose: () => setState(() => _inspectorOpen = false),
              onOpen: _open,
              onClearSelection: _tabController.clearSelection,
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
  }

  Widget _buildPrimaryPane(
    BuildContext context, {
    required BrowserState state,
    required AccountPermissions perms,
    required bool inFiles,
    required bool canCopyToSplit,
    required bool canMoveToSplit,
    required List<FileEntry> selected,
    required String? statusCustomSummary,
  }) {
    final activeTab = _tabController.activeTab;
    return FocusScope(
      node: _primaryScopeNode,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (event) {
          if (_splitScopeNode.hasFocus) _primaryViewportFocus.requestFocus();
          if (event.buttons == kBackMouseButton) {
            _tabController.navigateBack(
              ref,
              onClearFilter: _clearFilterState,
              isMounted: _isMounted,
            );
          } else if (event.buttons == kForwardMouseButton) {
            _tabController.navigateForward(
              ref,
              onClearFilter: _clearFilterState,
              isMounted: _isMounted,
            );
          }
        },
        child: AppTheme.frostedPanel(
          context,
          elevated: true,
          enableBlur: false,
          child: Column(
            children: [
              DesktopTabStrip(
                tabs: _tabController.tabs,
                activeTabIndex: _tabController.activeTabIndex,
                onSwitchTab: (index) => _tabController.switchTab(
                  ref,
                  index,
                  searchController: _search,
                  scrollController: _scrollController,
                  isMounted: _isMounted,
                ),
                onCloseTab: (index) => _tabController.closeTab(
                  ref,
                  index,
                  searchController: _search,
                  scrollController: _scrollController,
                  isMounted: _isMounted,
                ),
                onNewTab: () => _tabController.openNewTab(
                  ref,
                  searchController: _search,
                  scrollController: _scrollController,
                ),
                splitViewOpen: inFiles && _splitViewOpen,
                onToggleSplitView: inFiles
                    ? () {
                        final next = !_splitViewOpen;
                        _setSplitViewOpen(next);
                        if (next && MediaQuery.sizeOf(context).width < 1560) {
                          ref
                              .read(transferDrawerProvider.notifier)
                              .setOpen(false);
                        }
                      }
                    : null,
              ),
              const Divider(height: 1),
              _buildPrimaryToolbar(context, state, activeTab),
              const Divider(height: 1),
              if (inFiles && state.errorMessage != null)
                BrowserErrorBanner(
                  paneId: BrowserPaneId.primary,
                  error: state.error,
                  rawError: state.errorMessage!,
                  requiresPassword: state.requiresPassword,
                  requires2fa: state.requires2fa,
                  currentPath: state.path,
                  failedTargetPath: state.pendingTargetPath,
                ),
              Expanded(child: _buildPrimaryContent(context, activeTab)),
              if (inFiles && selected.isNotEmpty) ...[
                const Divider(height: 1),
                DesktopPrimarySelectionBar(
                  selected: selected,
                  state: state,
                  perms: perms,
                  canCopyToSplit: canCopyToSplit,
                  canMoveToSplit: canMoveToSplit,
                  onTransferToSplit: (targets, {required bool isMove}) =>
                      _transferToSplitPane(context, targets, isMove: isMove),
                  onClearSelection: _tabController.clearSelection,
                ),
              ],
              const Divider(height: 1),
              DesktopStatusBar(
                state: state,
                selected: selected,
                speedLimitBps: _speedLimitBps,
                customSummary: statusCustomSummary,
                onOpenTransfers: () {
                  ref.read(transferDrawerProvider.notifier).setOpen(true);
                  if (MediaQuery.sizeOf(context).width < 1560 &&
                      _splitViewOpen) {
                    _setSplitViewOpen(false);
                  }
                },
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
    );
  }

  Widget _buildPrimaryToolbar(
    BuildContext context,
    BrowserState state,
    DesktopBrowserTab activeTab,
  ) {
    return DesktopShellToolbar(
      section: _tabController.section,
      searchController: _search,
      searchFocus: _searchFocus,
      activeLocalFilter: activeTab.localFilter,
      canGoBackHistory: activeTab.navBackStack.isNotEmpty,
      canGoForwardHistory: activeTab.navForwardStack.isNotEmpty,
      showHiddenFiles: _showHiddenFiles,
      inspectorOpen: _inspectorOpen,
      narrowSearchOpen: _narrowPrimarySearchOpen,
      onNavigateBack: () => _tabController.navigateBack(
        ref,
        onClearFilter: _clearFilterState,
        isMounted: _isMounted,
      ),
      onNavigateForward: () => _tabController.navigateForward(
        ref,
        onClearFilter: _clearFilterState,
        isMounted: _isMounted,
      ),
      onOpenHub: () => _tabController.openSection(
        ref,
        DesktopContentSection.hub,
        onClearFilter: _clearFilterState,
        isMounted: _isMounted,
      ),
      onSearchTextChanged: (value) => setState(() {
        activeTab.localFilter = value.trim();
        activeTab.searchText = value;
        _tabController.pruneSelectionToVisible(
          state,
          isLocal: ref.read(isLocalStorageActiveProvider),
          showHiddenFiles: _showHiddenFiles,
        );
      }),
      onSubmitSearch: (query) {
        setState(() {
          activeTab.localFilter = '';
        });
        unawaited(ref.read(browserProvider.notifier).search(query));
      },
      onClearSearch: ({required bool closeNarrow}) {
        _search.clear();
        setState(() {
          activeTab.localFilter = '';
          activeTab.searchText = '';
          if (closeNarrow) _narrowPrimarySearchOpen = false;
        });
        unawaited(ref.read(browserProvider.notifier).clearSearch());
      },
      onOpenNarrowSearch: () {
        setState(() => _narrowPrimarySearchOpen = true);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _searchFocus.requestFocus();
        });
      },
      onToggleHiddenFiles: () => setState(() {
        _showHiddenFiles = !_showHiddenFiles;
        _tabController.pruneSelectionToVisible(
          state,
          isLocal: ref.read(isLocalStorageActiveProvider),
          showHiddenFiles: _showHiddenFiles,
        );
      }),
      onToggleViewMode: _toggleViewMode,
      onToggleInspector: () => _toggleInspector(context),
      onPromptUpload: () => unawaited(
        BrowserEntryActions.promptUpload(
          context,
          ref,
          currentDir: state.path,
          allowManualPathFallback: true,
          openTransferDrawer: true,
        ),
      ),
      onPromptNewFolder: () => unawaited(
        DesktopPaneActionCoordinator.promptNewFolder(
          context,
          ref,
          paneId: BrowserPaneId.primary,
        ),
      ),
      onDropIntoPrimary: (payload, dstDir, {required bool isMove}) =>
          DesktopPaneActionCoordinator.handlePaneDrop(
            context,
            ref,
            payload: payload,
            dstServerId: ref.read(activeServerIdProvider),
            dstDir: dstDir,
            isMove: isMove,
            targetPane: BrowserPaneId.primary,
            onClearSelection: payload.sourcePane == BrowserPaneId.primary
                ? _tabController.clearSelection
                : null,
          ),
    );
  }

  void _openPrimaryEntryContextMenu(
    BuildContext context,
    Offset pos,
    FileEntry entry,
  ) {
    _lastEntryMenuAt = DateTime.now();
    final strings = ref.read(appLocalizationsProvider);
    final activeSid = ref.read(activeServerIdProvider);
    final perms = ref.read(activeDirectoryPermissionsProvider);
    final splitSid = ref.read(secondaryPaneServerIdProvider) ?? kLocalServerId;
    final splitPath = ref
        .read(directoryPaneProvider(BrowserPaneId.secondary))
        .path;
    final splitVisible = _isSplitVisible(context);
    final (
      canCopy: canCopyToSplit,
      canMove: canMoveToSplit,
    ) = resolveCrossPaneTransferCapabilities(
      ref,
      srcServerId: activeSid,
      srcPerms: perms,
      dstServerId: splitSid,
      dstPath: splitPath,
      splitOpen: splitVisible,
    );
    unawaited(
      showAndDispatchDesktopEntryContextMenu(
        context: context,
        ref: ref,
        globalPosition: pos,
        menu: DesktopPaneEntryMenuContext(
          paneId: BrowserPaneId.primary,
          serverId: activeSid,
          entry: entry,
          perms: perms,
          showInspect: !splitVisible,
          canCopyToOtherPane: canCopyToSplit,
          canMoveToOtherPane: canMoveToSplit,
          copyToOtherLabel: strings.copyToRightPane,
          moveToOtherLabel: strings.moveToRightPane,
          getSelectedEntries: (s) => _tabController.selectedEntries(
            s,
            isLocal: ref.read(isLocalStorageActiveProvider),
            showHiddenFiles: _showHiddenFiles,
          ),
          onOpen: _open,
          onPreview: widget.onOpenEntry,
          onInspect: (target) {
            _setSplitViewOpen(false);
            setState(() {
              _tabController.selectedPaths
                ..clear()
                ..add(target.path);
              _inspectorOpen = true;
            });
          },
          onPasteClipboard: () =>
              DesktopPaneActionCoordinator.pasteRemoteClipboard(
                context,
                ref,
                paneId: BrowserPaneId.primary,
              ),
          onPromptMoveOrCopy: (targets, {required bool isCopy}) =>
              DesktopPaneActionCoordinator.promptMoveOrCopy(
                context,
                ref,
                paneId: BrowserPaneId.primary,
                targets: targets,
                isCopy: isCopy,
                onCompleted: _tabController.clearSelection,
              ),
          onTransferToOtherPane: (targets, {required bool isMove}) =>
              _transferToSplitPane(context, targets, isMove: isMove),
          onClearSelection: _tabController.clearSelection,
        ),
      ),
    );
  }

  void _openPrimaryBlankContextMenu(BuildContext context, Offset pos) {
    final last = _lastEntryMenuAt;
    if (last != null && DateTime.now().difference(last).inMilliseconds < 250) {
      return;
    }
    unawaited(
      showAndDispatchDesktopBlankContextMenu(
        context: context,
        ref: ref,
        globalPosition: pos,
        menu: DesktopPaneBlankMenuContext(
          paneId: BrowserPaneId.primary,
          serverId: ref.read(activeServerIdProvider),
          perms: ref.read(activeDirectoryPermissionsProvider),
          viewMode: _viewMode,
          onPasteClipboard: () =>
              DesktopPaneActionCoordinator.pasteRemoteClipboard(
                context,
                ref,
                paneId: BrowserPaneId.primary,
              ),
          onToggleViewMode: _toggleViewMode,
          onSelectAll: (s) => _tabController.selectAll(
            s,
            isLocal: ref.read(isLocalStorageActiveProvider),
            showHiddenFiles: _showHiddenFiles,
          ),
        ),
      ),
    );
  }

  Widget _buildPrimaryContent(
    BuildContext context,
    DesktopBrowserTab activeTab,
  ) {
    return DesktopShellContent(
      section: _tabController.section,
      activeTab: activeTab,
      showHiddenFiles: _showHiddenFiles,
      scrollController: _scrollController,
      scrollRestoreGeneration: _tabController.tabScrollRestoreGeneration,
      viewportFocusNode: _primaryViewportFocus,
      gridTileExtent: _gridTileExtent,
      dragColWidths: _dragColWidths,
      onGridTileExtentChanged: (next) => setState(() => _gridTileExtent = next),
      onResizeSizeColumn: (dx) => _resizeDesktopColumns(sizeDelta: dx),
      onResizeModifiedColumn: (dx) => _resizeDesktopColumns(modifiedDelta: dx),
      onResetColumnWidths: _resetDesktopColumns,
      onShowHiddenFiles: () => setState(() => _showHiddenFiles = true),
      onOpenLocation: (sid, path) => _tabController.openLocation(
        ref,
        sid,
        path,
        onClearFilter: _clearFilterState,
        isMounted: _isMounted,
      ),
      onOpenSection: (next) => _tabController.openSection(
        ref,
        next,
        onClearFilter: _clearFilterState,
        isMounted: _isMounted,
      ),
      onOpenEntry: widget.onOpenEntry,
      onItemTap: (browserState, index, entry) => _tabController.handleRowTap(
        browserState,
        index,
        entry,
        isLocal: ref.read(isLocalStorageActiveProvider),
        showHiddenFiles: _showHiddenFiles,
        onActivate: _open,
      ),
      onItemActivate: _open,
      onOpenFolderInNewTab: (sid, path) => _tabController.openFolderInNewTab(
        ref,
        serverId: sid,
        path: path,
        searchController: _search,
        scrollController: _scrollController,
      ),
      onItemContextMenu: (pos, entry) =>
          _openPrimaryEntryContextMenu(context, pos, entry),
      onBlankContextMenu: (pos) => _openPrimaryBlankContextMenu(context, pos),
      onKeyboardMoveFocus:
          (visible, nextIndex, {required bool extendSelection}) {
            final update = computeDesktopKeyboardNavigation(
              visibleEntries: visible,
              currentSelectedPaths: _tabController.selectedPaths,
              currentFocusedIndex: activeTab.focusedIndex,
              currentAnchorPath: activeTab.selectionAnchorPath,
              nextIndex: nextIndex,
              extendSelection: extendSelection,
            );
            setState(() {
              _tabController.selectedPaths
                ..clear()
                ..addAll(update.selectedPaths);
              activeTab.focusedIndex = update.focusedIndex;
              activeTab.selectionAnchorPath = update.anchorPath;
            });
          },
      onAcceptDrop: (payload, dstDir, {required bool isMove}) =>
          DesktopPaneActionCoordinator.handlePaneDrop(
            context,
            ref,
            payload: payload,
            dstServerId: ref.read(activeServerIdProvider),
            dstDir: dstDir,
            isMove: isMove,
            targetPane: BrowserPaneId.primary,
            onClearSelection: payload.sourcePane == BrowserPaneId.primary
                ? _tabController.clearSelection
                : null,
          ),
    );
  }
}
