import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_chrome_widgets.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_drag_drop.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_undo.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_viewport.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_pane_action_coordinator.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_split_pane_shortcuts.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_split_pane_toolbar.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_mutation_sync.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

final _secondaryPaneProvider = directoryPaneProvider(BrowserPaneId.secondary);
final _secondaryPermsProvider = paneDirectoryPermissionsProvider(
  BrowserPaneId.secondary,
);

/// Full-featured second file pane for Desktop Split View, powered by
/// `directoryPaneProvider(BrowserPaneId.secondary)`, [DesktopFileViewport], and
/// [DesktopPaneActionCoordinator] so Primary and Secondary panes stay in sync.
class DesktopSecondaryPane extends ConsumerStatefulWidget {
  /// Creates the secondary pane.
  const DesktopSecondaryPane({
    required this.primaryServerId,
    required this.primaryPath,
    required this.onLocationChanged,
    required this.onTransferToPrimary,
    required this.onClose,
    this.onTransferGroupsToPrimary,
    this.onOpenEntry,
    this.onOpenFolderInNewTab,
    this.refreshTrigger,
    this.focusScopeNode,
    this.showHiddenFiles = false,
    super.key,
  });

  final String? primaryServerId;
  final String primaryPath;
  final bool showHiddenFiles;
  final void Function(String serverId, String path) onLocationChanged;
  final Future<bool> Function({
    required String srcServerId,
    required String srcDir,
    required List<String> names,
    required bool isMove,
  })
  onTransferToPrimary;
  final Future<bool> Function({
    required String srcServerId,
    required Map<String, List<String>> entriesByDir,
    required bool isMove,
  })?
  onTransferGroupsToPrimary;
  final void Function(String serverId, FileEntry entry)? onOpenEntry;
  final void Function(String serverId, String path)? onOpenFolderInNewTab;
  final ValueListenable<int>? refreshTrigger;
  final FocusScopeNode? focusScopeNode;
  final VoidCallback onClose;

  @override
  ConsumerState<DesktopSecondaryPane> createState() =>
      _DesktopSecondaryPaneState();
}

class _DesktopSecondaryPaneState extends ConsumerState<DesktopSecondaryPane> {
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _viewportFocus = FocusNode(
    debugLabel: 'desktop-split-viewport',
  );
  final FocusNode _searchFocus = FocusNode(debugLabel: 'desktop-split-search');
  late final FocusScopeNode _ownedScope;
  FocusScopeNode get _scopeNode => widget.focusScopeNode ?? _ownedScope;

  final Set<String> _selectedPaths = <String>{};
  String? _selectionAnchorPath;
  int? _focusedIndex;
  String? _lastTappedPath;
  DateTime? _lastTapAt;
  DateTime? _lastEntryMenuAt;
  ({String serverId, String path})? _lastTrackedLocation;
  int _navGeneration = 0;
  ({
    int gen,
    ({String serverId, String path}) target,
    ({String serverId, String path}) origin,
    bool isBack,
  })?
  _pendingHistoryNav;

  DesktopViewMode _viewMode = DesktopViewMode.details;
  double _gridTileExtent = 168;
  bool _showHiddenFiles = false;
  bool _hasPaneFocus = false;
  bool _initialized = false;
  bool _narrowSearchExpanded = false;
  String _localFilter = '';

  final List<({String serverId, String path})> _backStack =
      <({String serverId, String path})>[];
  final List<({String serverId, String path})> _forwardStack =
      <({String serverId, String path})>[];

  @override
  void initState() {
    super.initState();
    _ownedScope = FocusScopeNode(debugLabel: 'desktop-split-scope');
    _showHiddenFiles = widget.showHiddenFiles;
    widget.refreshTrigger?.addListener(_onExternalRefresh);

    final visibleRoots = ref.read(visibleLocalRootsProvider);
    final roots = visibleRoots.isNotEmpty
        ? visibleRoots.map((e) => e.root).toList(growable: false)
        : ref.read(localRootsProvider);
    final servers =
        ref.read(serverListProvider).value ?? const <ServerConfig>[];
    late final String initServerId;
    late final String initPath;
    if (widget.primaryServerId == kLocalServerId && servers.isNotEmpty) {
      initServerId = servers.first.id;
      initPath = '/';
    } else {
      initServerId = kLocalServerId;
      initPath = roots.isNotEmpty ? roots.first.path : '/';
    }

    Future<void>.microtask(() async {
      if (!mounted) return;
      final normInit = normalizeBoundaryPath(initPath);
      _lastTrackedLocation = (serverId: initServerId, path: normInit);
      widget.onLocationChanged(initServerId, normInit);
      await ref
          .read(_secondaryPaneProvider.notifier)
          .openLocation(initServerId, normInit, replaceCurrentListing: true);
      if (mounted && !_initialized) {
        setState(() => _initialized = true);
      }
    });
  }

