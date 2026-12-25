import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/offline_download_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/controllers/file_undo_controller.dart';
import 'package:orbis/features/browser/controllers/inbound_share_coordinator.dart';
import 'package:orbis/features/browser/shells/mobile/mobile_browser_body.dart';
import 'package:orbis/features/browser/shells/mobile/mobile_entry_coordinator.dart';
import 'package:orbis/features/browser/shells/mobile/mobile_sheets.dart';
import 'package:orbis/features/browser/shells/mobile/mobile_shell_app_bar.dart';
import 'package:orbis/features/browser/widgets/library_lists.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/features/settings/settings_page.dart';
import 'package:orbis/features/transfers/offline_download_dialog.dart';
import 'package:orbis/features/transfers/transfers_panel.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Native Mobile shell (`< 1080dp` on Android / iOS / compact tablets):
/// - True **Files Home** root inside the Files tab (Local Storage + Cloud Sites
///   with inline Edit, Delete, Drag-Reorder, Set as Startup, and capacity bars).
/// - `PopScope` edge-swipe back navigation (selection -> search -> parent dir
///   clamped to Android volume root -> Files Home -> double-back exit).
/// - Clean top bar with clickable Site Switcher Pill + Search + List/Grid + Sort.
/// - 4-tab bottom NavigationBar (`Files`, `Library`, `Transfers`, `Settings`);
///   tapping `Files` while browsing jumps straight back to Files Home.
class MobileShell extends ConsumerStatefulWidget {
  /// Creates the mobile shell.
  const MobileShell({this.onOpenEntry, super.key});

  /// Optional override callback when opening a file entry (used by adaptive host & tests).
  final void Function(FileEntry entry)? onOpenEntry;

  @override
  ConsumerState<MobileShell> createState() => _MobileShellState();
}

class _MobileShellState extends ConsumerState<MobileShell> {
  static const int _pageFiles = 0;
  static const int _pageFavorites = 1;
  static const int _pageHistory = 2;
  static const int _pageLocalTransfers = 3;
  static const int _pageCloudOffline = 4;
  static const int _pageSettings = 5;

  int _shellPage = _pageFiles;
  int _targetShellPage = _pageFiles;
  int _lastLibraryPage = _pageFavorites;
  int _lastTransfersPage = _pageLocalTransfers;
  late final PageController _shellPageController = PageController(
    initialPage: _pageFiles,
  );
  bool _searching = false;
  bool _inFilesHome = true;
  bool _reorderingSites = false;
  bool _startupResolved = false;
  bool _isPasting = false;

  int get _tabIndex => switch (_shellPage) {
    _pageFiles => 0,
    _pageFavorites || _pageHistory => 1,
    _pageLocalTransfers || _pageCloudOffline => 2,
    _ => 3,
  };

  final TextEditingController _searchController = TextEditingController();
  final Set<String> _selectedPaths = <String>{};
  final GlobalKey _sortBtnKey = GlobalKey();
  late final AppLifecycleListener _lifecycleListener;
  late final InboundShareCoordinator _inboundShareCoordinator;
  ModalRoute<Object?>? _modalRoute;
  DateTime? _lastBackAttempt;

  MobileEntryCoordinator get _coordinator => MobileEntryCoordinator(
    ref: ref,
    onOpenEntryOverride: widget.onOpenEntry,
    onEnteredDir: () => _exitSearchIfActive(reload: false),
    isMounted: () => mounted,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _modalRoute = ModalRoute.of(context);
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
    _lifecycleListener = AppLifecycleListener(
      onResume: () {
        if (!mounted) return;
        unawaited(ref.read(allFilesPermissionProvider.notifier).refresh());
      },
    );
    _inboundShareCoordinator = InboundShareCoordinator(
      ref: ref,
      contextProvider: () => context,
      isMounted: () => mounted,
    )..attach();
    _resolveInitialStartup();
  }

