import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/platform/shortcut_matcher.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_chrome_widgets.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_context_menus.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/widgets/breadcrumb_bar.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/folder_password_dialog.dart';
import 'package:orbis/features/browser/widgets/openlist_2fa_dialog.dart';
import 'package:orbis/features/browser/widgets/orbis_dialogs.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/features/browser/widgets/orbis_share_dialog.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;

/// Full-featured second file pane for Desktop Split View, aligned with the
/// primary Explorer pane:
/// - Independent Back/Forward navigation history (including Mouse X1/X2)
/// - Editable [BreadcrumbBar], instant local filter & Enter server/local search
/// - Details table ([DesktopSortHeader]) + Thumbnail Grid toggle + 200-item pagination
/// - Full mouse/keyboard multi-select (`Click`, `Double-Click`, `Ctrl+Click`,
///   `Shift+Click`, `Ctrl+A`, `Esc`) strictly scoped to visible entries
/// - Direct cross-server file preview without mutating the primary pane's site
/// - Complete row & blank-area context menus, New Folder, Upload File/Folder,
///   Rename, Delete, Download, Share Link, Favorites, shared Clipboard (`Ctrl+C/X/V`),
///   interactive conflict resolution, and symmetrical Left ↔ Right transfers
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

  /// Optional external refresh pulse triggered after Primary -> Secondary transfers.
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
  final FocusNode _paneFocus = FocusNode(debugLabel: 'desktop-split-pane');
  final FocusNode _searchFocus = FocusNode(debugLabel: 'desktop-split-search');
  late final FocusScopeNode _ownedScope;
  FocusScopeNode get _scopeNode => widget.focusScopeNode ?? _ownedScope;

  static const int _pageSize = 200;

  String _serverId = kLocalServerId;
  String _path = '/';
  List<FileEntry> _entries = const <FileEntry>[];
  int _total = 0;
  final Set<String> _selectedPaths = <String>{};
  String? _selectionAnchorPath;
  String? _lastTappedPath;
  DateTime? _lastTapAt;
  DateTime? _lastEntryMenuAt;

  SortField _sortField = SortField.name;
  bool _ascending = true;
  DesktopViewMode _viewMode = DesktopViewMode.details;
  double _gridTileExtent = 168;
  bool _showHiddenFiles = false;
  bool _hasPaneFocus = false;

  String _localFilter = '';
  bool _isSearching = false;
  String _searchKeyword = '';

  int _page = 1;
  bool _hasMore = false;
  bool _loading = true;
  bool _loadingMore = false;
  int _loadGeneration = 0;
  String? _error;
  bool _requiresPassword = false;
  bool _requires2fa = false;
  bool _twoFactorDialogOpen = false;
  bool _narrowSearchExpanded = false;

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
    if (widget.primaryServerId == kLocalServerId && servers.isNotEmpty) {
      _serverId = servers.first.id;
      _path = '/';
    } else {
      _serverId = kLocalServerId;
      _path = roots.isNotEmpty ? roots.first.path : '/';
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onLocationChanged(_serverId, _path);
    });
    _load();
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
    _paneFocus.dispose();
    _searchFocus.dispose();
    _ownedScope.dispose();
    super.dispose();
  }

  void _onExternalRefresh() {
    if (!mounted) return;
    unawaited(_load(refresh: true));
  }

  String get _sortKey => switch (_sortField) {
    SortField.name => 'name',
    SortField.size => 'size',
    SortField.modifiedAt => 'modified_at',
  };

  bool get _isLocal => _serverId == kLocalServerId;

  ServerConfig? _serverConfig(List<ServerConfig> servers) {
    if (_isLocal) return null;
    for (final s in servers) {
      if (s.id == _serverId) return s;
    }
    return null;
  }

  List<FileEntry> get _visibleEntries {
    Iterable<FileEntry> list = _entries;
    if (_isLocal && !_showHiddenFiles && !_isSearching) {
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

  List<FileEntry> get _selectedEntries {
    if (_selectedPaths.isEmpty) return const <FileEntry>[];
    return _visibleEntries
        .where((e) => _selectedPaths.contains(e.path))
        .toList(growable: false);
  }

  void _pruneSelectionToVisible() {
    if (_selectedPaths.isEmpty) return;
    final visibleSet = _visibleEntries.map((e) => e.path).toSet();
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

  void _selectAll() {
    final visible = _visibleEntries;
    setState(() {
      _selectedPaths
        ..clear()
        ..addAll(visible.map((e) => e.path));
    });
  }

  void _navigateToLocation(
    String serverId,
    String path, {
    bool recordHistory = true,
  }) {
    if (recordHistory && (serverId != _serverId || path != _path)) {
      _backStack.add((serverId: _serverId, path: _path));
      if (_backStack.length > 64) {
        _backStack.removeAt(0);
      }
      _forwardStack.clear();
    }
    setState(() {
      _serverId = serverId;
      _path = path;
      _localFilter = '';
      _isSearching = false;
      _searchKeyword = '';
      _searchCtrl.clear();
      _selectedPaths.clear();
      _selectionAnchorPath = null;
    });
    unawaited(_load());
  }

  void _goBack() {
    if (_backStack.isEmpty) {
      final atRoot = isAtEffectiveRootPath(
        serverId: _serverId,
        currentPath: _path,
        localRoots: ref.read(localRootsProvider),
        isAndroid: ref.read(isAndroidHostProvider),
      );
      if (!atRoot) _goUp();
      return;
    }
    final prev = _backStack.removeLast();
    _forwardStack.add((serverId: _serverId, path: _path));
    _navigateToLocation(prev.serverId, prev.path, recordHistory: false);
  }

  void _goForward() {
    if (_forwardStack.isEmpty) return;
    final next = _forwardStack.removeLast();
    _backStack.add((serverId: _serverId, path: _path));
    _navigateToLocation(next.serverId, next.path, recordHistory: false);
  }

  void _goUp() {
    final parent = resolveSafeParentPath(
      serverId: _serverId,
      currentPath: _path,
      localRoots: ref.read(localRootsProvider),
      isAndroid: ref.read(isAndroidHostProvider),
    );
    if (parent == null) return;
    _navigateToLocation(_serverId, parent);
  }

  Future<void> _load({bool refresh = false, String? password}) async {
    final gen = ++_loadGeneration;
    setState(() {
      _loading = true;
      _loadingMore = false;
      _hasMore = false;
      _page = 1;
      _error = null;
      _requiresPassword = false;
      _requires2fa = false;
      _isSearching = false;
      _searchKeyword = '';
      _selectedPaths.clear();
      _selectionAnchorPath = null;
    });
    try {
      final priorDirectThumbs = refresh
          ? <String>[
              for (final e in _entries)
                if (e.thumbUrl != null && e.thumbUrl!.isNotEmpty) e.thumbUrl!,
            ]
          : const <String>[];
      final page = await ref
          .read(coreRepositoryProvider)
          .listDirectory(
            serverId: _serverId,
            path: _path,
            page: 1,
            perPage: _pageSize,
            refresh: refresh,
            password: password,
          );
      if (!mounted || gen != _loadGeneration) return;
      final sorted = await ref
          .read(coreRepositoryProvider)
          .sortFileEntriesAsync(
            entries: page.entries,
            sortBy: _sortKey,
            ascending: _ascending,
            locale: ref.read(sortLocaleProvider),
          );
      if (!mounted || gen != _loadGeneration) return;
      setState(() {
        _entries = sorted;
        _total = page.total > sorted.length ? page.total : sorted.length;
        _path = page.path;
        _page = page.page;
        _hasMore = page.hasMore;
        _loading = false;
      });
      if (refresh) {
        ref
            .read(artworkCacheEpochProvider.notifier)
            .invalidate(
              serverId: _serverId,
              dirPrefix: _path,
              directUrls: <String>[
                ...priorDirectThumbs,
                for (final e in sorted)
                  if (e.thumbUrl != null && e.thumbUrl!.isNotEmpty) e.thumbUrl!,
              ],
            );
        ref.read(storageSpaceEpochProvider.notifier).bump(_serverId);
        if (_serverId == kLocalServerId) {
          ref.invalidate(localRootsProvider);
        }
      }
      widget.onLocationChanged(_serverId, _path);
    } catch (err) {
      if (!mounted || gen != _loadGeneration) return;
      final raw = err.toString();
      final needsPwd = raw.contains('[PASSWORD_REQUIRED]');
      final needs2fa = raw.contains('[TWO_FACTOR_REQUIRED]');
      final strings = ref.read(appStringsProvider);
      setState(() {
        _error = formatCoreError(err, strings);
        _requiresPassword = needsPwd;
        _requires2fa = needs2fa;
        _entries = const <FileEntry>[];
        _total = 0;
        _hasMore = false;
        _loading = false;
      });
      if (needs2fa) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_promptTwoFactor());
        });
      } else if (needsPwd) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_promptFolderPassword());
        });
      }
    }
  }

  Future<void> _silentReloadFromCache() async {
    final gen = _loadGeneration;
    final targetServerId = _serverId;
    final targetPath = _path;
    try {
      final page = await ref
          .read(coreRepositoryProvider)
          .listDirectory(
            serverId: targetServerId,
            path: targetPath,
            page: 1,
            perPage: _pageSize,
            refresh: false,
          );
      if (!mounted ||
          gen != _loadGeneration ||
          _serverId != targetServerId ||
          _path != targetPath ||
          _isSearching) {
        return;
      }
      final sorted = await ref
          .read(coreRepositoryProvider)
          .sortFileEntriesAsync(
            entries: page.entries,
            sortBy: _sortKey,
            ascending: _ascending,
            locale: ref.read(sortLocaleProvider),
          );
      if (!mounted ||
          gen != _loadGeneration ||
          _serverId != targetServerId ||
          _path != targetPath ||
          _isSearching) {
        return;
      }
      setState(() {
        _entries = sorted;
        _total = page.total > sorted.length ? page.total : sorted.length;
        _page = page.page;
        _hasMore = page.hasMore;
        _pruneSelectionToVisible();
      });
    } catch (_) {
      // Non-fatal background cache refresh.
    }
  }

  Future<void> _promptTwoFactor() async {
    if (_twoFactorDialogOpen || _isLocal) return;
    _twoFactorDialogOpen = true;
    try {
      final servers =
          ref.read(serverListProvider).value ?? const <ServerConfig>[];
      final cfg = _serverConfig(servers);
      final ok = await OpenList2faDialog.show(
        context,
        serverId: _serverId,
        siteName: cfg?.name ?? _serverId,
      );
      if (ok && mounted) {
        await _load(refresh: true);
      }
    } finally {
      _twoFactorDialogOpen = false;
    }
  }

  Future<void> _promptFolderPassword() async {
    final strings = ref.read(appStringsProvider);
    final pwd = await FolderPasswordDialog.show(
      context,
      path: _path,
      strings: strings,
    );
    if (pwd == null || pwd.isEmpty || !mounted) return;
    await _load(refresh: true, password: pwd);
  }

  Future<void> _runDeepSearch(String rawQuery) async {
    final keyword = rawQuery.trim();
    if (keyword.isEmpty) {
      await _clearSearchAndFilter();
      return;
    }
    final gen = ++_loadGeneration;
    setState(() {
      _loading = true;
      _loadingMore = false;
      _hasMore = false;
      _error = null;
      _isSearching = true;
      _searchKeyword = keyword;
      _localFilter = '';
      _selectedPaths.clear();
      _selectionAnchorPath = null;
    });
    try {
      final page = await ref
          .read(coreRepositoryProvider)
          .searchFiles(
            serverId: _serverId,
            parent: _path,
            keyword: keyword,
            page: 1,
            perPage: _pageSize,
          );
      if (!mounted || gen != _loadGeneration) return;
      final sorted = await ref
          .read(coreRepositoryProvider)
          .sortFileEntriesAsync(
            entries: page.entries,
            sortBy: _sortKey,
            ascending: _ascending,
            locale: ref.read(sortLocaleProvider),
          );
      if (!mounted || gen != _loadGeneration) return;
      setState(() {
        _entries = sorted;
        _total = page.total > sorted.length ? page.total : sorted.length;
        _page = page.page;
        _hasMore = page.hasMore;
        _loading = false;
      });
    } catch (err) {
      if (!mounted || gen != _loadGeneration) return;
      final raw = err.toString();
      final needs2fa = raw.contains('[TWO_FACTOR_REQUIRED]');
      final strings = ref.read(appStringsProvider);
      setState(() {
        _error = formatCoreError(err, strings);
        _requires2fa = needs2fa;
        _entries = const <FileEntry>[];
        _total = 0;
        _hasMore = false;
        _loading = false;
      });
      if (needs2fa) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_promptTwoFactor());
        });
      }
    }
  }

  Future<void> _clearSearchAndFilter() async {
    final wasSearching = _isSearching;
    _searchCtrl.clear();
    setState(() {
      _localFilter = '';
      _isSearching = false;
      _searchKeyword = '';
    });
    if (wasSearching) {
      await _load();
    }
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || !_hasMore) return;
    final gen = _loadGeneration;
    final nextPage = _page + 1;
    setState(() => _loadingMore = true);
    try {
      final page = _isSearching
          ? await ref
                .read(coreRepositoryProvider)
                .searchFiles(
                  serverId: _serverId,
                  parent: _path,
                  keyword: _searchKeyword,
                  page: nextPage,
                  perPage: _pageSize,
                )
          : await ref
                .read(coreRepositoryProvider)
                .listDirectory(
                  serverId: _serverId,
                  path: _path,
                  page: nextPage,
                  perPage: _pageSize,
                  refresh: false,
                );
      if (!mounted || gen != _loadGeneration) return;
      final seen = <String>{for (final e in _entries) e.path};
      final merged = <FileEntry>[
        ..._entries,
        for (final e in page.entries)
          if (seen.add(e.path)) e,
      ];
      final sorted = await ref
          .read(coreRepositoryProvider)
          .sortFileEntriesAsync(
            entries: merged,
            sortBy: _sortKey,
            ascending: _ascending,
            locale: ref.read(sortLocaleProvider),
          );
      if (!mounted || gen != _loadGeneration) return;
      setState(() {
        _entries = sorted;
        _total = page.total > sorted.length ? page.total : sorted.length;
        _page = page.page;
        _hasMore = page.hasMore && page.entries.isNotEmpty;
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted || gen != _loadGeneration) return;
      setState(() => _loadingMore = false);
    }
  }

  Future<void> _applySort(SortField field) async {
    final nextAsc = _sortField == field ? !_ascending : true;
    final gen = _loadGeneration;
    setState(() {
      _sortField = field;
      _ascending = nextAsc;
    });
    final sorted = await ref
        .read(coreRepositoryProvider)
        .sortFileEntriesAsync(
          entries: _entries,
          sortBy: _sortKey,
          ascending: nextAsc,
          locale: ref.read(sortLocaleProvider),
        );
    if (!mounted || gen != _loadGeneration) return;
    setState(() => _entries = sorted);
  }

  void _openEntry(FileEntry entry) {
    if (entry.isDir) {
      _navigateToLocation(_serverId, entry.path);
      return;
    }
    if (widget.onOpenEntry != null) {
      widget.onOpenEntry!(_serverId, entry);
      return;
    }
    BrowserEntryActions.openEntry(
      context,
      ref,
      entry,
      serverIdOverride: _serverId,
    );
  }

  void _handleRowTap(int index, FileEntry entry) {
    _paneFocus.requestFocus();
    final visible = _visibleEntries;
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
      });
      return;
    }

    final isDoubleClick =
        _lastTappedPath == entry.path &&
        _lastTapAt != null &&
        now.difference(_lastTapAt!).inMilliseconds <= 420;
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
    });
  }

  void _stageToClipboard(List<FileEntry> targets, {required bool isCut}) {
    if (targets.isEmpty) return;
    ref
        .read(remoteClipboardProvider.notifier)
        .setEntries(
          serverId: _serverId,
          fallbackDir: _path,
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

  Future<void> _pasteClipboard() async {
    final ok = await BrowserEntryActions.pasteClipboardWithConflictResolution(
      context,
      ref,
      dstServerIdOverride: _serverId,
      dstDirOverride: _path,
      openTransferDrawer: true,
    );
    if (ok && mounted) {
      await _load(refresh: true);
    }
  }

  Future<void> _promptNewFolder() async {
    final strings = ref.read(appStringsProvider);
    final name = await showOrbisTextDialog(
      context: context,
      strings: strings,
      title: strings.newFolder,
      label: strings.l10n.folderName,
    );
    if (name == null || name.isEmpty || !mounted) return;
    final fullPath = _path == '/' ? '/$name' : '$_path/$name';
    try {
      await ref
          .read(coreRepositoryProvider)
          .createFolder(serverId: _serverId, path: fullPath);
      if (mounted) await _load(refresh: true);
    } catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(formatCoreError(err, strings))));
    }
  }

  Future<void> _promptRename(FileEntry entry) async {
    final strings = ref.read(appStringsProvider);
    final nextName = await showOrbisTextDialog(
      context: context,
      strings: strings,
      title: strings.rename,
      label: strings.l10n.newName,
      initial: entry.name,
    );
    if (nextName == null ||
        nextName.isEmpty ||
        nextName == entry.name ||
        !mounted) {
      return;
    }
    try {
      await ref
          .read(coreRepositoryProvider)
          .renameItem(serverId: _serverId, path: entry.path, newName: nextName);
      if (mounted) await _load(refresh: true);
    } catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(formatCoreError(err, strings))));
    }
  }

  Future<void> _confirmAndDelete(List<FileEntry> entries) async {
    if (entries.isEmpty) return;
    final strings = ref.read(appStringsProvider);
    final confirmed = await confirmDeleteEntries(
      context: context,
      strings: strings,
      entries: entries,
      isLocal: _isLocal,
    );
    if (!confirmed || !mounted) return;
    final grouped = <String, List<String>>{};
    for (final entry in entries) {
      final rawParent = entry.path.isNotEmpty
          ? p.posix.dirname(entry.path)
          : _path;
      final parentDir = (rawParent.isEmpty || rawParent == '.')
          ? '/'
          : rawParent;
      grouped.putIfAbsent(parentDir, () => <String>[]).add(entry.name);
    }
    try {
      final repo = ref.read(coreRepositoryProvider);
      for (final group in grouped.entries) {
        await repo.deleteItems(
          serverId: _serverId,
          dirPath: group.key,
          names: group.value,
        );
      }
      _clearSelection();
      if (mounted) await _load(refresh: true);
    } catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(formatCoreError(err, strings))));
    }
  }

  Future<void> _promptMoveOrCopy(
    List<FileEntry> targets, {
    required bool isCopy,
  }) async {
    if (targets.isEmpty) return;
    await BrowserEntryActions.promptMoveOrCopy(
      context,
      ref,
      targets: targets,
      isCopy: isCopy,
      srcServerIdOverride: _serverId,
      srcDirOverride: _path,
      openTransferDrawer: true,
      onCompleted: () {
        if (mounted) {
          _clearSelection();
          unawaited(_load(refresh: true));
        }
      },
    );
  }

  Future<void> _transferToLeft(
    List<FileEntry> targets, {
    required bool isMove,
  }) async {
    if (targets.isEmpty) return;
    final grouped = BrowserEntryActions.groupEntriesByParentDir(
      targets,
      fallbackDir: _path,
    );
    var anyChanged = false;
    final batchTransfer = widget.onTransferGroupsToPrimary;
    if (batchTransfer != null) {
      if (!mounted) return;
      anyChanged = await batchTransfer(
        srcServerId: _serverId,
        entriesByDir: grouped,
        isMove: isMove,
      );
    } else {
      for (final group in grouped.entries) {
        if (!mounted) return;
        final changed = await widget.onTransferToPrimary(
          srcServerId: _serverId,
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
        await _load(refresh: true);
      }
    }
  }

  Future<void> _downloadEntries(List<FileEntry> entries) async {
    if (_isLocal || entries.isEmpty) return;
    final strings = ref.read(appStringsProvider);
    final dirs = entries.where((e) => e.isDir).toList(growable: false);
    final files = entries.where((e) => !e.isDir).toList(growable: false);
    if (dirs.isEmpty && files.length == 1) {
      final file = files.first;
      final defaultPath =
          '${Directory.systemTemp.path}${Platform.pathSeparator}${file.name}';
      final outcome = await NativeFileBridge.pickSaveFileOutcome(
        suggestedName: file.name,
        title: strings.l10n.saveFileAs,
      );
      if (outcome.status == NativePickerStatus.cancelled) return;
      var target = outcome.singlePath;
      if (outcome.status == NativePickerStatus.unavailable && mounted) {
        target = await showOrbisTextDialog(
          context: context,
          strings: strings,
          title: strings.l10n.saveFileTo,
          label: strings.l10n.destinationPath,
          initial: defaultPath,
        );
      }
      if (target == null || target.trim().isEmpty) return;
      await ref
          .read(transferListProvider.notifier)
          .enqueueDownload(
            serverId: _serverId,
            remotePath: file.path,
            localPath: target,
          );
      ref.read(transferDrawerProvider.notifier).setOpen(true);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(strings.l10n.queuedDownload(file.name, target))),
      );
      return;
    }

    final dirPath = await NativeFileBridge.pickDirectoryPath(
      title: strings.l10n.chooseDownloadFolder,
    );
    if (dirPath == null || dirPath.trim().isEmpty || !mounted) return;
    final grouped = BrowserEntryActions.groupEntriesByParentDir(
      entries,
      fallbackDir: _path,
    );
    if (!mounted) return;
    final outcome =
        await BrowserEntryActions.transferGroupsWithConflictResolution(
          context,
          ref,
          srcServerId: _serverId,
          entriesByDir: grouped,
          dstServerId: kLocalServerId,
          dstDir: BrowserEntryActions.localOsPathToVirtual(dirPath),
          isMove: false,
          openTransferDrawer: true,
        );
    if (outcome.cancelled || outcome.hasError) return;
    final executedCount = outcome.executedCount;
    final skippedCount = outcome.skippedCount;
    final queuedTasks = outcome.queuedTasks;
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          executedCount == 0 && skippedCount > 0
              ? strings.l10n.conflictAllSkipped(skippedCount)
              : strings.l10n.queuedFileSForDownload(
                  queuedTasks > 0 ? queuedTasks : executedCount,
                ),
        ),
      ),
    );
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
    _paneFocus.requestFocus();
    _lastEntryMenuAt = DateTime.now();
    final strings = ref.read(appStringsProvider);
    final action = await showDesktopEntryContextMenu(
      context: context,
      ref: ref,
      globalPosition: globalPosition,
      entry: entry,
      serverIdOverride: _serverId,
      permissionsOverride: secondaryPerms,
      showInspect: false,
      canCopyToOtherPane: canCopyLeft,
      canMoveToOtherPane: canMoveLeft,
      copyToOtherLabel: strings.l10n.copyToLeftPane,
      moveToOtherLabel: strings.l10n.moveToLeftPane,
    );
    if (!context.mounted || action == null) return;
    final selected = _selectedEntries;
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
          serverIdOverride: _serverId,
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
        await _downloadEntries(targets);
      case 'share_link':
        await showOrbisShareDialog(
          context: context,
          ref: ref,
          serverId: _serverId,
          entry: entry,
        );
      case 'copy_link':
        await _copyStreamLink(entry);
      case 'pin':
        ref
            .read(libraryProvider.notifier)
            .toggleFavorite(serverId: _serverId, entry: entry);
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
    _paneFocus.requestFocus();
    final last = _lastEntryMenuAt;
    if (last != null && DateTime.now().difference(last).inMilliseconds < 250) {
      return;
    }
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
      supportsUploadFolder: !_isLocal && !caps.isTouchPrimary,
      serverIdOverride: _serverId,
      permissionsOverride: secondaryPerms,
    );
    if (!context.mounted || action == null) return;
    switch (action) {
      case 'refresh':
        await _load(refresh: true);
      case 'remote_paste':
        await _pasteClipboard();
      case 'new_folder':
        await _promptNewFolder();
      case 'upload':
        await BrowserEntryActions.promptUpload(
          context,
          ref,
          currentDir: _path,
          serverIdOverride: _serverId,
          allowManualPathFallback: true,
          openTransferDrawer: true,
        );
      case 'upload_folder':
        await BrowserEntryActions.promptUploadFolder(
          context,
          ref,
          currentDir: _path,
          serverIdOverride: _serverId,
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
        _selectAll();
    }
  }

  KeyEventResult _handlePaneKeyEvent(
    BuildContext context,
    KeyEvent event,
    AccountPermissions perms,
  ) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final focusedWidget = FocusManager.instance.primaryFocus?.context?.widget;
    final editingText =
        _searchFocus.hasFocus ||
        focusedWidget is EditableText ||
        FocusManager.instance.primaryFocus?.context
                ?.findAncestorWidgetOfExactType<EditableText>() !=
            null;
    if (editingText) {
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        if (_searchFocus.hasFocus) {
          unawaited(_clearSearchAndFilter());
          if (_narrowSearchExpanded) {
            setState(() => _narrowSearchExpanded = false);
          }
          _paneFocus.requestFocus();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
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
      if (_localFilter.isNotEmpty || _isSearching) {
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
      unawaited(_load(refresh: true));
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
      _selectAll();
      return KeyEventResult.handled;
    }
    if (hit('copy', 'Ctrl+C') && _selectedPaths.isNotEmpty) {
      _stageToClipboard(_selectedEntries, isCut: false);
      return KeyEventResult.handled;
    }
    if (hit('cut', 'Ctrl+X') && _selectedPaths.isNotEmpty && perms.canMove) {
      _stageToClipboard(_selectedEntries, isCut: true);
      return KeyEventResult.handled;
    }
    if (hit('paste', 'Ctrl+V')) {
      final clip = ref.read(remoteClipboardProvider);
      if (canPasteRemoteClipboard(
        clip: clip,
        activeServerId: _serverId,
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
      final picked = _selectedEntries;
      if (picked.length == 1) {
        unawaited(_promptRename(picked.first));
      }
      return KeyEventResult.handled;
    }
    if (hit('delete', 'Delete') && perms.canDelete) {
      final picked = _selectedEntries;
      if (picked.isNotEmpty) {
        unawaited(_confirmAndDelete(picked));
      }
      return KeyEventResult.handled;
    }
    if (hit('goUp', 'Backspace')) {
      _goUp();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      final primaryFocus = FocusManager.instance.primaryFocus;
      if (primaryFocus == _paneFocus || primaryFocus == null) {
        final picked = _selectedEntries;
        if (picked.length == 1) {
          _openEntry(picked.first);
          return KeyEventResult.handled;
        }
      }
    }
    return KeyEventResult.ignored;
  }

  Future<void> _showGridSortMenu(
    BuildContext btnCtx,
    AppStrings strings,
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
              checked: _sortField == field,
              trailingHint: _sortField == field
                  ? (_ascending ? '↑' : '↓')
                  : null,
            ),
          ),
      ],
    );
    if (picked == null) return;
    for (final field in SortField.values) {
      if (field.name == picked) {
        unawaited(_applySort(field));
        break;
      }
    }
  }

  Future<void> _showPaneOverflowMenu(
    BuildContext btnCtx,
    AppStrings strings, {
    required AccountPermissions secondaryPerms,
    required bool isTouchPrimary,
  }) async {
    final box = btnCtx.findRenderObject() as RenderBox?;
    final anchor = box == null
        ? const Offset(900, 56)
        : box.localToGlobal(Offset(box.size.width, box.size.height));
    final entries = <OrbisMenuEntry>[
      if (_isLocal)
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
      if (!_isLocal)
        OrbisMenuAction(
          OrbisMenuItem(
            id: 'upload',
            label: strings.uploadFile,
            icon: Icons.upload_file_outlined,
            enabled: secondaryPerms.canWrite,
          ),
        ),
      if (!_isLocal && !isTouchPrimary)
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
          _pruneSelectionToVisible();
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
          currentDir: _path,
          serverIdOverride: _serverId,
          allowManualPathFallback: true,
          openTransferDrawer: true,
        );
      case 'upload_folder':
        await BrowserEntryActions.promptUploadFolder(
          context,
          ref,
          currentDir: _path,
          serverIdOverride: _serverId,
          openTransferDrawer: true,
        );
      case 'new_folder':
        await _promptNewFolder();
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<DirUpdatedEvent>>(dirUpdatesStreamProvider, (
      previous,
      next,
    ) {
      final event = next.value;
      if (event == null) return;
      if (!_isSearching && event.serverId == _serverId && event.path == _path) {
        unawaited(_silentReloadFromCache());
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
      if (!_isLocal && !validIds.contains(_serverId)) {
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
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];
    final visibleRoots = ref.watch(visibleLocalRootsProvider);
    final roots = visibleRoots.isNotEmpty
        ? visibleRoots.map((e) => e.root).toList(growable: false)
        : ref.watch(localRootsProvider);
    final isAndroidHost = ref.watch(isAndroidHostProvider);
    final effectiveRootPath = resolveEffectiveRootPath(
      serverId: _serverId,
      currentPath: _path,
      localRoots: roots,
      isAndroid: isAndroidHost,
    );
    final atEffectiveRoot = isAtEffectiveRootPath(
      serverId: _serverId,
      currentPath: _path,
      localRoots: roots,
      isAndroid: isAndroidHost,
    );
    final secondaryPerms =
        ref
            .watch(pathPermissionsProvider((serverId: _serverId, path: _path)))
            .value ??
        loadingReadOnlyPermissions;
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
          srcServerId: _serverId,
          dstServerId: primaryId,
          isMove: false,
          dstPerms: primaryPerms,
        );
    final canMoveLeft =
        primaryId != null &&
        secondaryPerms.canMove &&
        canAcceptTransferInto(
          srcServerId: _serverId,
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
    final activeCfg = _serverConfig(servers);
    final supportsDeepSearch =
        _isLocal || activeCfg?.serverType == ServerType.openList;
    final rootCrumbLabel = _isLocal
        ? strings.l10n.local
        : (activeCfg?.name ?? strings.l10n.home);
    final visible = _visibleEntries;
    final selected = _selectedEntries;
    final selectedBytes = selected.fold<int>(
      0,
      (sum, e) => sum + (e.isDir ? 0 : e.size),
    );
    final showLoadMore = _localFilter.isEmpty && _hasMore;

    return FocusScope(
      node: _scopeNode,
      onFocusChange: (focused) {
        if (_hasPaneFocus != focused && mounted) {
          setState(() => _hasPaneFocus = focused);
        }
      },
      child: Focus(
        focusNode: _paneFocus,
        skipTraversal: true,
        onKeyEvent: (node, event) =>
            _handlePaneKeyEvent(context, event, secondaryPerms),
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (event) {
            if (!_scopeNode.hasFocus) {
              _paneFocus.requestFocus();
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
                      color: scheme.primary.withValues(alpha: 0.45),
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
                              activeServerId: _serverId,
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
                                    secondaryPerms: secondaryPerms,
                                    isTouchPrimary: caps.isTouchPrimary,
                                  ),
                                ),
                                icon: const Icon(Icons.more_horiz_rounded),
                              ),
                            )
                          else ...[
                            if (_isLocal)
                              IconButton(
                                tooltip: _showHiddenFiles
                                    ? strings.l10n.hideDotfiles
                                    : strings.l10n.showHiddenDotfiles,
                                visualDensity: density,
                                iconSize: 17,
                                onPressed: () {
                                  setState(() {
                                    _showHiddenFiles = !_showHiddenFiles;
                                    _pruneSelectionToVisible();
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
                            if (!_isLocal)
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
                                          currentDir: _path,
                                          serverIdOverride: _serverId,
                                          allowManualPathFallback: true,
                                          openTransferDrawer: true,
                                        ),
                                      )
                                    : null,
                                icon: const Icon(Icons.upload_file_outlined),
                              ),
                            if (!_isLocal && !caps.isTouchPrimary)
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
                                          currentDir: _path,
                                          serverIdOverride: _serverId,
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
                              _isSearching ||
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
                            _isSearching ? Icons.travel_explore : Icons.search,
                            size: 15,
                            color: _isSearching ? scheme.primary : null,
                          ),
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 2,
                          ),
                          suffixIcon:
                              (_isSearching ||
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
                          _pruneSelectionToVisible();
                        }),
                        onSubmitted: (query) {
                          if (supportsDeepSearch) {
                            unawaited(_runDeepSearch(query));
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
                                    _showGridSortMenu(btnCtx, strings),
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
                              path: _path,
                              rootPath: effectiveRootPath,
                              rootLabel: rootCrumbLabel,
                              compact: true,
                              allowEdit: true,
                              onNavigate: (nextPath) =>
                                  _navigateToLocation(_serverId, nextPath),
                              onRefresh: () => _load(refresh: true),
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
                                  _showGridSortMenu(btnCtx, strings),
                              icon: const Icon(Icons.sort_rounded),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
                const Divider(height: 1),

                // Main Content Area
                Expanded(
                  child: _loading
                      ? const Center(child: CircularProgressIndicator())
                      : _error != null
                      ? Center(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  _error!,
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: scheme.error,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  alignment: WrapAlignment.center,
                                  children: [
                                    if (_requires2fa)
                                      FilledButton.icon(
                                        onPressed: () =>
                                            unawaited(_promptTwoFactor()),
                                        icon: const Icon(
                                          Icons.verified_user_outlined,
                                          size: 16,
                                        ),
                                        label: Text(
                                          strings.l10n.verifyTwoFactorAction,
                                        ),
                                      ),
                                    if (_requiresPassword)
                                      FilledButton.icon(
                                        onPressed: () =>
                                            unawaited(_promptFolderPassword()),
                                        icon: const Icon(
                                          Icons.lock_open_rounded,
                                          size: 16,
                                        ),
                                        label: Text(strings.l10n.unlock),
                                      ),
                                    OutlinedButton.icon(
                                      onPressed: () =>
                                          unawaited(_load(refresh: true)),
                                      icon: const Icon(
                                        Icons.refresh_rounded,
                                        size: 16,
                                      ),
                                      label: Text(strings.l10n.retry),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        )
                      : LayoutBuilder(
                          builder: (context, constraints) {
                            final maxExtra = (constraints.maxWidth - 200).clamp(
                              140.0,
                              320.0,
                            );
                            final sizeW = (maxExtra * 0.42).clamp(64.0, 112.0);
                            final modW = (maxExtra * 0.58).clamp(96.0, 168.0);
                            return Column(
                              children: [
                                if (_viewMode == DesktopViewMode.details) ...[
                                  DesktopSortHeader(
                                    field: _sortField,
                                    ascending: _ascending,
                                    sizeWidth: sizeW,
                                    modifiedWidth: modW,
                                    onSort: (f) => unawaited(_applySort(f)),
                                  ),
                                  const Divider(height: 1),
                                ],
                                Expanded(
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.translucent,
                                    onSecondaryTapDown: (details) =>
                                        _showBlankContextMenu(
                                          context,
                                          details.globalPosition,
                                          secondaryPerms,
                                        ),
                                    child: visible.isEmpty
                                        ? Center(
                                            child: Text(
                                              strings.emptyFolder,
                                              style: theme.textTheme.bodyMedium
                                                  ?.copyWith(
                                                    color:
                                                        scheme.onSurfaceVariant,
                                                  ),
                                            ),
                                          )
                                        : _viewMode == DesktopViewMode.details
                                        ? _buildDetailsList(
                                            visible,
                                            strings: strings,
                                            secondaryPerms: secondaryPerms,
                                            canCopyLeft: canCopyLeft,
                                            canMoveLeft: canMoveLeft,
                                            sizeColW: sizeW,
                                            modColW: modW,
                                            showLoadMore: showLoadMore,
                                            touchFriendly: caps.isTouchPrimary,
                                          )
                                        : _buildGridView(
                                            visible,
                                            strings: strings,
                                            secondaryPerms: secondaryPerms,
                                            canCopyLeft: canCopyLeft,
                                            canMoveLeft: canMoveLeft,
                                            showLoadMore: showLoadMore,
                                          ),
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                ),

                // Contextual bottom selection action bar (aligned with Primary Pane)
                if (selected.isNotEmpty) ...[
                  const Divider(height: 1),
                  DesktopSelectionBar(
                    selected: selected,
                    isLocalOverride: _isLocal,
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
                    onDownload: () => unawaited(_downloadEntries(selected)),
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
                          _total > _entries.length
                              ? strings.l10n.loadedOf(_entries.length, _total)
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

  Widget _buildDetailsList(
    List<FileEntry> visible, {
    required AppStrings strings,
    required AccountPermissions secondaryPerms,
    required bool canCopyLeft,
    required bool canMoveLeft,
    required double sizeColW,
    required double modColW,
    required bool showLoadMore,
    required bool touchFriendly,
  }) {
    final rowExtent = (touchFriendly ? 50.0 : AppTheme.desktopRowHeight) + 4.0;
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (showLoadMore &&
            !_loadingMore &&
            notification.metrics.extentAfter < 500) {
          unawaited(_loadMore());
        }
        return false;
      },
      child: Scrollbar(
        controller: _scrollController,
        interactive: true,
        child: ListView.builder(
          controller: _scrollController,
          padding: const EdgeInsets.symmetric(vertical: 4),
          itemCount: visible.length + (showLoadMore ? 1 : 0),
          itemExtent: rowExtent,
          itemBuilder: (ctx, idx) {
            if (idx >= visible.length) {
              return DesktopLoadMoreRow(
                isLoading: _loadingMore,
                onLoadMore: () => unawaited(_loadMore()),
              );
            }
            final entry = visible[idx];
            final isSelected = _selectedPaths.contains(entry.path);
            return GestureDetector(
              onSecondaryTapDown: (details) => _showEntryContextMenu(
                context,
                details.globalPosition,
                entry,
                secondaryPerms,
                canCopyLeft: canCopyLeft,
                canMoveLeft: canMoveLeft,
              ),
              child: FileListTile(
                entry: entry,
                strings: strings,
                tabular: true,
                touchFriendly: touchFriendly,
                sizeColumnWidth: sizeColW,
                modifiedColumnWidth: modColW,
                selected: isSelected,
                onTap: () => _handleRowTap(idx, entry),
                onActivate: () => _openEntry(entry),
                onMorePressed: (pos) => _showEntryContextMenu(
                  context,
                  pos,
                  entry,
                  secondaryPerms,
                  canCopyLeft: canCopyLeft,
                  canMoveLeft: canMoveLeft,
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildGridView(
    List<FileEntry> visible, {
    required AppStrings strings,
    required AccountPermissions secondaryPerms,
    required bool canCopyLeft,
    required bool canMoveLeft,
    required bool showLoadMore,
  }) {
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (showLoadMore &&
            !_loadingMore &&
            notification.metrics.extentAfter < 600) {
          unawaited(_loadMore());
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
                      128,
                      248,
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
            padding: const EdgeInsets.all(12),
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: _gridTileExtent,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 0.72,
            ),
            itemCount: visible.length + (showLoadMore ? 1 : 0),
            itemBuilder: (context, index) {
              if (index >= visible.length) {
                return Center(
                  child: _loadingMore
                      ? const CircularProgressIndicator(strokeWidth: 2)
                      : OutlinedButton.icon(
                          onPressed: () => unawaited(_loadMore()),
                          icon: const Icon(Icons.expand_more_rounded, size: 18),
                          label: Text(strings.l10n.loadMore),
                        ),
                );
              }
              final entry = visible[index];
              final isSelected = _selectedPaths.contains(entry.path);
              return DesktopGridFileCard(
                entry: entry,
                serverId: _serverId,
                selected: isSelected,
                onTap: () => _handleRowTap(index, entry),
                onSecondaryTapDown: (details) => _showEntryContextMenu(
                  context,
                  details.globalPosition,
                  entry,
                  secondaryPerms,
                  canCopyLeft: canCopyLeft,
                  canMoveLeft: canMoveLeft,
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