  @override
  void didUpdateWidget(covariant DesktopSecondaryPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshTrigger != widget.refreshTrigger) {
      oldWidget.refreshTrigger?.removeListener(_onExternalRefresh);
      widget.refreshTrigger?.addListener(_onExternalRefresh);
    }
  }

  @override
  void dispose() {
    widget.refreshTrigger?.removeListener(_onExternalRefresh);
    _scrollController.dispose();
    _searchCtrl.dispose();
    _viewportFocus.dispose();
    _searchFocus.dispose();
    _ownedScope.dispose();
    super.dispose();
  }

  void _onExternalRefresh() {
    if (!mounted) return;
    unawaited(ref.read(_secondaryPaneProvider.notifier).refresh());
  }

  String get _serverId =>
      ref.read(secondaryPaneServerIdProvider) ?? kLocalServerId;

  ServerConfig? _serverConfig(List<ServerConfig> servers, String serverId) {
    if (serverId == kLocalServerId) return null;
    for (final s in servers) {
      if (s.id == serverId) return s;
    }
    return null;
  }

  List<FileEntry> _visibleEntries(BrowserState state, String serverId) =>
      DesktopPaneActionCoordinator.filterVisibleEntries(
        state: state,
        isLocal: serverId == kLocalServerId,
        showHiddenFiles: _showHiddenFiles,
        localFilter: _localFilter,
      );

  List<FileEntry> _selectedEntries(BrowserState state, String serverId) {
    if (_selectedPaths.isEmpty) return const <FileEntry>[];
    return _visibleEntries(
      state,
      serverId,
    ).where((e) => _selectedPaths.contains(e.path)).toList(growable: false);
  }

  void _pruneSelectionToVisible(BrowserState state, String serverId) {
    final visible = _visibleEntries(state, serverId);
    if (_focusedIndex != null &&
        (_focusedIndex! < 0 || _focusedIndex! >= visible.length)) {
      _focusedIndex = visible.isEmpty ? null : visible.length - 1;
    }
    if (_selectedPaths.isEmpty) return;
    final visibleSet = visible.map((e) => e.path).toSet();
    _selectedPaths.retainWhere(visibleSet.contains);
    if (_selectionAnchorPath != null &&
        !visibleSet.contains(_selectionAnchorPath)) {
      _selectionAnchorPath = null;
    }
  }

  void _clearSelection() {
    if (_selectedPaths.isEmpty && _selectionAnchorPath == null) return;
    setState(() {
      _selectedPaths.clear();
      _selectionAnchorPath = null;
    });
  }

  void _selectAll(BrowserState state, String serverId) {
    final visible = _visibleEntries(state, serverId);
    if (visible.isEmpty) return;
    setState(() {
      _selectedPaths
        ..clear()
        ..addAll(visible.map((e) => e.path));
      _selectionAnchorPath = visible.first.path;
      _focusedIndex ??= 0;
    });
  }

  void _navigateToLocation(
    String serverId,
    String path, {
    bool recordHistory = true,
    bool? pendingHistoryIsBack,
  }) {
    final normTargetPath = normalizeBoundaryPath(path);
    final currentSid = _serverId;
    final currentState = ref.read(_secondaryPaneProvider);
    final normCurrentPath = normalizeBoundaryPath(currentState.path);
    if (serverId == currentSid && currentState.hasLoaded) {
      if (normTargetPath == normCurrentPath && !currentState.isSearching) {
        return;
      }
      if (pendingHistoryIsBack != null) {
        final targetLoc = (serverId: serverId, path: normTargetPath);
        final originLoc =
            _lastTrackedLocation ??
            (serverId: currentSid, path: normCurrentPath);
        final activePending = _pendingHistoryNav;
        if (activePending != null &&
            activePending.gen == _navGeneration &&
            activePending.isBack == pendingHistoryIsBack &&
            activePending.target == targetLoc) {
          return;
        }
        final gen = ++_navGeneration;
        _pendingHistoryNav = (
          gen: gen,
          target: targetLoc,
          origin: originLoc,
          isBack: pendingHistoryIsBack,
        );
        unawaited(
          ref
              .read(_secondaryPaneProvider.notifier)
              .openLocation(serverId, normTargetPath)
              .then((ok) {
                if (!ok && mounted && _pendingHistoryNav?.gen == gen) {
                  _pendingHistoryNav = null;
                }
              }),
        );
        return;
      }
      _navGeneration += 1;
      _pendingHistoryNav = null;
      unawaited(
        ref
            .read(_secondaryPaneProvider.notifier)
            .openLocation(serverId, normTargetPath),
      );
      return;
    }

    _navGeneration += 1;
    _pendingHistoryNav = null;
    final originLoc =
        _lastTrackedLocation ?? (serverId: currentSid, path: normCurrentPath);
    final targetLoc = (serverId: serverId, path: normTargetPath);
    if (pendingHistoryIsBack != null) {
      if (pendingHistoryIsBack) {
        if (_backStack.isNotEmpty && _backStack.last == targetLoc) {
          _backStack.removeLast();
        }
        _forwardStack.add(originLoc);
      } else {
        if (_forwardStack.isNotEmpty && _forwardStack.last == targetLoc) {
          _forwardStack.removeLast();
        }
        _backStack.add(originLoc);
        if (_backStack.length > 64) _backStack.removeAt(0);
      }
    } else if (recordHistory && targetLoc != originLoc) {
      _backStack.add(originLoc);
      if (_backStack.length > 64) _backStack.removeAt(0);
      _forwardStack.clear();
    }
    setState(_clearFilterAndSelection);
    _lastTrackedLocation = targetLoc;
    widget.onLocationChanged(serverId, normTargetPath);
    unawaited(
      ref
          .read(_secondaryPaneProvider.notifier)
          .openLocation(serverId, normTargetPath, replaceCurrentListing: true),
    );
  }

  void _goBack() {
    final currentSid = _serverId;
    final currentPath = ref.read(_secondaryPaneProvider).path;
    if (_backStack.isEmpty) {
      final atRoot = isAtEffectiveRootPath(
        serverId: currentSid,
        currentPath: currentPath,
        localRoots: ref.read(localRootsProvider),
        isAndroid: ref.read(isAndroidHostProvider),
      );
      if (!atRoot) _goUp();
      return;
    }
    final prev = _backStack.last;
    _navigateToLocation(
      prev.serverId,
      prev.path,
      recordHistory: false,
      pendingHistoryIsBack: true,
    );
  }

  void _goForward() {
    if (_forwardStack.isEmpty) return;
    final next = _forwardStack.last;
    _navigateToLocation(
      next.serverId,
      next.path,
      recordHistory: false,
      pendingHistoryIsBack: false,
    );
  }

  void _goUp() {
    final currentSid = _serverId;
    final currentPath = ref.read(_secondaryPaneProvider).path;
    final parent = resolveSafeParentPath(
      serverId: currentSid,
      currentPath: currentPath,
      localRoots: ref.read(localRootsProvider),
      isAndroid: ref.read(isAndroidHostProvider),
    );
    if (parent != null) _navigateToLocation(currentSid, parent);
  }

  Future<void> _promptTwoFactor() async {
    final sid = _serverId;
    if (sid == kLocalServerId || !mounted) return;
    final servers =
        ref.read(serverListProvider).value ?? const <ServerConfig>[];
    final cfg = _serverConfig(servers, sid);
    await BrowserEntryActions.promptOpenList2fa(
      context,
      ref,
      serverId: sid,
      siteName: cfg?.name ?? sid,
      paneId: BrowserPaneId.secondary,
    );
  }

  Future<void> _promptFolderPassword() async {
    if (!mounted) return;
    final targetPath = ref.read(_secondaryPaneProvider).effectiveErrorPath;
    await BrowserEntryActions.promptFolderPassword(
      context,
      ref,
      path: targetPath,
      paneId: BrowserPaneId.secondary,
    );
  }

  Future<void> _clearSearchAndFilter() async {
    final wasSearching = ref.read(_secondaryPaneProvider).isSearching;
    _searchCtrl.clear();
    if (mounted) setState(() => _localFilter = '');
    if (wasSearching) {
      await ref.read(_secondaryPaneProvider.notifier).clearSearch();
    }
  }

  void _openEntry(FileEntry entry) {
    final sid = _serverId;
    if (entry.isDir) {
      _navigateToLocation(sid, entry.path);
      return;
    }
    if (widget.onOpenEntry != null) {
      widget.onOpenEntry!(sid, entry);
      return;
    }
    BrowserEntryActions.openEntry(context, ref, entry, serverIdOverride: sid);
  }

  void _handleRowTap(
    BrowserState state,
    String serverId,
    int index,
    FileEntry entry,
  ) {
    final result = DesktopPaneActionCoordinator.computeRowTapSelection(
      visibleEntries: _visibleEntries(state, serverId),
      currentSelectedPaths: _selectedPaths,
      currentAnchorPath: _selectionAnchorPath,
      currentFocusedIndex: _focusedIndex,
      lastTappedPath: _lastTappedPath,
      lastTapAt: _lastTapAt,
      index: index,
      entry: entry,
      allowKeyboardEnterActivation: false,
    );
    _lastTappedPath = result.lastTappedPath;
    _lastTapAt = result.lastTapAt;
    if (result.shouldActivate) {
      _openEntry(entry);
      return;
    }
    setState(() {
      _selectedPaths
        ..clear()
        ..addAll(result.selectedPaths);
      _selectionAnchorPath = result.anchorPath;
      _focusedIndex = result.focusedIndex;
    });
  }

  Future<void> _pasteClipboard() async {
    final ok = await DesktopPaneActionCoordinator.pasteRemoteClipboard(
      context,
      ref,
      dstServerIdOverride: _serverId,
      dstDirOverride: ref.read(_secondaryPaneProvider).path,
    );
    if (ok && mounted) {
      await ref.read(_secondaryPaneProvider.notifier).refresh();
    }
  }

  Future<void> _promptMoveOrCopy(
    List<FileEntry> targets, {
    required bool isCopy,
  }) => DesktopPaneActionCoordinator.promptMoveOrCopy(
    context,
    ref,
    targets: targets,
    isCopy: isCopy,
    srcServerIdOverride: _serverId,
    srcDirOverride: ref.read(_secondaryPaneProvider).path,
    onCompleted: () {
      if (!mounted) return;
      _clearSelection();
      unawaited(ref.read(_secondaryPaneProvider.notifier).refresh());
    },
  );

  Future<void> _transferToLeft(
    List<FileEntry> targets, {
    required bool isMove,
  }) async {
    if (targets.isEmpty) return;
    final sid = _serverId;
    final grouped = BrowserEntryActions.groupEntriesByParentDir(
      targets,
      fallbackDir: ref.read(_secondaryPaneProvider).path,
    );
    var anyChanged = false;
    final batchTransfer = widget.onTransferGroupsToPrimary;
    if (batchTransfer != null) {
      if (!mounted) return;
      anyChanged = await batchTransfer(
        srcServerId: sid,
        entriesByDir: grouped,
        isMove: isMove,
      );
    } else {
      for (final group in grouped.entries) {
        if (!mounted) return;
        final changed = await widget.onTransferToPrimary(
          srcServerId: sid,
          srcDir: group.key,
          names: group.value,
          isMove: isMove,
        );
        if (changed) {
          anyChanged = true;
        } else {
          break;
        }
      }
    }
    if (!mounted) return;
    if (anyChanged) {
      _clearSelection();
      if (isMove) {
        await ref.read(_secondaryPaneProvider.notifier).refresh();
      }
    }
  }

  Future<void> _handleDropIntoSecondary(
    DesktopDragPayload payload,
    String dstDir, {
    required bool isMove,
  }) => DesktopPaneActionCoordinator.handlePaneDrop(
    context,
    ref,
    payload: payload,
    dstServerId: _serverId,
    dstDir: dstDir,
    isMove: isMove,
    targetPane: BrowserPaneId.secondary,
    onClearSelection: payload.sourcePane == BrowserPaneId.secondary
        ? _clearSelection
        : null,
  );

  void _clearFilterAndSelection() {
    _localFilter = '';
    _searchCtrl.clear();
    _selectedPaths.clear();
    _selectionAnchorPath = null;
    _focusedIndex = null;
  }

  void _reconcileUndoMutation(DesktopFileUndoState next) {
    final sid = next.lastMutationServerId;
    if (sid == null ||
        (next.lastRemovedDirs.isEmpty && next.lastRelocatedDirs.isEmpty)) {
      return;
    }
    final res = reconcileSecondaryPaneMutations(
      ref,
      currentServerId: _serverId,
      trackedLocation: _lastTrackedLocation,
      backStack: _backStack,
      forwardStack: _forwardStack,
      mutationServerId: sid,
      removedDirs: next.lastRemovedDirs,
      relocatedDirs: next.lastRelocatedDirs,
      isMounted: () => mounted,
    );
    if (res.updatedTrackedLocation != null) {
      _lastTrackedLocation = res.updatedTrackedLocation;
    }
    if (res.targetPath != null) {
      _navGeneration += 1;
      _pendingHistoryNav = null;
      _clearFilterAndSelection();
      widget.onLocationChanged(sid, res.targetPath!);
    }
    if (res.changedUiState && mounted) setState(() {});
  }

  void _registerListeners() {
    ref.listen<BrowserState>(_secondaryPaneProvider, (prev, next) {
      final sid = _serverId;
      final normNext = normalizeBoundaryPath(next.path);
      final nextLoc = (serverId: sid, path: normNext);
      final tracked = _lastTrackedLocation;
      if (tracked == null) {
        if (next.hasLoaded && !next.isLoading) {
          _lastTrackedLocation = nextLoc;
          widget.onLocationChanged(sid, normNext);
        }
      } else if (nextLoc != tracked) {
        if (next.hasLoaded && !next.isLoading) {
          final pending = _pendingHistoryNav;
          if (pending != null &&
              pending.gen == _navGeneration &&
              pending.target == nextLoc) {
            _pendingHistoryNav = null;
            if (pending.isBack) {
              if (_backStack.isNotEmpty && _backStack.last == pending.target) {
                _backStack.removeLast();
              }
              _forwardStack.add(pending.origin);
            } else {
              if (_forwardStack.isNotEmpty &&
                  _forwardStack.last == pending.target) {
                _forwardStack.removeLast();
              }
              _backStack.add(pending.origin);
              if (_backStack.length > 64) _backStack.removeAt(0);
            }
          } else {
            _pendingHistoryNav = null;
            _backStack.add(tracked);
            if (_backStack.length > 64) _backStack.removeAt(0);
            _forwardStack.clear();
          }
          _lastTrackedLocation = nextLoc;
          _clearFilterAndSelection();
          widget.onLocationChanged(sid, normNext);
        }
      } else {
        if (prev?.isSearching == true && !next.isSearching && !next.isLoading) {
          _localFilter = '';
          _searchCtrl.clear();
        }
        _pruneSelectionToVisible(next, sid);
      }
      if (next.requires2fa && prev?.requires2fa != true) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_promptTwoFactor());
        });
      } else if (next.requiresPassword && prev?.requiresPassword != true) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_promptFolderPassword());
        });
      }
    });
    ref.listen<AsyncValue<List<ServerConfig>>>(serverListProvider, (_, next) {
      final list = next.value;
      if (list == null) return;
      final validIds = <String>{kLocalServerId, for (final s in list) s.id};
      _backStack.removeWhere((e) => !validIds.contains(e.serverId));
      _forwardStack.removeWhere((e) => !validIds.contains(e.serverId));
      final sid = ref.read(secondaryPaneServerIdProvider);
      if (sid != null && sid != kLocalServerId && !validIds.contains(sid)) {
        final visibleRoots = ref.read(visibleLocalRootsProvider);
        final localRoots = visibleRoots.isNotEmpty
            ? visibleRoots.map((e) => e.root).toList(growable: false)
            : ref.read(localRootsProvider);
        final fallbackPath = localRoots.isNotEmpty
            ? localRoots.first.path
            : '/';
        _navigateToLocation(kLocalServerId, fallbackPath, recordHistory: false);
      }
    });
    ref.listen<DesktopFileUndoState>(desktopFileUndoProvider, (prev, next) {
      if (prev?.lastMutationEpoch != next.lastMutationEpoch) {
        _reconcileUndoMutation(next);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    _registerListeners();
    final strings = ref.watch(appLocalizationsProvider);
    final state = ref.watch(_secondaryPaneProvider);
    final serverId = ref.watch(secondaryPaneServerIdProvider) ?? kLocalServerId;
    final secondaryPerms = ref.watch(_secondaryPermsProvider);
    final selected = _selectedEntries(state, serverId);

    return FocusScope(
      node: _scopeNode,
      onFocusChange: (focused) {
        if (_hasPaneFocus != focused && mounted) {
          setState(() => _hasPaneFocus = focused);
        }
        if (focused && _scopeNode.hasPrimaryFocus) {
          _viewportFocus.requestFocus();
        }
      },
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (node, event) => handleDesktopSplitPaneKeyEvent(
          context,
          event,
          DesktopSplitPaneKeyContext(
            ref: ref,
            state: state,
            serverId: serverId,
            perms: secondaryPerms,
            searchFocus: _searchFocus,
            viewportFocus: _viewportFocus,
            narrowSearchExpanded: _narrowSearchExpanded,
            localFilter: _localFilter,
            selectedPaths: _selectedPaths,
            selectedEntries: selected,
            onClearSearchAndFilter: () => unawaited(_clearSearchAndFilter()),
            onCloseNarrowSearch: () =>
                setState(() => _narrowSearchExpanded = false),
            onExpandNarrowSearch: () {
              if (!_narrowSearchExpanded) {
                setState(() => _narrowSearchExpanded = true);
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) _searchFocus.requestFocus();
                });
              } else {
                _searchFocus.requestFocus();
              }
            },
            onClearSelection: _clearSelection,
            onSelectAll: () => _selectAll(state, serverId),
            onGoBack: _goBack,
            onGoForward: _goForward,
            onGoUp: _goUp,
            onRefresh: () =>
                unawaited(ref.read(_secondaryPaneProvider.notifier).refresh()),
            onPasteClipboard: () => unawaited(_pasteClipboard()),
          ),
        ),
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (event) {
            if (!_scopeNode.hasFocus) _viewportFocus.requestFocus();
            if (event.buttons == kBackMouseButton) {
              _goBack();
            } else if (event.buttons == kForwardMouseButton) {
              _goForward();
            }
          },
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppTheme.radiusLg),
              border: _hasPaneFocus
                  ? Border.all(
                      color: AppTheme.focusBorder(context)
                          .withValues(alpha: 0.6),
                      width: 1.5,
                    )
                  : null,
            ),
            child: _buildPaneColumn(
              context,
              strings: strings,
              state: state,
              serverId: serverId,
              secondaryPerms: secondaryPerms,
              selected: selected,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPaneColumn(
    BuildContext context, {
    required AppLocalizations strings,
    required BrowserState state,
    required String serverId,
    required AccountPermissions secondaryPerms,
    required List<FileEntry> selected,
  }) {
    final notifier = ref.read(_secondaryPaneProvider.notifier);
    final isLocal = serverId == kLocalServerId;
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];
    final visibleRoots = ref.watch(visibleLocalRootsProvider);
    final roots = visibleRoots.isNotEmpty
        ? visibleRoots.map((e) => e.root).toList(growable: false)
        : ref.watch(localRootsProvider);
    final isAndroidHost = ref.watch(isAndroidHostProvider);
    final effectiveRootPath = resolveEffectiveRootPath(
      serverId: serverId,
      currentPath: state.path,
      localRoots: roots,
      isAndroid: isAndroidHost,
    );
    final atEffectiveRoot = isAtEffectiveRootPath(
      serverId: serverId,
      currentPath: state.path,
      localRoots: roots,
      isAndroid: isAndroidHost,
    );
    final (
      :canCopyLeft,
      :canMoveLeft,
    ) = resolveSecondaryLeftTransferCapabilities(
      ref,
      primaryServerId: widget.primaryServerId,
      primaryPath: widget.primaryPath,
      serverId: serverId,
      secondaryPerms: secondaryPerms,
    );
    final caps = PlatformCapabilities.resolve(
      formFactor: AppFormFactor.desktop,
      platform: Theme.of(context).platform,
    );
    final density = caps.isTouchPrimary
        ? VisualDensity.standard
        : VisualDensity.compact;
    final activeCfg = _serverConfig(servers, serverId);
    final supportsDeepSearch =
        isLocal || activeCfg?.serverType == ServerType.openList;
    final rootCrumbLabel = isLocal
        ? strings.local
        : (activeCfg?.name ?? strings.home);
    final visible = _visibleEntries(state, serverId);
    final selectedBytes = selected.fold<int>(
      0,
      (sum, e) => sum + (e.isDir ? 0 : e.size),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildPaneHeaderBar(
          serverId: serverId,
          isLocal: isLocal,
          roots: roots,
          state: state,
          secondaryPerms: secondaryPerms,
          strings: strings,
          density: density,
          isTouchPrimary: caps.isTouchPrimary,
        ),
        const Divider(height: 1),
        _buildPaneNavBar(
          serverId: serverId,
          state: state,
          notifier: notifier,
          strings: strings,
          density: density,
          effectiveRootPath: effectiveRootPath,
          atEffectiveRoot: atEffectiveRoot,
          rootCrumbLabel: rootCrumbLabel,
          supportsDeepSearch: supportsDeepSearch,
        ),
        const Divider(height: 1),
        if (_initialized && state.hasLoaded && state.errorMessage != null)
          BrowserErrorBanner(
            paneId: BrowserPaneId.secondary,
            error: state.error,
            rawError: state.errorMessage!,
            requiresPassword: state.requiresPassword,
            requires2fa: state.requires2fa,
            currentPath: state.path,
            failedTargetPath: state.pendingTargetPath,
          ),
        Expanded(
          child: _buildViewport(
            context,
            state: state,
            notifier: notifier,
            serverId: serverId,
            secondaryPerms: secondaryPerms,
            visible: visible,
            canCopyLeft: canCopyLeft,
            canMoveLeft: canMoveLeft,
          ),
        ),
        if (selected.isNotEmpty) ...[
          const Divider(height: 1),
          _buildSelectionBar(
            context,
            strings: strings,
            state: state,
            serverId: serverId,
            isLocal: isLocal,
            secondaryPerms: secondaryPerms,
            selected: selected,
            canCopyLeft: canCopyLeft,
            canMoveLeft: canMoveLeft,
          ),
        ],
        const Divider(height: 1),
        DesktopSplitPaneStatusFooter(
          state: state,
          visibleCount: visible.length,
          selectedCount: selected.length,
          selectedBytes: selectedBytes,
          strings: strings,
        ),
      ],
    );
  }

  Widget _buildPaneHeaderBar({
    required String serverId,
    required bool isLocal,
    required List<LocalRootEntry> roots,
    required BrowserState state,
    required AccountPermissions secondaryPerms,
    required AppLocalizations strings,
    required VisualDensity density,
    required bool isTouchPrimary,
  }) {
    return DesktopSplitPaneHeaderBar(
      serverId: serverId,
      isLocal: isLocal,
      roots: roots,
      state: state,
      secondaryPerms: secondaryPerms,
      strings: strings,
      viewMode: _viewMode,
      showHiddenFiles: _showHiddenFiles,
      density: density,
      isTouchPrimary: isTouchPrimary,
      onSelectServer: (nextId) {
        final nextPath = nextId == kLocalServerId && roots.isNotEmpty
            ? roots.first.path
            : '/';
        _navigateToLocation(nextId, nextPath);
      },
      onToggleHiddenFiles: () => setState(() {
        _showHiddenFiles = !_showHiddenFiles;
        _pruneSelectionToVisible(state, serverId);
      }),
      onToggleViewMode: () => setState(() {
        _viewMode = _viewMode == DesktopViewMode.details
            ? DesktopViewMode.grid
            : DesktopViewMode.details;
      }),
      onPromptNewFolder: () => unawaited(
        DesktopPaneActionCoordinator.promptNewFolder(
          context,
          ref,
          paneId: BrowserPaneId.secondary,
          serverIdOverride: serverId,
        ),
      ),
      onClose: widget.onClose,
    );
  }

  Widget _buildPaneNavBar({
    required String serverId,
    required BrowserState state,
    required DirectoryPaneNotifier notifier,
    required AppLocalizations strings,
    required VisualDensity density,
    required String effectiveRootPath,
    required bool atEffectiveRoot,
    required String rootCrumbLabel,
    required bool supportsDeepSearch,
  }) {
    return DesktopSplitPaneNavBar(
      serverId: serverId,
      state: state,
      strings: strings,
      density: density,
      effectiveRootPath: effectiveRootPath,
      atEffectiveRoot: atEffectiveRoot,
      rootCrumbLabel: rootCrumbLabel,
      supportsDeepSearch: supportsDeepSearch,
      canGoBack: _backStack.isNotEmpty || !atEffectiveRoot,
      canGoForward: _forwardStack.isNotEmpty,
      narrowSearchExpanded: _narrowSearchExpanded,
      localFilter: _localFilter,
      searchController: _searchCtrl,
      searchFocus: _searchFocus,
      onGoBack: _goBack,
      onGoForward: _goForward,
      onGoUp: _goUp,
      onNavigatePath: (nextPath) => _navigateToLocation(serverId, nextPath),
      onRefresh: () => unawaited(notifier.refresh()),
      onFilterChanged: (val) => setState(() {
        _localFilter = val.trim();
        _pruneSelectionToVisible(state, serverId);
      }),
      onSubmitSearch: (query) {
        setState(() => _localFilter = '');
        unawaited(notifier.search(query));
      },
      onClearSearch: () {
        unawaited(_clearSearchAndFilter());
        if (_narrowSearchExpanded) {
          setState(() => _narrowSearchExpanded = false);
        }
      },
      onExpandNarrowSearch: () {
        setState(() => _narrowSearchExpanded = true);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _searchFocus.requestFocus();
        });
      },
      onSort: notifier.sortBy,
      onDropIntoSecondary: _handleDropIntoSecondary,
    );
  }

  Widget _buildViewport(
    BuildContext context, {
    required BrowserState state,
    required DirectoryPaneNotifier notifier,
    required String serverId,
    required AccountPermissions secondaryPerms,
    required List<FileEntry> visible,
    required bool canCopyLeft,
    required bool canMoveLeft,
  }) {
    final effectiveState = !_initialized
        ? state.copyWith(isLoading: true)
        : state;
    return DesktopFileViewport(
      paneId: BrowserPaneId.secondary,
      serverId: serverId,
      state: effectiveState,
      visibleEntries: visible,
      selectedPaths: _selectedPaths,
      focusedIndex: _focusedIndex,
      viewMode: _viewMode,
      scrollController: _scrollController,
      viewportFocusNode: _viewportFocus,
      gridTileExtent: _gridTileExtent,
      onGridTileExtentChanged: (next) => setState(() => _gridTileExtent = next),
      showLoadMore: _localFilter.isEmpty && state.hasMore,
      showInlineErrorState: true,
      onRetry: () => unawaited(notifier.retryLastFailedTarget()),
      onUnlockPassword: () => unawaited(_promptFolderPassword()),
      onVerify2fa: () => unawaited(_promptTwoFactor()),
      directoryPermissions: secondaryPerms,
      onSort: notifier.sortBy,
      onLoadMore: () => unawaited(notifier.loadMore()),
      onItemTap: (index, entry) => _handleRowTap(state, serverId, index, entry),
      onItemActivate: _openEntry,
      onItemMiddleClick: (entry) {
        if (!entry.isDir) return;
        widget.onOpenFolderInNewTab?.call(_serverId, entry.path);
      },
      onItemContextMenu: (pos, entry) {
        _viewportFocus.requestFocus();
        _lastEntryMenuAt = DateTime.now();
        unawaited(
          showSecondaryEntryContextMenuAndHandle(
            context: context,
            ref: ref,
            globalPosition: pos,
            entry: entry,
            serverId: _serverId,
            secondaryPerms: secondaryPerms,
            canCopyLeft: canCopyLeft,
            canMoveLeft: canMoveLeft,
            getSelectedEntries: _selectedEntries,
            onOpenEntry: _openEntry,
            onPasteClipboard: _pasteClipboard,
            onPromptMoveOrCopy: _promptMoveOrCopy,
            onTransferToLeft: _transferToLeft,
            onClearSelection: _clearSelection,
          ),
        );
      },
      onBlankContextMenu: (pos) {
        _viewportFocus.requestFocus();
        final last = _lastEntryMenuAt;
        if (last != null &&
            DateTime.now().difference(last).inMilliseconds < 250) {
          return;
        }
        unawaited(
          showSecondaryBlankContextMenuAndHandle(
            context: context,
            ref: ref,
            globalPosition: pos,
            serverId: _serverId,
            secondaryPerms: secondaryPerms,
            viewMode: _viewMode,
            onPasteClipboard: _pasteClipboard,
            onToggleViewMode: () {
              if (!mounted) return;
              setState(() {
                _viewMode = _viewMode == DesktopViewMode.details
                    ? DesktopViewMode.grid
                    : DesktopViewMode.details;
              });
            },
            onSelectAll: _selectAll,
          ),
        );
      },
      onKeyboardMoveFocus: (nextIndex, {required bool extendSelection}) {
        final update = computeDesktopKeyboardNavigation(
          visibleEntries: visible,
          currentSelectedPaths: _selectedPaths,
          currentFocusedIndex: _focusedIndex,
          currentAnchorPath: _selectionAnchorPath,
          nextIndex: nextIndex,
          extendSelection: extendSelection,
        );
        setState(() {
          _selectedPaths
            ..clear()
            ..addAll(update.selectedPaths);
          _focusedIndex = update.focusedIndex;
          _selectionAnchorPath = update.anchorPath;
        });
      },
      onAcceptDrop: (payload, dstDir, isMove) =>
          _handleDropIntoSecondary(payload, dstDir, isMove: isMove),
    );
  }

  Widget _buildSelectionBar(
    BuildContext context, {
    required AppLocalizations strings,
    required BrowserState state,
    required String serverId,
    required bool isLocal,
    required AccountPermissions secondaryPerms,
    required List<FileEntry> selected,
    required bool canCopyLeft,
    required bool canMoveLeft,
  }) {
    return DesktopSelectionBar(
      selected: selected,
      isLocalOverride: isLocal,
      canRename: secondaryPerms.canRename,
      canMove: secondaryPerms.canMove,
      canDelete: secondaryPerms.canDelete,
      onCopy: () => DesktopPaneActionCoordinator.stageEntriesToClipboard(
        context,
        ref,
        serverId: serverId,
        fallbackDir: state.path,
        targets: selected,
        isCut: false,
      ),
      onCopyTo: () => unawaited(_promptMoveOrCopy(selected, isCopy: true)),
      onCut: () => DesktopPaneActionCoordinator.stageEntriesToClipboard(
        context,
        ref,
        serverId: serverId,
        fallbackDir: state.path,
        targets: selected,
        isCut: true,
      ),
      onMoveTo: () => unawaited(_promptMoveOrCopy(selected, isCopy: false)),
      onCopyToSplit: canCopyLeft
          ? () => unawaited(_transferToLeft(selected, isMove: false))
          : null,
      onMoveToSplit: canMoveLeft
          ? () => unawaited(_transferToLeft(selected, isMove: true))
          : null,
      copyToSplitLabel: strings.copyLeft,
      moveToSplitLabel: strings.moveLeft,
      copyToSplitIcon: Icons.arrow_back_rounded,
      onDownload: () => unawaited(
        BrowserEntryActions.downloadEntries(
          context,
          ref,
          entries: selected,
          serverIdOverride: serverId,
          fallbackSrcDir: state.path,
          openTransferDrawer: true,
        ),
      ),
      onRename: (entry) => unawaited(
        DesktopPaneActionCoordinator.promptRename(
          context,
          ref,
          paneId: BrowserPaneId.secondary,
          entry: entry,
          serverIdOverride: serverId,
        ),
      ),
      onDelete: () => unawaited(
        DesktopPaneActionCoordinator.confirmAndDelete(
          context,
          ref,
          paneId: BrowserPaneId.secondary,
          entries: selected,
          serverId: serverId,
          onDeleted: _clearSelection,
        ),
      ),
      onClear: _clearSelection,
    );
  }
}