  void _resolveInitialStartup() {
    final settings = ref.read(appSettingsProvider);
    if (settings.startupLocationMode == StartupLocationMode.home) {
      _inFilesHome = true;
      _startupResolved = true;
      return;
    }
    final serversAsync = ref.read(serverListProvider);
    if (serversAsync.hasValue) {
      _applyStartupTarget(settings, serversAsync.value!, deferNavigation: true);
      return;
    }
    // Stay gracefully on Files Home until site list hydrates (or enter immediately if local).
    final targetId =
        settings.startupLocationMode == StartupLocationMode.specific
        ? settings.startupServerId
        : settings.lastActiveServerId;
    if (targetId == kLocalServerId) {
      _applyStartupTarget(
        settings,
        const <ServerConfig>[],
        deferNavigation: true,
      );
    }
  }

  void _applyStartupTarget(
    AppSettingsState settings,
    List<ServerConfig> servers, {
    bool deferNavigation = false,
  }) {
    if (_startupResolved) return;
    _startupResolved = true;
    if (settings.startupLocationMode == StartupLocationMode.home) {
      _inFilesHome = true;
      return;
    }
    final isAndroid = ref.read(isAndroidHostProvider);
    final roots = ref.read(localRootsProvider);
    final String? desiredServerId;
    final String desiredRawPath;
    if (settings.startupLocationMode == StartupLocationMode.specific) {
      desiredServerId = settings.startupServerId;
      desiredRawPath = settings.startupPath;
    } else {
      final savedServerId =
          ref.read(activeServerIdProvider) ?? settings.lastActiveServerId;
      final savedIsValid =
          savedServerId != null &&
          (savedServerId == kLocalServerId ||
              servers.any((s) => s.id == savedServerId));
      if (savedIsValid) {
        desiredServerId = savedServerId;
        desiredRawPath = settings.lastVisitedPath;
      } else if (servers.isNotEmpty) {
        desiredServerId = servers.first.id;
        desiredRawPath = '/';
      } else {
        desiredServerId = null;
        desiredRawPath = '/';
      }
    }

    if (desiredServerId == null ||
        (desiredServerId != kLocalServerId &&
            !servers.any((s) => s.id == desiredServerId))) {
      _inFilesHome = true;
      return;
    }

    var targetPath = normalizeBoundaryPath(desiredRawPath);
    if (desiredServerId == kLocalServerId &&
        isAndroid &&
        (targetPath == '/' ||
            targetPath == '/storage' ||
            targetPath == '/storage/emulated')) {
      targetPath = defaultRootPathForServer(
        serverId: kLocalServerId,
        localRoots: roots,
        isAndroid: true,
      );
    }
    final targetServerId = desiredServerId;
    _inFilesHome = false;
    void navigate() {
      if (!mounted) return;
      unawaited(
        ref
            .read(browserProvider.notifier)
            .openLocation(
              targetServerId,
              targetPath,
              replaceCurrentListing: true,
            ),
      );
    }

    if (deferNavigation) {
      WidgetsBinding.instance.addPostFrameCallback((_) => navigate());
    } else {
      navigate();
    }
  }

  void _exitSearchIfActive({bool reload = true}) {
    final wasSearching = _searching;
    final providerSearching = ref.read(browserProvider).isSearching;
    if (!wasSearching && !providerSearching) return;
    _searchController.clear();
    if (reload && providerSearching) {
      unawaited(ref.read(browserProvider.notifier).clearSearch());
    }
    if (wasSearching && mounted) {
      setState(() => _searching = false);
    }
  }

  void _goToShellPage(int page, {bool animateIfAdjacent = true}) {
    final prevTarget = _targetShellPage;
    final currentContinuous = _currentContinuousPage();
    _targetShellPage = page;
    if (page == _pageFavorites || page == _pageHistory) {
      _lastLibraryPage = page;
    } else if (page == _pageLocalTransfers || page == _pageCloudOffline) {
      _lastTransfersPage = page;
    }
    if (page != _pageFiles) {
      _exitSearchIfActive(reload: true);
    }
    setState(() {
      _shellPage = page;
      if (page != _pageFiles) {
        _selectedPaths.clear();
        _reorderingSites = false;
      }
    });
    if (page == _pageLocalTransfers || page == _pageCloudOffline) {
      final desiredSubTab = page == _pageCloudOffline ? 1 : 0;
      if (ref.read(transfersPanelTabProvider) != desiredSubTab) {
        ref.read(transfersPanelTabProvider.notifier).select(desiredSubTab);
      }
    }
    if (!_shellPageController.hasClients) return;
    if (prevTarget == page && (currentContinuous - page).abs() < 0.01) return;
    if (animateIfAdjacent &&
        (page - currentContinuous).abs() <= 1.01 &&
        !MediaQuery.disableAnimationsOf(context)) {
      unawaited(
        _shellPageController.animateToPage(
          page,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        ),
      );
    } else {
      _shellPageController.jumpToPage(page);
    }
  }

