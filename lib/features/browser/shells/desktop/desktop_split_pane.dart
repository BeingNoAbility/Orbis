import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/platform/shortcut_matcher.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/local_openlist_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_chrome_widgets.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_context_menus.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_drag_drop.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_undo.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_viewport.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/widgets/breadcrumb_bar.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/orbis_dialogs.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/features/browser/widgets/orbis_share_dialog.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;

final _secondaryPaneProvider = directoryPaneProvider(BrowserPaneId.secondary);
final _secondaryPermsProvider = paneDirectoryPermissionsProvider(
  BrowserPaneId.secondary,
);

/// Full-featured second file pane for Desktop Split View, powered directly by
/// `directoryPaneProvider(BrowserPaneId.secondary)` and [DesktopFileViewport]
/// so Primary and Secondary panes stay permanently in sync with zero drift.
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

  /// Primary (left) pane active server ID.
  final String? primaryServerId;

  /// Primary (left) pane active path.
  final String primaryPath;

  /// Initial dotfile visibility toggle for local folders.
  final bool showHiddenFiles;

  /// Notifies parent when the right pane changes `(serverId, path)`.
  final void Function(String serverId, String path) onLocationChanged;

  /// Initiates a conflict-resolved Copy or Move from the right pane into the primary left pane.
  final Future<bool> Function({
    required String srcServerId,
    required String srcDir,
    required List<String> names,
    required bool isMove,
  })
  onTransferToPrimary;

  /// Optional multi-directory batch callback so search-result Copy/Move from
  /// the right pane resolves ALL parent-directory conflicts upfront before
  /// executing any group.
  final Future<bool> Function({
    required String srcServerId,
    required Map<String, List<String>> entriesByDir,
    required bool isMove,
  })?
  onTransferGroupsToPrimary;

  /// Opens a file entry from this pane without switching the primary pane's active server.
  final void Function(String serverId, FileEntry entry)? onOpenEntry;

  /// Opens a folder from this pane in a new primary tab while preserving this pane's [serverId].
  final void Function(String serverId, String path)? onOpenFolderInNewTab;

  /// Optional external refresh pulse (kept for backward compatibility).
  final ValueListenable<int>? refreshTrigger;

  /// Optional shared [FocusScopeNode] so [DesktopShell] yields shortcuts when this pane has focus.
  final FocusScopeNode? focusScopeNode;

  /// Closes Split View.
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
  bool get _isLocal => _serverId == kLocalServerId;

  ServerConfig? _serverConfig(List<ServerConfig> servers, String serverId) {
    if (serverId == kLocalServerId) return null;
    for (final s in servers) {
      if (s.id == serverId) return s;
    }
    return null;
  }

  List<FileEntry> _visibleEntries(BrowserState state, String serverId) {
    Iterable<FileEntry> list = state.entries;
    if (serverId == kLocalServerId && !_showHiddenFiles && !state.isSearching) {
      list = list.where((e) => !e.name.startsWith('.'));
    }
    if (_localFilter.isEmpty) {
      return list is List<FileEntry> ? list : list.toList(growable: false);
    }
    final needle = _localFilter.toLowerCase();
    return list
        .where((e) => e.name.toLowerCase().contains(needle))
        .toList(growable: false);
  }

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
    final sameServer = serverId == currentSid;

    if (sameServer && currentState.hasLoaded) {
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
        if (_backStack.length > 64) {
          _backStack.removeAt(0);
        }
      }
    } else if (recordHistory && targetLoc != originLoc) {
      _backStack.add(originLoc);
      if (_backStack.length > 64) {
        _backStack.removeAt(0);
      }
      _forwardStack.clear();
    }
    setState(() {
      _localFilter = '';
      _searchCtrl.clear();
      _selectedPaths.clear();
      _selectionAnchorPath = null;
      _focusedIndex = null;
    });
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
    if (parent == null) return;
    _navigateToLocation(currentSid, parent);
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
    setState(() => _localFilter = '');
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
    final visible = _visibleEntries(state, serverId);
    final keys = HardwareKeyboard.instance.logicalKeysPressed;
    final isCtrl =
        keys.contains(LogicalKeyboardKey.controlLeft) ||
        keys.contains(LogicalKeyboardKey.controlRight) ||
        keys.contains(LogicalKeyboardKey.metaLeft) ||
        keys.contains(LogicalKeyboardKey.metaRight);
    final isShift =
        keys.contains(LogicalKeyboardKey.shiftLeft) ||
        keys.contains(LogicalKeyboardKey.shiftRight);
    final now = DateTime.now();

    if (isShift && _selectionAnchorPath != null) {
      final anchorIdx = visible.indexWhere(
        (e) => e.path == _selectionAnchorPath,
      );
      if (anchorIdx >= 0) {
        final start = anchorIdx < index ? anchorIdx : index;
        final end = anchorIdx > index ? anchorIdx : index;
        setState(() {
          if (!isCtrl) _selectedPaths.clear();
          for (var i = start; i <= end; i++) {
            _selectedPaths.add(visible[i].path);
          }
          _focusedIndex = index;
        });
        return;
      }
    }

    if (isCtrl) {
      setState(() {
        if (!_selectedPaths.remove(entry.path)) {
          _selectedPaths.add(entry.path);
        }
        _selectionAnchorPath = entry.path;
        _focusedIndex = index;
      });
      return;
    }

    final isDoubleClick =
        _lastTappedPath == entry.path &&
        _lastTapAt != null &&
        now.difference(_lastTapAt!).inMilliseconds <= kDesktopDoubleClickMs;
    if (isDoubleClick) {
      _lastTappedPath = null;
      _lastTapAt = null;
      _openEntry(entry);
      return;
    }
    _lastTappedPath = entry.path;
    _lastTapAt = now;

    setState(() {
      _selectedPaths
        ..clear()
        ..add(entry.path);
      _selectionAnchorPath = entry.path;
      _focusedIndex = index;
    });
  }

  void _stageToClipboard(List<FileEntry> targets, {required bool isCut}) {
    if (targets.isEmpty) return;
    ref
        .read(remoteClipboardProvider.notifier)
        .setEntries(
          serverId: _serverId,
          fallbackDir: ref.read(_secondaryPaneProvider).path,
          entries: targets,
          isCut: isCut,
        );
    final strings = ref.read(appStringsProvider);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isCut
                ? strings.l10n.cutItemSPressCtrl(targets.length)
                : strings.l10n.copiedItemSPressCtrl(targets.length),
          ),
        ),
      );
    }
  }

  void _showTransferOutcomeSnackBar({
    required String message,
    UndoableFileAction? undoAction,
  }) {
    if (!mounted) return;
    if (undoAction != null) {
      showUndoableActionSnackBar(
        context: context,
        ref: ref,
        message: message,
        action: undoAction,
      );
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _pasteClipboard() async {
    final undoNotifier = ref.read(desktopFileUndoProvider.notifier);
    final repo = ref.read(coreRepositoryProvider);
    final ok = await BrowserEntryActions.pasteClipboardWithConflictResolution(
      context,
      ref,
      dstServerIdOverride: _serverId,
      dstDirOverride: ref.read(_secondaryPaneProvider).path,
      openTransferDrawer: true,
      suppressSuccessToast: true,
      onTransferSucceeded:
          ({
            required srcServerId,
            required dstServerId,
            required dstDir,
            required isMove,
            required outcome,
          }) async {
            final undoAction = await recordUndoableDesktopTransferWith(
              undoNotifier: undoNotifier,
              repo: repo,
              srcServerId: srcServerId,
              dstServerId: dstServerId,
              dstDir: dstDir,
              isMove: isMove,
              outcome: outcome,
            );
            if (outcome.hasError || !mounted) return;
            final strings = ref.read(appStringsProvider);
            final crossSite = srcServerId != dstServerId;
            _showTransferOutcomeSnackBar(
              message: crossSite || outcome.queuedTasks > 0
                  ? strings.l10n.queuedItemSForTransfer(outcome.executedCount)
                  : isMove
                  ? strings.l10n.movedItemSHere(outcome.executedCount)
                  : strings.l10n.copiedItemSHere(outcome.executedCount),
              undoAction: undoAction,
            );
          },
    );
    if (ok && mounted) {
      await ref.read(_secondaryPaneProvider.notifier).refresh();
    }
  }

  Future<void> _promptNewFolder() async {
    final strings = ref.read(appStringsProvider);
    final undoNotifier = ref.read(desktopFileUndoProvider.notifier);
    final repo = ref.read(coreRepositoryProvider);
    final name = await showOrbisTextDialog(
      context: context,
      strings: strings,
      title: strings.newFolder,
      label: strings.l10n.folderName,
    );
    final trimmed = name?.trim() ?? '';
    if (trimmed.isEmpty || !mounted) return;
    final sid = _serverId;
    final parentDir = normalizeBoundaryPath(
      ref.read(_secondaryPaneProvider).path,
    );
    final paneNotifier = ref.read(_secondaryPaneProvider.notifier);
    var existedBefore = false;
    if (BrowserEntryActions.isSingleSegmentFolderName(trimmed)) {
      try {
        final hits = await repo.probeTransferConflicts(
          srcServerId: sid,
          srcDir: parentDir,
          dstServerId: sid,
          dstDir: parentDir,
          names: <String>[trimmed],
        );
        existedBefore = hits.isNotEmpty;
      } catch (_) {
        existedBefore = true;
      }
    }
    if (!mounted) return;
    final ok = await paneNotifier.createFolder(trimmed);
    if (ok) {
      if (!existedBefore &&
          BrowserEntryActions.isSingleSegmentFolderName(trimmed)) {
        final action = undoNotifier.recordCreateFolder(
          serverId: sid,
          parentDir: parentDir,
          folderName: trimmed,
        );
        if (mounted) {
          _showTransferOutcomeSnackBar(
            message: strings.l10n.createdFolderToast(trimmed),
            undoAction: action,
          );
        }
      } else {
        undoNotifier.notifyDirectoryMutation(
          serverId: sid,
          affectedDirs: <String>[parentDir],
        );
      }
    }
  }

  Future<void> _promptRename(FileEntry entry) async {
    final strings = ref.read(appStringsProvider);
    final undoNotifier = ref.read(desktopFileUndoProvider.notifier);
    final nextName = await showOrbisTextDialog(
      context: context,
      strings: strings,
      title: strings.rename,
      label: strings.l10n.newName,
      initial: entry.name,
    );
    final trimmed = nextName?.trim() ?? '';
    if (trimmed.isEmpty || trimmed == entry.name || !mounted) {
      return;
    }
    final sid = _serverId;
    final fallbackDir = ref.read(_secondaryPaneProvider).path;
    final rawParent = entry.path.isNotEmpty
        ? p.posix.dirname(entry.path)
        : fallbackDir;
    final parentDir = (rawParent.isEmpty || rawParent == '.')
        ? '/'
        : normalizeBoundaryPath(rawParent);
    final ok = await ref
        .read(_secondaryPaneProvider.notifier)
        .rename(entry, trimmed);
    if (ok) {
      final action = undoNotifier.recordRename(
        serverId: sid,
        parentDir: parentDir,
        oldName: entry.name,
        newName: trimmed,
      );
      if (mounted) {
        _showTransferOutcomeSnackBar(
          message: strings.l10n.renamedItemToast(trimmed),
          undoAction: action,
        );
      }
    }
  }

  Future<void> _confirmAndDelete(List<FileEntry> entries) async {
    if (entries.isEmpty) return;
    final sid = _serverId;
    final strings = ref.read(appStringsProvider);
    final undoNotifier = ref.read(desktopFileUndoProvider.notifier);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final confirmed = await confirmDeleteEntries(
      context: context,
      strings: strings,
      entries: entries,
      isLocal: _isLocal,
    );
    if (!confirmed || !mounted) return;
    final ok = await ref.read(_secondaryPaneProvider.notifier).delete(entries);
    if (ok) {
      undoNotifier.invalidateDeletedPaths(
        sid,
        entries.map((e) => e.path).toList(growable: false),
      );
      if (messenger != null && messenger.mounted) {
        messenger.hideCurrentSnackBar();
      }
      if (mounted) {
        _clearSelection();
      }
    }
  }

  Future<void> _promptMoveOrCopy(
    List<FileEntry> targets, {
    required bool isCopy,
  }) async {
    if (targets.isEmpty) return;
    final undoNotifier = ref.read(desktopFileUndoProvider.notifier);
    final repo = ref.read(coreRepositoryProvider);
    await BrowserEntryActions.promptMoveOrCopy(
      context,
      ref,
      targets: targets,
      isCopy: isCopy,
      srcServerIdOverride: _serverId,
      srcDirOverride: ref.read(_secondaryPaneProvider).path,
      openTransferDrawer: true,
      suppressSuccessToast: true,
      onCompleted: () {
        if (mounted) {
          _clearSelection();
          unawaited(ref.read(_secondaryPaneProvider.notifier).refresh());
        }
      },
      onTransferSucceeded:
          ({
            required srcServerId,
            required dstServerId,
            required dstServerName,
            required dstDir,
            required isMove,
            required outcome,
          }) async {
            final undoAction = await recordUndoableDesktopTransferWith(
              undoNotifier: undoNotifier,
              repo: repo,
              srcServerId: srcServerId,
              dstServerId: dstServerId,
              dstDir: dstDir,
              isMove: isMove,
              outcome: outcome,
            );
            if (outcome.hasError || !mounted) return;
            final strings = ref.read(appStringsProvider);
            _showTransferOutcomeSnackBar(
              message: outcome.queuedTasks > 0
                  ? strings.l10n.queuedTransferS(
                      outcome.queuedTasks,
                      dstServerName,
                    )
                  : isMove
                  ? strings.l10n.movedItemSTo(
                      outcome.executedCount,
                      dstServerName,
                      dstDir,
                    )
                  : strings.l10n.copiedItemSTo(
                      outcome.executedCount,
                      dstServerName,
                      dstDir,
                    ),
              undoAction: undoAction,
            );
          },
    );
  }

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

  DesktopDropDecision _evaluateSecondaryDrop(
    DesktopDragPayload payload,
    String dstDir,
  ) {
    final dstSid = _serverId;
    if (dstSid == kLocalOpenListServerId &&
        !ref.read(localOpenListProvider).isRunning) {
      return const DesktopDropDecision(
        accepted: false,
        isMove: false,
        reason: 'offline',
      );
    }
    if (isWindowsVirtualLocalRoot(serverId: dstSid, path: dstDir)) {
      return const DesktopDropDecision(
        accepted: false,
        isMove: false,
        reason: 'readonly',
      );
    }
    final srcPerms = ref.read(
      paneDirectoryPermissionsProvider(payload.sourcePane),
    );
    final AccountPermissions dstPerms = dstSid == kLocalServerId
        ? (ref
                  .read(
                    pathPermissionsProvider((
                      serverId: kLocalServerId,
                      path: dstDir,
                    )),
                  )
                  .value ??
              ref.read(_secondaryPermsProvider))
        : ref.read(_secondaryPermsProvider);
    return evaluateDesktopDrop(
      payload: payload,
      dstServerId: dstSid,
      dstDir: dstDir,
      srcPerms: srcPerms,
      dstPerms: dstPerms,
      localRoots: ref.read(localRootsProvider),
      isAndroid: ref.read(isAndroidHostProvider),
      copyModifierPressed: isDesktopCopyModifierPressed(
        platform: Theme.of(context).platform,
      ),
    );
  }

  Future<void> _handleDropIntoSecondary(
    DesktopDragPayload payload,
    String dstDir, {
    required bool isMove,
  }) async {
    final dstSid = _serverId;
    if (payload.entries.isEmpty) return;
    final grouped = BrowserEntryActions.groupEntriesByParentDir(
      payload.entries,
      fallbackDir: payload.fallbackSrcDir,
    );
    final actionableEntries = <String, List<String>>{
      for (final g in grouped.entries)
        if (!(payload.srcServerId == dstSid &&
            isMove &&
            normalizeBoundaryPath(g.key) == normalizeBoundaryPath(dstDir)))
          g.key: g.value,
    };
    if (actionableEntries.isEmpty || !mounted) return;
    final undoNotifier = ref.read(desktopFileUndoProvider.notifier);
    final repo = ref.read(coreRepositoryProvider);
    final outcome =
        await BrowserEntryActions.transferGroupsWithConflictResolution(
          context,
          ref,
          srcServerId: payload.srcServerId,
          entriesByDir: actionableEntries,
          dstServerId: dstSid,
          dstDir: dstDir,
          isMove: isMove,
          openTransferDrawer: true,
        );
    if (outcome.cancelled) return;
    final undoAction = await recordUndoableDesktopTransferWith(
      undoNotifier: undoNotifier,
      repo: repo,
      srcServerId: payload.srcServerId,
      dstServerId: dstSid,
      dstDir: dstDir,
      isMove: isMove,
      outcome: outcome,
    );
    if (outcome.hasError) {
      if (outcome.executedCount > 0 &&
          payload.sourcePane == BrowserPaneId.secondary &&
          mounted) {
        _clearSelection();
      }
      return;
    }
    if (payload.sourcePane == BrowserPaneId.secondary && mounted) {
      _clearSelection();
    }
    if (!mounted) return;
    final strings = ref.read(appStringsProvider);
    if (outcome.executedCount == 0 && outcome.skippedCount > 0) {
      _showTransferOutcomeSnackBar(
        message: strings.l10n.conflictAllSkipped(outcome.skippedCount),
      );
      return;
    }
    if (outcome.executedCount > 0) {
      final fromSelf = payload.sourcePane == BrowserPaneId.secondary;
      _showTransferOutcomeSnackBar(
        message: outcome.queuedTasks > 0
            ? strings.l10n.queuedFileSForTransfer(outcome.queuedTasks)
            : isMove
            ? (fromSelf
                  ? strings.l10n.movedItemSHere(outcome.executedCount)
                  : strings.l10n.movedItemSToRight(outcome.executedCount))
            : (fromSelf
                  ? strings.l10n.copiedItemSHere(outcome.executedCount)
                  : strings.l10n.copiedItemSToRight(outcome.executedCount)),
        undoAction: undoAction,
      );
    }
  }

  Future<void> _copyStreamLink(FileEntry entry) async {
    final strings = ref.read(appStringsProvider);
    final url = await ref
        .read(coreRepositoryProvider)
        .resolvePlaybackUrl(serverId: _serverId, path: entry.path);
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(strings.l10n.copiedLocalProxyStreamUrl(entry.name)),
      ),
    );
  }

  Future<void> _showEntryContextMenu(
    BuildContext context,
    Offset globalPosition,
    FileEntry entry,
    AccountPermissions secondaryPerms, {
    required bool canCopyLeft,
    required bool canMoveLeft,
  }) async {
    _viewportFocus.requestFocus();
    _lastEntryMenuAt = DateTime.now();
    final sid = _serverId;
    final strings = ref.read(appStringsProvider);
    final action = await showDesktopEntryContextMenu(
      context: context,
      ref: ref,
      globalPosition: globalPosition,
      entry: entry,
      serverIdOverride: sid,
      permissionsOverride: secondaryPerms,
      showInspect: false,
      canCopyToOtherPane: canCopyLeft,
      canMoveToOtherPane: canMoveLeft,
      copyToOtherLabel: strings.l10n.copyToLeftPane,
      moveToOtherLabel: strings.l10n.moveToLeftPane,
    );
    if (!context.mounted || action == null) return;
    final state = ref.read(_secondaryPaneProvider);
    final selected = _selectedEntries(state, sid);
    final targets = selected.any((e) => e.path == entry.path)
        ? selected
        : <FileEntry>[entry];

    switch (action) {
      case 'open' || 'preview':
        _openEntry(entry);
      case 'open_external':
        await BrowserEntryActions.openExternally(
          context,
          ref,
          entry,
          serverIdOverride: sid,
          openTransferDrawerOnDownload: true,
        );
      case 'remote_copy':
        _stageToClipboard(targets, isCut: false);
      case 'remote_cut':
        _stageToClipboard(targets, isCut: true);
      case 'remote_paste':
        await _pasteClipboard();
      case 'remote_copy_to':
        await _promptMoveOrCopy(targets, isCopy: true);
      case 'remote_move':
        await _promptMoveOrCopy(targets, isCopy: false);
      case 'copy_to_other_pane':
        await _transferToLeft(targets, isMove: false);
      case 'move_to_other_pane':
        await _transferToLeft(targets, isMove: true);
      case 'download':
        await BrowserEntryActions.downloadEntries(
          context,
          ref,
          entries: targets,
          serverIdOverride: sid,
          fallbackSrcDir: state.path,
          openTransferDrawer: true,
        );
      case 'share_link':
        await showOrbisShareDialog(
          context: context,
          ref: ref,
          serverId: sid,
          entry: entry,
        );
      case 'copy_link':
        await _copyStreamLink(entry);
      case 'pin':
        ref
            .read(libraryProvider.notifier)
            .toggleFavorite(serverId: sid, entry: entry);
      case 'rename':
        await _promptRename(entry);
      case 'delete':
        await _confirmAndDelete(targets);
    }
  }

  Future<void> _showBlankContextMenu(
    BuildContext context,
    Offset globalPosition,
    AccountPermissions secondaryPerms,
  ) async {
    _viewportFocus.requestFocus();
    final last = _lastEntryMenuAt;
    if (last != null && DateTime.now().difference(last).inMilliseconds < 250) {
      return;
    }
    final sid = _serverId;
    final state = ref.read(_secondaryPaneProvider);
    final settings = ref.read(appSettingsProvider);
    final caps = PlatformCapabilities.resolve(
      formFactor: AppFormFactor.desktop,
      platform: Theme.of(context).platform,
    );
    final action = await showDesktopBlankContextMenu(
      context: context,
      ref: ref,
      globalPosition: globalPosition,
      viewMode: _viewMode,
      supportsUploadFolder: sid != kLocalServerId && !caps.isTouchPrimary,
      serverIdOverride: sid,
      permissionsOverride: secondaryPerms,
    );
    if (!context.mounted || action == null) return;
    switch (action) {
      case 'refresh':
        await ref.read(_secondaryPaneProvider.notifier).refresh();
      case 'remote_paste':
        await _pasteClipboard();
      case 'new_folder':
        await _promptNewFolder();
      case 'upload':
        await BrowserEntryActions.promptUpload(
          context,
          ref,
          currentDir: state.path,
          serverIdOverride: sid,
          allowManualPathFallback: true,
          openTransferDrawer: true,
        );
      case 'upload_folder':
        await BrowserEntryActions.promptUploadFolder(
          context,
          ref,
          currentDir: state.path,
          serverIdOverride: sid,
          openTransferDrawer: true,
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
        _selectAll(state, sid);
    }
  }

  KeyEventResult _handlePaneKeyEvent(
    BuildContext context,
    KeyEvent event,
    BrowserState state,
    String serverId,
    AccountPermissions perms,
  ) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (ModalRoute.of(context)?.isCurrent == false) {
      return KeyEventResult.ignored;
    }
    final focusedWidget = FocusManager.instance.primaryFocus?.context?.widget;
    final editingText =
        _searchFocus.hasFocus ||
        focusedWidget is EditableText ||
        FocusManager.instance.primaryFocus?.context
                ?.findAncestorWidgetOfExactType<EditableText>() !=
            null;
    if (editingText) {
      if (event.logicalKey == LogicalKeyboardKey.escape &&
          _searchFocus.hasFocus) {
        unawaited(_clearSearchAndFilter());
        if (_narrowSearchExpanded) {
          setState(() => _narrowSearchExpanded = false);
        }
        _viewportFocus.requestFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    final shortcuts = ref.read(appSettingsProvider).shortcuts;
    bool hit(String id, String fallback) =>
        ShortcutMatcher.matchesEvent(event, shortcuts[id] ?? fallback);

    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (_selectedPaths.isNotEmpty) {
        _clearSelection();
        return KeyEventResult.handled;
      }
      if (_localFilter.isNotEmpty || state.isSearching) {
        unawaited(_clearSearchAndFilter());
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft &&
        HardwareKeyboard.instance.isAltPressed) {
      _goBack();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight &&
        HardwareKeyboard.instance.isAltPressed) {
      _goForward();
      return KeyEventResult.handled;
    }
    if (hit('refresh', 'F5')) {
      unawaited(ref.read(_secondaryPaneProvider.notifier).refresh());
      return KeyEventResult.handled;
    }
    if (hit('undo', 'Ctrl+Z')) {
      unawaited(executeDesktopUndoWithFeedback(context: context, ref: ref));
      return KeyEventResult.handled;
    }
    if (hit('redo', 'Ctrl+Y') || matchesDesktopRedoAlias(event, shortcuts)) {
      unawaited(executeDesktopRedoWithFeedback(context: context, ref: ref));
      return KeyEventResult.handled;
    }
    if (hit('focusSearch', 'Ctrl+F')) {
      if (!_narrowSearchExpanded) {
        setState(() => _narrowSearchExpanded = true);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _searchFocus.requestFocus();
        });
      } else {
        _searchFocus.requestFocus();
      }
      return KeyEventResult.handled;
    }
    if (hit('selectAll', 'Ctrl+A')) {
      _selectAll(state, serverId);
      return KeyEventResult.handled;
    }
    if (hit('copy', 'Ctrl+C') && _selectedPaths.isNotEmpty) {
      _stageToClipboard(_selectedEntries(state, serverId), isCut: false);
      return KeyEventResult.handled;
    }
    if (hit('cut', 'Ctrl+X') && _selectedPaths.isNotEmpty && perms.canMove) {
      _stageToClipboard(_selectedEntries(state, serverId), isCut: true);
      return KeyEventResult.handled;
    }
    if (hit('paste', 'Ctrl+V')) {
      final clip = ref.read(remoteClipboardProvider);
      if (canPasteRemoteClipboard(
        clip: clip,
        activeServerId: serverId,
        activePerms: perms,
      )) {
        unawaited(_pasteClipboard());
      }
      return KeyEventResult.handled;
    }
    if (hit('newFolder', 'Ctrl+Shift+N') && perms.canWrite) {
      unawaited(_promptNewFolder());
      return KeyEventResult.handled;
    }
    if (hit('rename', 'F2') && perms.canRename) {
      final picked = _selectedEntries(state, serverId);
      if (picked.length == 1) {
        unawaited(_promptRename(picked.first));
      }
      return KeyEventResult.handled;
    }
    if (hit('delete', 'Delete') && perms.canDelete) {
      final picked = _selectedEntries(state, serverId);
      if (picked.isNotEmpty) {
        unawaited(_confirmAndDelete(picked));
      }
      return KeyEventResult.handled;
    }
    if (hit('goUp', 'Backspace')) {
      _goUp();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _showGridSortMenu(
    BuildContext btnCtx,
    AppStrings strings,
    BrowserState state,
  ) async {
    final box = btnCtx.findRenderObject() as RenderBox?;
    final anchor = box == null
        ? const Offset(900, 92)
        : box.localToGlobal(Offset(box.size.width, box.size.height));
    final picked = await showOrbisFrostedMenu(
      context: context,
      anchorPosition: anchor,
      minWidth: 172,
      maxWidth: 220,
      alignRight: true,
      entries: <OrbisMenuEntry>[
        for (final (field, label, icon) in <(SortField, String, IconData)>[
          (SortField.name, strings.sortName, Icons.sort_by_alpha_rounded),
          (SortField.size, strings.sortSize, Icons.data_usage_rounded),
          (SortField.modifiedAt, strings.sortModified, Icons.schedule_rounded),
        ])
          OrbisMenuAction(
            OrbisMenuItem(
              id: field.name,
              label: label,
              icon: icon,
              checked: state.sortField == field,
              trailingHint: state.sortField == field
                  ? (state.ascending ? '↑' : '↓')
                  : null,
            ),
          ),
      ],
    );
    if (picked == null) return;
    for (final field in SortField.values) {
      if (field.name == picked) {
        ref.read(_secondaryPaneProvider.notifier).sortBy(field);
        break;
      }
    }
  }

  Future<void> _showPaneOverflowMenu(
    BuildContext btnCtx,
    AppStrings strings, {
    required String serverId,
    required BrowserState state,
    required AccountPermissions secondaryPerms,
    required bool isTouchPrimary,
  }) async {
    final isLocal = serverId == kLocalServerId;
    final box = btnCtx.findRenderObject() as RenderBox?;
    final anchor = box == null
        ? const Offset(900, 56)
        : box.localToGlobal(Offset(box.size.width, box.size.height));
    final entries = <OrbisMenuEntry>[
      if (isLocal)
        OrbisMenuAction(
          OrbisMenuItem(
            id: 'toggle_hidden',
            label: _showHiddenFiles
                ? strings.l10n.hideDotfiles
                : strings.l10n.showHiddenDotfiles,
            icon: _showHiddenFiles
                ? Icons.visibility_outlined
                : Icons.visibility_off_outlined,
          ),
        ),
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'toggle_view',
          label: _viewMode == DesktopViewMode.grid
              ? strings.switchToList
              : strings.switchToGrid,
          icon: _viewMode == DesktopViewMode.grid
              ? Icons.view_list_outlined
              : Icons.grid_view_outlined,
        ),
      ),
      if (!isLocal)
        OrbisMenuAction(
          OrbisMenuItem(
            id: 'upload',
            label: strings.uploadFile,
            icon: Icons.upload_file_outlined,
            enabled: secondaryPerms.canWrite,
          ),
        ),
      if (!isLocal && !isTouchPrimary)
        OrbisMenuAction(
          OrbisMenuItem(
            id: 'upload_folder',
            label: strings.l10n.uploadFolder,
            icon: Icons.drive_folder_upload_outlined,
            enabled: secondaryPerms.canWrite,
          ),
        ),
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'new_folder',
          label: strings.newFolder,
          icon: Icons.create_new_folder_outlined,
          enabled: secondaryPerms.canWrite,
        ),
      ),
    ];
    final picked = await showOrbisFrostedMenu(
      context: context,
      anchorPosition: anchor,
      minWidth: 184,
      maxWidth: 240,
      alignRight: true,
      entries: entries,
    );
    if (!mounted || picked == null) return;
    switch (picked) {
      case 'toggle_hidden':
        setState(() {
          _showHiddenFiles = !_showHiddenFiles;
          _pruneSelectionToVisible(state, serverId);
        });
      case 'toggle_view':
        setState(() {
          _viewMode = _viewMode == DesktopViewMode.details
              ? DesktopViewMode.grid
              : DesktopViewMode.details;
        });
      case 'upload':
        await BrowserEntryActions.promptUpload(
          context,
          ref,
          currentDir: state.path,
          serverIdOverride: serverId,
          allowManualPathFallback: true,
          openTransferDrawer: true,
        );
      case 'upload_folder':
        await BrowserEntryActions.promptUploadFolder(
          context,
          ref,
          currentDir: state.path,
          serverIdOverride: serverId,
          openTransferDrawer: true,
        );
      case 'new_folder':
        await _promptNewFolder();
    }
  }

  @override
  Widget build(BuildContext context) {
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
              if (_backStack.length > 64) {
                _backStack.removeAt(0);
              }
            }
          } else {
            _pendingHistoryNav = null;
            _backStack.add(tracked);
            if (_backStack.length > 64) {
              _backStack.removeAt(0);
            }
            _forwardStack.clear();
          }
          _lastTrackedLocation = nextLoc;
          _localFilter = '';
          _searchCtrl.clear();
          _selectedPaths.clear();
          _selectionAnchorPath = null;
          _focusedIndex = null;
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
    ref.listen<AsyncValue<List<ServerConfig>>>(serverListProvider, (
      previous,
      next,
    ) {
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

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appStringsProvider);
    final state = ref.watch(_secondaryPaneProvider);
    final notifier = ref.read(_secondaryPaneProvider.notifier);
    final serverId = ref.watch(secondaryPaneServerIdProvider) ?? kLocalServerId;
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
    final secondaryPerms = ref.watch(_secondaryPermsProvider);
    final primaryId = widget.primaryServerId;
    final primaryPerms = primaryId != null
        ? (ref
                  .watch(
                    pathPermissionsProvider((
                      serverId: primaryId,
                      path: widget.primaryPath,
                    )),
                  )
                  .value ??
              loadingReadOnlyPermissions)
        : loadingReadOnlyPermissions;
    final canCopyLeft =
        primaryId != null &&
        canAcceptTransferInto(
          srcServerId: serverId,
          dstServerId: primaryId,
          isMove: false,
          dstPerms: primaryPerms,
        );
    final canMoveLeft =
        primaryId != null &&
        secondaryPerms.canMove &&
        canAcceptTransferInto(
          srcServerId: serverId,
          dstServerId: primaryId,
          isMove: true,
          dstPerms: primaryPerms,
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
        ? strings.l10n.local
        : (activeCfg?.name ?? strings.l10n.home);
    final visible = _visibleEntries(state, serverId);
    final selected = _selectedEntries(state, serverId);
    final selectedBytes = selected.fold<int>(
      0,
      (sum, e) => sum + (e.isDir ? 0 : e.size),
    );
    final showLoadMore = _localFilter.isEmpty && state.hasMore;
    final effectiveTotal = state.total > state.entries.length
        ? state.total
        : state.entries.length;
    final effectiveState = !_initialized
        ? state.copyWith(isLoading: true)
        : state;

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
        onKeyEvent: (node, event) => _handlePaneKeyEvent(
          context,
          event,
          state,
          serverId,
          secondaryPerms,
        ),
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (event) {
            if (!_scopeNode.hasFocus) {
              _viewportFocus.requestFocus();
            }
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
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Row 1: Storage selector + quick creation & view controls
                Container(
                  height: 44,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  color: AppTheme.chromeSurface(context),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final compactActions = constraints.maxWidth < 390;
                      final showReadOnlyBadge =
                          secondaryPerms.isReadOnly &&
                          constraints.maxWidth >= 320;
                      return Row(
                        children: [
                          Expanded(
                            child: OrbisStorageSelector(
                              activeServerId: serverId,
                              isReadOnly: false,
                              compact: true,
                              expand: true,
                              onSelectServer: (nextId) {
                                final nextPath =
                                    nextId == kLocalServerId && roots.isNotEmpty
                                    ? roots.first.path
                                    : '/';
                                _navigateToLocation(nextId, nextPath);
                              },
                            ),
                          ),
                          if (showReadOnlyBadge) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: scheme.secondaryContainer.withValues(
                                  alpha: 0.72,
                                ),
                                borderRadius: BorderRadius.circular(
                                  AppTheme.radiusSm,
                                ),
                              ),
                              child: Text(
                                strings.l10n.readOnly,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.onSecondaryContainer,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 11,
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(width: 4),
                          if (compactActions)
                            Builder(
                              builder: (btnCtx) => IconButton(
                                tooltip: strings.l10n.more,
                                visualDensity: density,
                                iconSize: 17,
                                onPressed: () => unawaited(
                                  _showPaneOverflowMenu(
                                    btnCtx,
                                    strings,
                                    serverId: serverId,
                                    state: state,
                                    secondaryPerms: secondaryPerms,
                                    isTouchPrimary: caps.isTouchPrimary,
                                  ),
                                ),
                                icon: const Icon(Icons.more_horiz_rounded),
                              ),
                            )
                          else ...[
                            if (isLocal)
                              IconButton(
                                tooltip: _showHiddenFiles
                                    ? strings.l10n.hideDotfiles
                                    : strings.l10n.showHiddenDotfiles,
                                visualDensity: density,
                                iconSize: 17,
                                onPressed: () {
                                  setState(() {
                                    _showHiddenFiles = !_showHiddenFiles;
                                    _pruneSelectionToVisible(state, serverId);
                                  });
                                },
                                icon: Icon(
                                  _showHiddenFiles
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                  color: _showHiddenFiles
                                      ? scheme.primary
                                      : null,
                                ),
                              ),
                            IconButton(
                              tooltip: _viewMode == DesktopViewMode.grid
                                  ? strings.switchToList
                                  : strings.switchToGrid,
                              visualDensity: density,
                              iconSize: 17,
                              onPressed: () => setState(() {
                                _viewMode = _viewMode == DesktopViewMode.details
                                    ? DesktopViewMode.grid
                                    : DesktopViewMode.details;
                              }),
                              icon: Icon(
                                _viewMode == DesktopViewMode.grid
                                    ? Icons.view_list_outlined
                                    : Icons.grid_view_outlined,
                              ),
                            ),
                            if (!isLocal)
                              IconButton(
                                tooltip: secondaryPerms.canWrite
                                    ? strings.uploadFile
                                    : strings.l10n.readOnlyAccount,
                                visualDensity: density,
                                iconSize: 17,
                                onPressed: secondaryPerms.canWrite
                                    ? () => unawaited(
                                        BrowserEntryActions.promptUpload(
                                          context,
                                          ref,
                                          currentDir: state.path,
                                          serverIdOverride: serverId,
                                          allowManualPathFallback: true,
                                          openTransferDrawer: true,
                                        ),
                                      )
                                    : null,
                                icon: const Icon(Icons.upload_file_outlined),
                              ),
                            if (!isLocal && !caps.isTouchPrimary)
                              IconButton(
                                tooltip: secondaryPerms.canWrite
                                    ? strings.l10n.uploadFolder
                                    : strings.l10n.readOnlyAccount,
                                visualDensity: density,
                                iconSize: 17,
                                onPressed: secondaryPerms.canWrite
                                    ? () => unawaited(
                                        BrowserEntryActions.promptUploadFolder(
                                          context,
                                          ref,
                                          currentDir: state.path,
                                          serverIdOverride: serverId,
                                          openTransferDrawer: true,
                                        ),
                                      )
                                    : null,
                                icon: const Icon(
                                  Icons.drive_folder_upload_outlined,
                                ),
                              ),
                            IconButton(
                              tooltip: secondaryPerms.canWrite
                                  ? strings.newFolder
                                  : strings.l10n.readOnlyAccount2,
                              visualDensity: density,
                              iconSize: 17,
                              onPressed: secondaryPerms.canWrite
                                  ? () => unawaited(_promptNewFolder())
                                  : null,
                              icon: const Icon(
                                Icons.create_new_folder_outlined,
                              ),
                            ),
                          ],
                          IconButton(
                            tooltip: strings.l10n.closeSplitView2,
                            visualDensity: density,
                            iconSize: 16,
                            onPressed: widget.onClose,
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ],
                      );
                    },
                  ),
                ),
                const Divider(height: 1),

                // Row 2: Back / Forward / Up + Editable Breadcrumb + Filter/Search + Sort
                Container(
                  height: 44,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  color: AppTheme.chromeSurface(context),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final narrowBar = constraints.maxWidth < 410;
                      final showNarrowSearchOnly =
                          narrowBar &&
                          (_narrowSearchExpanded ||
                              state.isSearching ||
                              _localFilter.isNotEmpty);
                      final searchField = TextField(
                        controller: _searchCtrl,
                        focusNode: _searchFocus,
                        style: theme.textTheme.bodySmall,
                        decoration: InputDecoration(
                          hintText: supportsDeepSearch
                              ? strings.l10n.filterPageEnterToSearch
                              : strings.l10n.filterCurrentFolder,
                          prefixIcon: Icon(
                            state.isSearching
                                ? Icons.travel_explore
                                : Icons.search,
                            size: 15,
                            color: state.isSearching ? scheme.primary : null,
                          ),
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 2,
                          ),
                          suffixIcon:
                              (state.isSearching ||
                                  _localFilter.isNotEmpty ||
                                  showNarrowSearchOnly)
                              ? IconButton(
                                  tooltip: strings.l10n.clearSearch,
                                  iconSize: 15,
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () {
                                    unawaited(_clearSearchAndFilter());
                                    if (_narrowSearchExpanded) {
                                      setState(
                                        () => _narrowSearchExpanded = false,
                                      );
                                    }
                                  },
                                  icon: const Icon(Icons.close),
                                )
                              : null,
                        ),
                        onChanged: (val) => setState(() {
                          _localFilter = val.trim();
                          _pruneSelectionToVisible(state, serverId);
                        }),
                        onSubmitted: (query) {
                          if (supportsDeepSearch) {
                            setState(() => _localFilter = '');
                            unawaited(notifier.search(query));
                          }
                        },
                      );
                      if (showNarrowSearchOnly) {
                        return Row(
                          children: [
                            Expanded(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxHeight: 32,
                                ),
                                child: searchField,
                              ),
                            ),
                            Builder(
                              builder: (btnCtx) => IconButton(
                                tooltip: strings.l10n.sortOrderTooltip,
                                visualDensity: density,
                                iconSize: 17,
                                onPressed: () =>
                                    _showGridSortMenu(btnCtx, strings, state),
                                icon: const Icon(Icons.sort_rounded),
                              ),
                            ),
                          ],
                        );
                      }
                      return Row(
                        children: [
                          IconButton(
                            tooltip: strings.l10n.backAltLeft,
                            visualDensity: density,
                            iconSize: 17,
                            onPressed:
                                (_backStack.isNotEmpty || !atEffectiveRoot)
                                ? _goBack
                                : null,
                            icon: const Icon(Icons.arrow_back_rounded),
                          ),
                          if (!narrowBar)
                            IconButton(
                              tooltip: strings.l10n.forwardAltRight,
                              visualDensity: density,
                              iconSize: 17,
                              onPressed: _forwardStack.isNotEmpty
                                  ? _goForward
                                  : null,
                              icon: const Icon(Icons.arrow_forward_rounded),
                            ),
                          IconButton(
                            tooltip: strings.backToParent,
                            visualDensity: density,
                            iconSize: 17,
                            onPressed: atEffectiveRoot ? null : _goUp,
                            icon: const Icon(Icons.arrow_upward_rounded),
                          ),
                          Expanded(
                            flex: 3,
                            child: BreadcrumbBar(
                              path: state.path,
                              rootPath: effectiveRootPath,
                              rootLabel: rootCrumbLabel,
                              compact: true,
                              allowEdit: true,
                              onNavigate: (nextPath) =>
                                  _navigateToLocation(serverId, nextPath),
                              onRefresh: () => unawaited(notifier.refresh()),
                              crumbBuilder: (crumbCtx, targetPath, crumb) =>
                                  DesktopBreadcrumbDropTarget(
                                    dstServerId: serverId,
                                    targetPath: targetPath,
                                    evaluateDrop: (payload, dstDir) =>
                                        _evaluateSecondaryDrop(payload, dstDir),
                                    onAcceptDrop: (payload, dstDir, isMove) =>
                                        unawaited(
                                          _handleDropIntoSecondary(
                                            payload,
                                            dstDir,
                                            isMove: isMove,
                                          ),
                                        ),
                                    child: crumb,
                                  ),
                            ),
                          ),
                          if (narrowBar)
                            IconButton(
                              tooltip: strings.l10n.search2,
                              visualDensity: density,
                              iconSize: 17,
                              onPressed: () {
                                setState(() => _narrowSearchExpanded = true);
                                WidgetsBinding.instance.addPostFrameCallback((
                                  _,
                                ) {
                                  if (mounted) _searchFocus.requestFocus();
                                });
                              },
                              icon: const Icon(Icons.search),
                            )
                          else ...[
                            const SizedBox(width: 6),
                            Flexible(
                              flex: 2,
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 196,
                                  minWidth: 80,
                                  maxHeight: 32,
                                ),
                                child: searchField,
                              ),
                            ),
                          ],
                          Builder(
                            builder: (btnCtx) => IconButton(
                              tooltip: strings.l10n.sortOrderTooltip,
                              visualDensity: density,
                              iconSize: 17,
                              onPressed: () =>
                                  _showGridSortMenu(btnCtx, strings, state),
                              icon: const Icon(Icons.sort_rounded),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
                const Divider(height: 1),
                if (_initialized &&
                    state.hasLoaded &&
                    state.errorMessage != null)
                  BrowserErrorBanner(
                    paneId: BrowserPaneId.secondary,
                    rawError: state.errorMessage!,
                    requiresPassword: state.requiresPassword,
                    requires2fa: state.requires2fa,
                    currentPath: state.path,
                    failedTargetPath: state.pendingTargetPath,
                  ),

                // Main Content Area (shared DesktopFileViewport)
                Expanded(
                  child: DesktopFileViewport(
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
                    onGridTileExtentChanged: (next) =>
                        setState(() => _gridTileExtent = next),
                    showLoadMore: showLoadMore,
                    showInlineErrorState: true,
                    onRetry: () => unawaited(notifier.retryLastFailedTarget()),
                    onUnlockPassword: () => unawaited(_promptFolderPassword()),
                    onVerify2fa: () => unawaited(_promptTwoFactor()),
                    directoryPermissions: secondaryPerms,
                    onSort: notifier.sortBy,
                    onLoadMore: () => unawaited(notifier.loadMore()),
                    onItemTap: (index, entry) =>
                        _handleRowTap(state, serverId, index, entry),
                    onItemActivate: _openEntry,
                    onItemMiddleClick: (entry) {
                      if (!entry.isDir) return;
                      widget.onOpenFolderInNewTab?.call(_serverId, entry.path);
                    },
                    onItemContextMenu: (pos, entry) => unawaited(
                      _showEntryContextMenu(
                        context,
                        pos,
                        entry,
                        secondaryPerms,
                        canCopyLeft: canCopyLeft,
                        canMoveLeft: canMoveLeft,
                      ),
                    ),
                    onBlankContextMenu: (pos) => unawaited(
                      _showBlankContextMenu(context, pos, secondaryPerms),
                    ),
                    onKeyboardMoveFocus:
                        (nextIndex, {required bool extendSelection}) {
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
                        _handleDropIntoSecondary(
                          payload,
                          dstDir,
                          isMove: isMove,
                        ),
                  ),
                ),

                // Contextual bottom selection action bar (aligned with Primary Pane)
                if (selected.isNotEmpty) ...[
                  const Divider(height: 1),
                  DesktopSelectionBar(
                    selected: selected,
                    isLocalOverride: isLocal,
                    canRename: secondaryPerms.canRename,
                    canMove: secondaryPerms.canMove,
                    canDelete: secondaryPerms.canDelete,
                    onCopy: () => _stageToClipboard(selected, isCut: false),
                    onCopyTo: () =>
                        unawaited(_promptMoveOrCopy(selected, isCopy: true)),
                    onCut: () => _stageToClipboard(selected, isCut: true),
                    onMoveTo: () =>
                        unawaited(_promptMoveOrCopy(selected, isCopy: false)),
                    onCopyToSplit: canCopyLeft
                        ? () => unawaited(
                            _transferToLeft(selected, isMove: false),
                          )
                        : null,
                    onMoveToSplit: canMoveLeft
                        ? () =>
                              unawaited(_transferToLeft(selected, isMove: true))
                        : null,
                    copyToSplitLabel: strings.l10n.copyLeft,
                    moveToSplitLabel: strings.l10n.moveLeft,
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
                    onRename: (entry) => unawaited(_promptRename(entry)),
                    onDelete: () => unawaited(_confirmAndDelete(selected)),
                    onClear: _clearSelection,
                  ),
                ],

                // Compact status footer
                const Divider(height: 1),
                Container(
                  height: 32,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  color: AppTheme.chromeSurface(context),
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          effectiveTotal > state.entries.length
                              ? strings.l10n.loadedOf(
                                  state.entries.length,
                                  effectiveTotal,
                                )
                              : strings.l10n.items(visible.length),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if (selected.isNotEmpty) ...[
                        const SizedBox(width: 10),
                        Flexible(
                          child: Text(
                            strings.l10n.selected2(
                              selected.length,
                              selectedBytes > 0
                                  ? ' (${formatFileSize(selectedBytes)})'
                                  : '',
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ],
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