  void _onShellPageChanged(int index) {
    _targetShellPage = index;
    if (index == _pageFavorites || index == _pageHistory) {
      _lastLibraryPage = index;
    } else if (index == _pageLocalTransfers || index == _pageCloudOffline) {
      _lastTransfersPage = index;
    }
    if (index != _pageFiles) {
      _exitSearchIfActive(reload: true);
    }
    if (_shellPage != index) {
      setState(() {
        _shellPage = index;
        if (index != _pageFiles) {
          _selectedPaths.clear();
          _reorderingSites = false;
        }
      });
    }
    if (index == _pageLocalTransfers || index == _pageCloudOffline) {
      final desiredSubTab = index == _pageCloudOffline ? 1 : 0;
      if (ref.read(transfersPanelTabProvider) != desiredSubTab) {
        ref.read(transfersPanelTabProvider.notifier).select(desiredSubTab);
      }
    }
  }

  double _currentContinuousPage() {
    if (_shellPageController.hasClients &&
        _shellPageController.position.hasContentDimensions) {
      return _shellPageController.page ?? _shellPage.toDouble();
    }
    return _shellPage.toDouble();
  }

  void _returnToFilesHome() {
    if (_searching) {
      _searchController.clear();
      unawaited(ref.read(browserProvider.notifier).clearSearch());
    }
    setState(() {
      _searching = false;
      _selectedPaths.clear();
      _inFilesHome = true;
    });
    _goToShellPage(_pageFiles, animateIfAdjacent: false);
  }

  void _openLocalPath(String path) {
    final isAndroid = ref.read(isAndroidHostProvider);
    final roots = ref.read(localRootsProvider);
    var target = normalizeBoundaryPath(path);
    if (isAndroid &&
        (target == '/' ||
            target == '/storage' ||
            target == '/storage/emulated')) {
      target = defaultRootPathForServer(
        serverId: kLocalServerId,
        localRoots: roots,
        isAndroid: true,
      );
    }
    _searchController.clear();
    setState(() {
      _searching = false;
      _selectedPaths.clear();
      _reorderingSites = false;
      _inFilesHome = false;
    });
    _goToShellPage(_pageFiles, animateIfAdjacent: false);
    unawaited(
      ref
          .read(browserProvider.notifier)
          .openLocation(kLocalServerId, target, replaceCurrentListing: true),
    );
  }

  void _openServer(ServerConfig server) {
    _searchController.clear();
    setState(() {
      _searching = false;
      _selectedPaths.clear();
      _reorderingSites = false;
      _inFilesHome = false;
    });
    _goToShellPage(_pageFiles, animateIfAdjacent: false);
    unawaited(
      ref
          .read(browserProvider.notifier)
          .openLocation(server.id, '/', replaceCurrentListing: true),
    );
  }

  Future<void> _openAddSiteDialog() async {
    final added = await ServerFormDialog.show(context);
    if (!mounted || added == null) return;
    _openServer(added);
  }

  Future<void> _refreshHomeCapacities() async {
    ref.invalidate(localRootsAsyncProvider);
    final roots = await ref
        .read(localRootsAsyncProvider.future)
        .catchError((Object _) => ref.read(localRootsProvider));
    if (!mounted) return;
    final isAndroid = ref.read(isAndroidHostProvider);
    final primaryPath = defaultRootPathForServer(
      serverId: kLocalServerId,
      localRoots: roots,
      isAndroid: isAndroid,
    );
    final epoch = ref.read(storageSpaceEpochProvider.notifier);
    epoch.bump(kLocalServerId);
    final futures = <Future<Object?>>[
      ref
          .read(
            storageSpaceProvider((serverId: kLocalServerId, path: primaryPath))
                .future,
          )
          .catchError((Object _) => null),
    ];
    for (final r in roots) {
      if (r.kind == 'volume') {
        futures.add(
          ref
              .read(
                storageSpaceProvider((
                  serverId: kLocalServerId,
                  path: normalizeBoundaryPath(r.path),
                )).future,
              )
              .catchError((Object _) => null),
        );
      }
    }
    final servers =
        ref.read(serverListProvider).value ?? const <ServerConfig>[];
    for (final s in servers) {
      epoch.bump(s.id);
      futures.add(
        ref
            .read(storageSpaceProvider((serverId: s.id, path: '/')).future)
            .catchError((Object _) => null),
      );
    }
    try {
      await Future.wait(futures).timeout(const Duration(seconds: 6));
    } on TimeoutException catch (err) {
      debugPrint('Mobile home capacity refresh timed out: $err');
    } catch (err) {
      debugPrint('Mobile home capacity refresh skipped: $err');
    }
  }

  Offset? _anchorOfContext(
    BuildContext? anchorContext, {
    bool bottomRight = false,
    bool topRight = false,
  }) {
    final renderObject = anchorContext?.findRenderObject();
    if (renderObject is! RenderBox) return null;
    final topLeft = renderObject.localToGlobal(Offset.zero);
    if (topRight) return topLeft + Offset(renderObject.size.width, 0);
    if (bottomRight) {
      return topLeft +
          Offset(renderObject.size.width, renderObject.size.height);
    }
    return topLeft +
        Offset(renderObject.size.width / 2, renderObject.size.height);
  }

  Offset? _anchorOf(
    GlobalKey key, {
    bool bottomRight = false,
    bool topRight = false,
  }) => _anchorOfContext(
    key.currentContext,
    bottomRight: bottomRight,
    topRight: topRight,
  );

  @override
  void dispose() {
    _inboundShareCoordinator.dispose();
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    _lifecycleListener.dispose();
    _shellPageController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  bool _isAnyTextFieldFocused() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  bool _onHardwareKey(KeyEvent event) {
    if (!mounted || event is! KeyDownEvent) return false;
    if (_modalRoute?.isCurrent == false) return false;
    if (_isAnyTextFieldFocused()) return false;
    final activeServerId = ref.read(activeServerIdProvider);
    final isLocal = activeServerId == kLocalServerId;
    final hasActiveTarget = isLocal || ref.read(activeServerProvider) != null;
    final effectiveInHome = _inFilesHome || !hasActiveTarget;
    if (_tabIndex != 0 ||
        effectiveInHome ||
        _searching ||
        _reorderingSites ||
        _isPasting) {
      return false;
    }
    if (isLocal && !(ref.read(allFilesPermissionProvider).value ?? true)) {
      return false;
    }
    final kb = HardwareKeyboard.instance;
    final primaryMod = kb.isControlPressed || kb.isMetaPressed;
    if (!primaryMod || kb.isAltPressed) return false;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.keyZ && !kb.isShiftPressed) {
      unawaited(
        executeFileUndoWithFeedback(
          context: context,
          ref: ref,
          allowRedoOnUndo: true,
        ),
      );
      return true;
    }
    if ((key == LogicalKeyboardKey.keyY && !kb.isShiftPressed) ||
        (key == LogicalKeyboardKey.keyZ && kb.isShiftPressed)) {
      unawaited(executeFileRedoWithFeedback(context: context, ref: ref));
      return true;
    }
    return false;
  }

  void _handleSystemBack(bool didPop) {
    if (didPop) return;
    final state = ref.read(browserProvider);
    final notifier = ref.read(browserProvider.notifier);

    if (_tabIndex == 0 && _selectedPaths.isNotEmpty) {
      setState(_selectedPaths.clear);
      return;
    }
    if (_tabIndex == 0 && _searching) {
      _exitSearchIfActive(reload: true);
      return;
    }
    if (_tabIndex == 0 && !_inFilesHome) {
      final activeServerId = ref.read(activeServerIdProvider);
      final isLocal = activeServerId == kLocalServerId;
      final hasAllFiles = ref.read(allFilesPermissionProvider).value ?? true;
      if (isLocal && !hasAllFiles) {
        _returnToFilesHome();
        return;
      }
      final atEffectiveRoot = isAtEffectiveRootPath(
        serverId: activeServerId,
        currentPath: state.path,
        localRoots: ref.read(localRootsProvider),
        isAndroid: ref.read(isAndroidHostProvider),
      );
      if (!atEffectiveRoot) {
        unawaited(notifier.goUp());
        return;
      }
      _returnToFilesHome();
      return;
    }
    if (_tabIndex != 0) {
      _goToShellPage(_pageFiles, animateIfAdjacent: false);
      return;
    }
    if (_reorderingSites) {
      setState(() => _reorderingSites = false);
      return;
    }

    final now = DateTime.now();
    if (_lastBackAttempt != null &&
        now.difference(_lastBackAttempt!) < const Duration(seconds: 2)) {
      unawaited(SystemNavigator.pop());
      return;
    }
    _lastBackAttempt = now;
    final strings = ref.read(appLocalizationsProvider);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(strings.pressBackAgainToExit),
        ),
      );
  }

  Future<void> _pasteRemoteClipboardMobile() async {
    if (_isPasting) return;
    setState(() => _isPasting = true);
    try {
      await _coordinator.pasteRemoteClipboard(context);
    } finally {
      if (mounted) {
        setState(() => _isPasting = false);
      }
    }
  }

  void _registerListeners() {
    ref.listen<bool>(browserProvider.select((s) => s.requiresPassword), (
      prev,
      next,
    ) {
      if (next && prev != true && !_inFilesHome && _tabIndex == 0) {
        final targetPath = ref.read(browserProvider).effectiveErrorPath;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_inFilesHome && _tabIndex == 0) {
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
    });
    ref.listen<bool>(browserProvider.select((s) => s.requires2fa), (
      prev,
      next,
    ) {
      if (next && prev != true && !_inFilesHome && _tabIndex == 0) {
        final active = ref.read(activeServerProvider);
        if (active != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !_inFilesHome && _tabIndex == 0) {
              unawaited(
                BrowserEntryActions.promptOpenList2fa(
                  context,
                  ref,
                  serverId: active.id,
                  siteName: active.name,
                ),
              );
            }
          });
        }
      }
    });
    ref.listen<BrowserState>(browserProvider, (prev, next) {
      if (_searching &&
          ((prev?.isSearching == true && !next.isSearching) ||
              (prev != null && prev.path != next.path))) {
        _searchController.clear();
        setState(() => _searching = false);
      }
      if (_selectedPaths.isEmpty) return;
      if (prev != null &&
          (prev.path != next.path || prev.isSearching != next.isSearching)) {
        setState(_selectedPaths.clear);
        return;
      }
      final livePaths = next.entries.map((e) => e.path).toSet();
      if (_selectedPaths.any((path) => !livePaths.contains(path))) {
        setState(() => _selectedPaths.retainWhere(livePaths.contains));
      }
    });
    ref.listen<AsyncValue<List<ServerConfig>>>(serverListProvider, (
      prev,
      next,
    ) {
      final list = next.value;
      if (list != null && list.length <= 1 && _reorderingSites) {
        setState(() => _reorderingSites = false);
      }
      if (!_startupResolved && list != null) {
        final settings = ref.read(appSettingsProvider);
        setState(() => _applyStartupTarget(settings, list));
      }
    });
    ref.listen<int>(transfersPanelTabProvider, (prev, next) {
      final targetPage = next == 1 ? _pageCloudOffline : _pageLocalTransfers;
      _lastTransfersPage = targetPage;
      if (_tabIndex == 2 && _shellPage != targetPage) {
        _goToShellPage(targetPage);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    _registerListeners();
    final strings = ref.watch(appLocalizationsProvider);
    final state = ref.watch(browserProvider);
    final activeServerId = ref.watch(activeServerIdProvider);
    final isLocal = activeServerId == kLocalServerId;
    final activeServer = ref.watch(activeServerProvider);
    final perms = ref.watch(activeDirectoryPermissionsProvider);
    final offlineTools = ref.watch(activeOfflineToolsProvider);
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];
    final runningTransferCount = ref.watch(runningTransferCountProvider);
    final clip = ref.watch(remoteClipboardProvider);
    final selected = state.entries
        .where((e) => _selectedPaths.contains(e.path))
        .toList(growable: false);
    final hasActiveTarget = isLocal || activeServer != null;
    final effectiveInHome = _inFilesHome || !hasActiveTarget;
    final showPasteBar =
        _selectedPaths.isEmpty &&
        _tabIndex == 0 &&
        !effectiveInHome &&
        hasActiveTarget &&
        canPasteRemoteClipboard(
          clip: clip,
          activeServerId: activeServerId,
          activePerms: perms,
        );

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) => _handleSystemBack(didPop),
      child: Scaffold(
        extendBodyBehindAppBar: false,
        appBar: MobileShellAppBar(
          strings: strings,
          state: state,
          activeServer: activeServer,
          tabIndex: _tabIndex,
          isCloudOfflinePage: _shellPage == _pageCloudOffline,
          effectiveInHome: effectiveInHome,
          searching: _searching,
          selectedCount: _selectedPaths.length,
          searchController: _searchController,
          sortBtnKey: _sortBtnKey,
          onClearSelection: () => setState(_selectedPaths.clear),
          onSelectAll: () => setState(() {
            _selectedPaths.addAll(state.entries.map((e) => e.path));
          }),
          onStartSearch: () => setState(() => _searching = true),
          onExitSearch: () => _exitSearchIfActive(reload: true),
          onSelectServer: (_) {
            _exitSearchIfActive(reload: false);
            setState(() {
              _selectedPaths.clear();
              _inFilesHome = false;
            });
          },
          onAddSite: () => unawaited(_openAddSiteDialog()),
          resolveSortAnchor: () => _anchorOf(_sortBtnKey, bottomRight: true),
        ),
        floatingActionButton: _buildFab(
          context,
          strings: strings,
          state: state,
          activeServerId: activeServerId,
          isLocal: isLocal,
          hasActiveTarget: hasActiveTarget,
          effectiveInHome: effectiveInHome,
          showPasteBar: showPasteBar,
          perms: perms,
          offlineTools: offlineTools,
        ),
        body: AppTheme.micaBackdrop(
          context,
          child: _buildUnifiedShellPager(
            context,
            strings,
            state,
            servers,
            effectiveInHome: effectiveInHome,
          ),
        ),
        bottomNavigationBar: _buildBottomBar(
          strings: strings,
          state: state,
          selected: selected,
          clip: clip,
          showPasteBar: showPasteBar,
          effectiveInHome: effectiveInHome,
          runningTransferCount: runningTransferCount,
        ),
      ),
    );
  }

  Widget? _buildFab(
    BuildContext context, {
    required AppLocalizations strings,
    required BrowserState state,
    required String? activeServerId,
    required bool isLocal,
    required bool hasActiveTarget,
    required bool effectiveInHome,
    required bool showPasteBar,
    required AccountPermissions perms,
    required List<String> offlineTools,
  }) {
    final visible =
        _tabIndex == 0 &&
        hasActiveTarget &&
        !effectiveInHome &&
        _selectedPaths.isEmpty &&
        !showPasteBar &&
        (perms.canWrite || (perms.canOfflineDl && offlineTools.isNotEmpty));
    if (!visible) return null;

    return Builder(
      builder: (fabCtx) => DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          boxShadow: [
            BoxShadow(
              color: AppTheme.seed.withValues(alpha: 0.34),
              blurRadius: 16,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: FloatingActionButton(
          elevation: 0,
          highlightElevation: 0,
          backgroundColor: AppTheme.seed,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          tooltip: strings.createOrUpload,
          onPressed: () => unawaited(
            showMobileQuickCreateSheet(
              context: context,
              strings: strings,
              canWrite: perms.canWrite,
              canOfflineDownload: perms.canOfflineDl && offlineTools.isNotEmpty,
              anchorPosition: _anchorOfContext(fabCtx, topRight: true),
              onUpload: isLocal
                  ? null
                  : () => unawaited(_coordinator.promptUpload(context)),
              onOfflineDownload: () => unawaited(
                showOfflineDownloadDialog(
                  context: context,
                  ref: ref,
                  targetPath: state.path,
                  serverId: activeServerId,
                ),
              ),
              onNewFolder: () =>
                  unawaited(_coordinator.promptNewFolder(context, strings)),
            ),
          ),
          child: const Icon(Icons.add_rounded, size: 26),
        ),
      ),
    );
  }

  Widget _buildBottomBar({
    required AppLocalizations strings,
    required BrowserState state,
    required List<FileEntry> selected,
    required RemoteClipboardState? clip,
    required bool showPasteBar,
    required bool effectiveInHome,
    required int runningTransferCount,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_selectedPaths.isNotEmpty && _tabIndex == 0)
          MobileSelectionBar(
            strings: strings,
            state: state,
            selected: selected,
            onDownloadSelected: (files) =>
                _coordinator.downloadEntries(context, files),
            onClearSelection: () {
              if (mounted) setState(_selectedPaths.clear);
            },
          ),
        if (showPasteBar && clip != null)
          MobileRemotePasteBar(
            strings: strings,
            clip: clip,
            isPasting: _isPasting,
            onPaste: _pasteRemoteClipboardMobile,
          ),
        if (_tabIndex == 0 &&
            runningTransferCount > 0 &&
            _selectedPaths.isEmpty)
          Consumer(
            builder: (context, pillRef, _) {
              final running =
                  (pillRef.watch(transferListProvider).value ??
                          const <TransferTask>[])
                      .where((t) => t.status == TransferStatus.running)
                      .toList(growable: false);
              if (running.isEmpty) return const SizedBox.shrink();
              return MobileMiniTransferPill(
                tasks: running,
                onTap: () => _goToShellPage(
                  _pageLocalTransfers,
                  animateIfAdjacent: false,
                ),
              );
            },
          ),
        NavigationBar(
          selectedIndex: _tabIndex,
          height: 64,
          labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
          onDestinationSelected: (index) {
            if (index == 0) {
              if (_tabIndex == 0 && !effectiveInHome) {
                _returnToFilesHome();
              } else {
                _goToShellPage(_pageFiles, animateIfAdjacent: false);
              }
            } else if (index == 1) {
              _goToShellPage(_lastLibraryPage, animateIfAdjacent: false);
            } else if (index == 2) {
              _goToShellPage(_lastTransfersPage, animateIfAdjacent: false);
            } else {
              _goToShellPage(_pageSettings, animateIfAdjacent: false);
            }
          },
          destinations: <NavigationDestination>[
            NavigationDestination(
              icon: const Icon(Icons.folder_outlined),
              selectedIcon: const Icon(Icons.folder_rounded),
              label: strings.files,
            ),
            NavigationDestination(
              icon: const Icon(Icons.star_outline_rounded),
              selectedIcon: const Icon(Icons.star_rounded),
              label: strings.l10nLibrary,
            ),
            NavigationDestination(
              icon: Badge(
                isLabelVisible: runningTransferCount > 0,
                label: Text('$runningTransferCount'),
                child: const Icon(Icons.swap_vert_rounded),
              ),
              selectedIcon: const Icon(Icons.swap_vert_circle_rounded),
              label: strings.transfers,
            ),
            NavigationDestination(
              icon: const Icon(Icons.settings_outlined),
              selectedIcon: const Icon(Icons.settings_rounded),
              label: strings.settings,
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildUnifiedShellPager(
    BuildContext context,
    AppLocalizations strings,
    BrowserState state,
    List<ServerConfig> servers, {
    required bool effectiveInHome,
  }) {
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final subTabHeaderHeight =
        77.0 + ((textScale - 1.0).clamp(0.0, 1.5) * 24.0);
    final lockPager =
        _selectedPaths.isNotEmpty || _searching || _reorderingSites;

    return Stack(
      clipBehavior: Clip.hardEdge,
      children: [
        Semantics(
          sortKey: const OrdinalSortKey(1.0),
          child: PageView(
            key: const ValueKey<String>('mobile-shell-pager'),
            controller: _shellPageController,
            physics: lockPager
                ? const NeverScrollableScrollPhysics()
                : const PageScrollPhysics(),
            onPageChanged: _onShellPageChanged,
            children: <Widget>[
              MobileBrowserBody(
                strings: strings,
                state: state,
                servers: servers,
                effectiveInHome: effectiveInHome,
                reorderingSites: _reorderingSites,
                selectedPaths: _selectedPaths,
                onToggleReordering: (next) =>
                    setState(() => _reorderingSites = next),
                onOpenLocal: _openLocalPath,
                onOpenServer: _openServer,
                onAddSite: () => unawaited(_openAddSiteDialog()),
                onRefreshCapacities: _refreshHomeCapacities,
                onToggleSelection: (path) => setState(() {
                  if (!_selectedPaths.remove(path)) {
                    _selectedPaths.add(path);
                  }
                }),
                onSelectPath: (path) =>
                    setState(() => _selectedPaths.add(path)),
                onOpenEntry: _coordinator.openEntry,
                onOpenEntrySheet: (ctx, entry, {anchorPosition}) =>
                    _coordinator.openEntrySheet(
                      ctx,
                      strings,
                      entry,
                      anchorPosition: anchorPosition,
                    ),
                onExitSearchWithoutReload: () =>
                    _exitSearchIfActive(reload: false),
              ),
              _buildFavoritesPage(strings, servers, subTabHeaderHeight),
              _buildHistoryPage(strings, servers, subTabHeaderHeight),
              Padding(
                padding: EdgeInsets.only(top: subTabHeaderHeight),
                child: const LocalTransfersList(
                  key: PageStorageKey<String>('mobile-transfers-local'),
                ),
              ),
              Padding(
                padding: EdgeInsets.only(top: subTabHeaderHeight),
                child: CloudOfflineTransfersList(
                  key: const PageStorageKey<String>('mobile-transfers-offline'),
                  showSiteBanner: true,
                  onAddSite: () => unawaited(_openAddSiteDialog()),
                ),
              ),
              const SettingsPage(embedded: true),
            ],
          ),
        ),
        MobileSubTabHeaderOverlay(
          strings: strings,
          pageController: _shellPageController,
          currentContinuousPage: _currentContinuousPage,
          height: subTabHeaderHeight,
          onSelectLibrarySegment: (seg) =>
              _goToShellPage(seg == 0 ? _pageFavorites : _pageHistory),
          onSelectTransfersSegment: (seg) => _goToShellPage(
            seg == 0 ? _pageLocalTransfers : _pageCloudOffline,
          ),
        ),
      ],
    );
  }

  Widget _buildFavoritesPage(
    AppLocalizations strings,
    List<ServerConfig> servers,
    double topInset,
  ) {
    return Padding(
      padding: EdgeInsets.only(top: topInset),
      child: Consumer(
        builder: (subContext, subRef, _) {
          final library = subRef.watch(libraryProvider);
          return SharedFavoritesList(
            key: const PageStorageKey<String>('mobile-library-favorites'),
            strings: strings,
            library: library,
            servers: servers,
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
            compactLocalLabel: true,
            emptyHint: strings.tapOnAnyFolderOr,
            onTapFavorite: (fav) {
              _exitSearchIfActive(reload: false);
              setState(() {
                _inFilesHome = false;
                _reorderingSites = false;
              });
              _goToShellPage(_pageFiles, animateIfAdjacent: false);
              if (fav.isDir) {
                unawaited(
                  subRef
                      .read(browserProvider.notifier)
                      .openLocation(
                        fav.serverId,
                        fav.path,
                        replaceCurrentListing: true,
                      ),
                );
              } else {
                subRef
                    .read(activeServerIdProvider.notifier)
                    .select(fav.serverId);
                _coordinator.openEntry(context, fav.toFileEntry());
              }
            },
          );
        },
      ),
    );
  }

  Widget _buildHistoryPage(
    AppLocalizations strings,
    List<ServerConfig> servers,
    double topInset,
  ) {
    return Padding(
      padding: EdgeInsets.only(top: topInset),
      child: Consumer(
        builder: (subContext, subRef, _) {
          final library = subRef.watch(libraryProvider);
          return SharedHistoryList(
            key: const PageStorageKey<String>('mobile-library-history'),
            strings: strings,
            library: library,
            servers: servers,
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
            compactLocalLabel: true,
            pausedSubtitle: strings.reEnableHistoryRecordingFrom,
            onTapItem: (item) {
              subRef
                  .read(activeServerIdProvider.notifier)
                  .select(item.serverId);
              _coordinator.openEntry(context, item.toFileEntry());
            },
          );
        },
      ),
    );
  }
}
