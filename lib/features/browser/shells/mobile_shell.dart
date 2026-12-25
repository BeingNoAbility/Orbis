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
import 'package:orbis/features/browser/shells/mobile/mobile_files_home.dart';
import 'package:orbis/features/browser/shells/mobile/mobile_sheets.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/library_lists.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/features/browser/widgets/orbis_share_dialog.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/features/settings/settings_page.dart';
import 'package:orbis/features/transfers/offline_download_dialog.dart';
import 'package:orbis/features/transfers/transfers_panel.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:orbis/l10n/app_localizations.dart';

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
  final ScrollController _breadcrumbScrollController = ScrollController();
  String _lastBreadcrumbPath = '/';
  final Set<String> _selectedPaths = <String>{};
  final GlobalKey _sortBtnKey = GlobalKey();
  late final AppLifecycleListener _lifecycleListener;
  ModalRoute<dynamic>? _modalRoute;
  DateTime? _lastBackAttempt;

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
    final settings = ref.read(appSettingsProvider);
    if (settings.startupLocationMode == StartupLocationMode.home) {
      _inFilesHome = true;
      _startupResolved = true;
    } else {
      final serversAsync = ref.read(serverListProvider);
      if (serversAsync.hasValue) {
        _applyStartupTarget(
          settings,
          serversAsync.value!,
          deferNavigation: true,
        );
      } else {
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
      ref.read(browserProvider.notifier).clearSearch();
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
      ref.read(browserProvider.notifier).clearSearch();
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
          .catchError((_) => null),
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
              .catchError((_) => null),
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
            .catchError((_) => null),
      );
    }
    try {
      await Future.wait(futures).timeout(const Duration(seconds: 6));
    } catch (_) {
      // Non-fatal timeout while refreshing offline/unreachable sites.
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
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    _lifecycleListener.dispose();
    _shellPageController.dispose();
    _breadcrumbScrollController.dispose();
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
      // At the logical root of ANY site or local storage (even with zero remote sites),
      // swiping back returns directly to the unified Files Home.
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
      SystemNavigator.pop();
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

  @override
  Widget build(BuildContext context) {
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
    final strings = ref.watch(appLocalizationsProvider);
    final state = ref.watch(browserProvider);
    final activeServerId = ref.watch(activeServerIdProvider);
    final isLocal = activeServerId == kLocalServerId;
    final activeServer = ref.watch(activeServerProvider);
    final perms = ref.watch(activeDirectoryPermissionsProvider);
    final offlineTools = ref.watch(activeOfflineToolsProvider);
    final servers = ref.watch(serverListProvider).value ?? const [];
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
        appBar: _buildAppBar(
          context,
          strings,
          state,
          activeServer,
          servers,
          effectiveInHome: effectiveInHome,
        ),
        floatingActionButton:
            _tabIndex == 0 &&
                hasActiveTarget &&
                !effectiveInHome &&
                _selectedPaths.isEmpty &&
                !showPasteBar &&
                (perms.canWrite ||
                    (perms.canOfflineDl && offlineTools.isNotEmpty))
            ? Builder(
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
                        canOfflineDownload:
                            perms.canOfflineDl && offlineTools.isNotEmpty,
                        anchorPosition: _anchorOfContext(
                          fabCtx,
                          topRight: true,
                        ),
                        onUpload: isLocal
                            ? null
                            : () => unawaited(_promptUploadMobile(context)),
                        onOfflineDownload: () => unawaited(
                          showOfflineDownloadDialog(
                            context: context,
                            ref: ref,
                            targetPath: state.path,
                            serverId: activeServerId,
                          ),
                        ),
                        onNewFolder: () =>
                            unawaited(_promptNewFolder(context, strings)),
                      ),
                    ),
                    child: const Icon(Icons.add_rounded, size: 26),
                  ),
                ),
              )
            : null,
        body: AppTheme.micaBackdrop(
          context,
          child: _buildUnifiedShellPager(
            context,
            strings,
            state,
            activeServer,
            servers,
            effectiveInHome: effectiveInHome,
          ),
        ),
        bottomNavigationBar: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_selectedPaths.isNotEmpty && _tabIndex == 0)
              MobileSelectionBar(
                strings: strings,
                state: state,
                selected: selected,
                onDownloadSelected: _downloadEntries,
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
        ),
      ),
    );
  }

  PreferredSizeWidget _buildAppBar(
    BuildContext context,
    AppLocalizations strings,
    BrowserState state,
    ServerConfig? activeServer,
    List<ServerConfig> servers, {
    required bool effectiveInHome,
  }) {
    if (_tabIndex == 0 && _selectedPaths.isNotEmpty) {
      return AppBar(
        leading: IconButton(
          tooltip: strings.cancel,
          onPressed: () => setState(_selectedPaths.clear),
          icon: const Icon(Icons.close_rounded),
        ),
        title: Text(
          strings.selected(_selectedPaths.length),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          TextButton(
            onPressed: () => setState(() {
              _selectedPaths.addAll(state.entries.map((e) => e.path));
            }),
            child: Text(strings.selectAll),
          ),
        ],
      );
    }

    if (_tabIndex == 0 && _searching) {
      return AppBar(
        leading: IconButton(
          tooltip: strings.back,
          onPressed: () {
            _searchController.clear();
            ref.read(browserProvider.notifier).clearSearch();
            setState(() => _searching = false);
          },
          icon: const Icon(Icons.arrow_back_rounded),
        ),
        title: TextField(
          controller: _searchController,
          autofocus: true,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: strings.searchThisFolder,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            filled: false,
          ),
          onSubmitted: (q) => ref.read(browserProvider.notifier).search(q),
        ),
        actions: [
          IconButton(
            tooltip: strings.clearSearch,
            onPressed: () {
              _searchController.clear();
              ref.read(browserProvider.notifier).clearSearch();
            },
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      );
    }

    if (_tabIndex != 0) {
      final theme = Theme.of(context);
      final title = switch (_tabIndex) {
        1 => strings.libraryLabel,
        2 => strings.transfersTitle,
        _ => strings.settings,
      };
      final List<Widget> tabActions;
      if (_tabIndex == 1) {
        final library = ref.watch(libraryProvider);
        tabActions = <Widget>[
          IconButton(
            tooltip: library.historyEnabled
                ? (strings.pauseHistory)
                : (strings.resumeHistory),
            onPressed: () => ref
                .read(libraryProvider.notifier)
                .setHistoryEnabled(!library.historyEnabled),
            icon: Icon(
              library.historyEnabled
                  ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined,
              size: 20,
            ),
          ),
          if (library.history.isNotEmpty)
            IconButton(
              tooltip: strings.clearHistoryTitle,
              onPressed: () =>
                  ref.read(libraryProvider.notifier).clearHistory(),
              icon: const Icon(Icons.delete_sweep_outlined, size: 20),
            ),
        ];
      } else if (_tabIndex == 2) {
        final isCloudOffline = _shellPage == _pageCloudOffline;
        final offlineServer = ref.watch(effectiveOfflineServerProvider);
        final perms = ref.watch(effectiveOfflinePermissionsProvider);
        final offlineTools = ref.watch(effectiveOfflineToolsProvider);
        final hasClearableLocal = ref.watch(
          transferListProvider.select(
            (v) => v.value?.any((t) => t.status.isTerminal) ?? false,
          ),
        );
        final hasClearableOffline = ref.watch(
          offlineTasksProvider.select(
            (v) => v.value?.any((t) => !isOfflineTaskActive(t.state)) ?? false,
          ),
        );
        final targetPath =
            offlineServer != null && activeServer?.id == offlineServer.id
            ? state.path
            : '/';
        tabActions = <Widget>[
          if (isCloudOffline &&
              offlineServer != null &&
              offlineTools.isNotEmpty &&
              perms.canOfflineDl)
            IconButton(
              tooltip: strings.addCloudOfflineDownload,
              onPressed: () => showOfflineDownloadDialog(
                context: context,
                ref: ref,
                targetPath: targetPath,
                serverId: offlineServer.id,
              ),
              icon: const Icon(Icons.add_link_rounded, size: 21),
            ),
          IconButton(
            tooltip: strings.clearFinishedTasks,
            onPressed: !isCloudOffline
                ? (hasClearableLocal
                      ? () => ref
                            .read(transferListProvider.notifier)
                            .clearCompleted()
                      : null)
                : (hasClearableOffline
                      ? () =>
                            ref.read(offlineTasksProvider.notifier).clearDone()
                      : null),
            icon: const Icon(Icons.delete_sweep_outlined, size: 20),
          ),
          IconButton(
            tooltip: strings.refresh,
            onPressed: () {
              if (!isCloudOffline) {
                ref.read(transferListProvider.notifier).reload();
              } else {
                ref.read(offlineTasksProvider.notifier).reload();
              }
            },
            icon: const Icon(Icons.refresh_rounded, size: 20),
          ),
        ];
      } else {
        tabActions = const <Widget>[];
      }
      return AppBar(
        titleSpacing: 16,
        title: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w800,
          ),
        ),
        actions: tabActions,
      );
    }

    final activeServerId = ref.watch(activeServerIdProvider);
    final isLocal = ref.watch(isLocalStorageActiveProvider);
    final perms = ref.watch(activeDirectoryPermissionsProvider);
    final roots = ref.watch(localRootsProvider);
    final isAndroid = ref.watch(isAndroidHostProvider);
    final hasTarget = isLocal || activeServer != null;
    if (effectiveInHome) {
      final theme = Theme.of(context);
      return AppBar(
        titleSpacing: 16,
        title: Text(
          strings.files,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w800,
          ),
        ),
        actions: [
          IconButton(
            tooltip: strings.addSite,
            onPressed: () => unawaited(_openAddSiteDialog()),
            icon: const Icon(Icons.add_rounded, size: 24),
          ),
        ],
      );
    }
    return AppBar(
      titleSpacing: 12,
      title: OrbisStorageSelector(
        activeServerId: activeServerId,
        isReadOnly: hasTarget && perms.isReadOnly,
        pillStyle: true,
        onSelectServer: (selectedId) {
          _exitSearchIfActive(reload: false);
          if (_selectedPaths.isNotEmpty) {
            setState(_selectedPaths.clear);
          }
          final nextPath = defaultRootPathForServer(
            serverId: selectedId,
            localRoots: roots,
            isAndroid: isAndroid,
          );
          unawaited(
            ref
                .read(browserProvider.notifier)
                .openLocation(
                  selectedId,
                  nextPath,
                  replaceCurrentListing: true,
                ),
          );
          if (_inFilesHome) {
            setState(() => _inFilesHome = false);
          }
        },
        onAddSite: () => unawaited(_openAddSiteDialog()),
      ),
      actions: [
        if (hasTarget) ...[
          IconButton(
            tooltip: strings.searchThisFolder,
            onPressed: () => setState(() => _searching = true),
            icon: const Icon(Icons.search_rounded),
          ),
          IconButton(
            tooltip: ref.watch(browserGridViewProvider)
                ? strings.switchToList
                : strings.switchToGrid,
            onPressed: () =>
                ref.read(browserGridViewProvider.notifier).toggle(),
            icon: Icon(
              ref.watch(browserGridViewProvider)
                  ? Icons.view_list_rounded
                  : Icons.grid_view_rounded,
            ),
          ),
          IconButton(
            key: _sortBtnKey,
            tooltip: strings.sort,
            onPressed: () => unawaited(
              showMobileSortSheet(
                context: context,
                ref: ref,
                strings: strings,
                state: state,
                anchorPosition: _anchorOf(_sortBtnKey, bottomRight: true),
              ),
            ),
            icon: const Icon(Icons.sort_rounded),
          ),
        ],
      ],
    );
  }

  Widget _buildUnifiedShellPager(
    BuildContext context,
    AppLocalizations strings,
    BrowserState state,
    ServerConfig? activeServer,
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
              _buildFilesTab(
                context,
                strings,
                state,
                activeServer,
                servers,
                effectiveInHome: effectiveInHome,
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
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: subTabHeaderHeight,
          child: Semantics(
            sortKey: const OrdinalSortKey(0.0),
            child: AnimatedBuilder(
              animation: _shellPageController,
              builder: (context, _) {
                final page = _currentContinuousPage();
                final showLibrary = page > 0.001 && page < 2.999;
                final showTransfers = page > 2.001 && page < 4.999;
                if (!showLibrary && !showTransfers) {
                  return const SizedBox.shrink();
                }
                return LayoutBuilder(
                  builder: (context, constraints) {
                    final w = constraints.maxWidth;
                    return ClipRect(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (showLibrary)
                            Transform.translate(
                              key: const ValueKey<String>(
                                'mobile-subtab-library',
                              ),
                              offset: Offset(
                                page < 1.0
                                    ? (1.0 - page) * w
                                    : page <= 2.0
                                    ? 0.0
                                    : (2.0 - page) * w,
                                0,
                              ),
                              child: _buildLibrarySubTabHeader(
                                strings,
                                selectedSegment: page >= 1.5 ? 1 : 0,
                              ),
                            ),
                          if (showTransfers)
                            Transform.translate(
                              key: const ValueKey<String>(
                                'mobile-subtab-transfers',
                              ),
                              offset: Offset(
                                page < 3.0
                                    ? (3.0 - page) * w
                                    : page <= 4.0
                                    ? 0.0
                                    : (4.0 - page) * w,
                                0,
                              ),
                              child: _buildTransfersSubTabHeader(
                                strings,
                                selectedSegment: page >= 3.5 ? 1 : 0,
                              ),
                            ),
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildLibrarySubTabHeader(
    AppLocalizations strings, {
    required int selectedSegment,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.max,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.center,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Consumer(
                builder: (context, subRef, _) {
                  final favCount = subRef.watch(
                    libraryProvider.select((l) => l.favorites.length),
                  );
                  final historyCount = subRef.watch(
                    libraryProvider.select((l) => l.history.length),
                  );
                  return OrbisSegmentedPill<int>(
                    selected: selectedSegment,
                    options: <OrbisSegmentOption<int>>[
                      OrbisSegmentOption<int>(
                        value: 0,
                        icon: Icons.star_rounded,
                        label: favCount == 0
                            ? strings.favoritesTitle
                            : '${strings.favoritesTitle} ($favCount)',
                      ),
                      OrbisSegmentOption<int>(
                        value: 1,
                        icon: Icons.history_rounded,
                        label: historyCount == 0
                            ? strings.recentHistoryTitle
                            : '${strings.recentHistoryTitle} ($historyCount)',
                      ),
                    ],
                    onChanged: (seg) => _goToShellPage(
                      seg == 0 ? _pageFavorites : _pageHistory,
                    ),
                  );
                },
              ),
            ),
          ),
        ),
        const Divider(height: 1),
      ],
    );
  }

  Widget _buildTransfersSubTabHeader(
    AppLocalizations strings, {
    required int selectedSegment,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.max,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.center,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Consumer(
                builder: (context, subRef, _) {
                  final localCount = subRef.watch(
                    transferListProvider.select((v) => v.value?.length ?? 0),
                  );
                  final offlineCount = subRef.watch(
                    offlineTasksProvider.select((v) => v.value?.length ?? 0),
                  );
                  return OrbisSegmentedPill<int>(
                    selected: selectedSegment,
                    options: <OrbisSegmentOption<int>>[
                      OrbisSegmentOption<int>(
                        value: 0,
                        icon: Icons.swap_vert_rounded,
                        label: localCount > 0
                            ? '${strings.localTransfersTab} ($localCount)'
                            : strings.localTransfersTab,
                      ),
                      OrbisSegmentOption<int>(
                        value: 1,
                        icon: Icons.cloud_download_outlined,
                        label: offlineCount > 0
                            ? '${strings.offline} ($offlineCount)'
                            : strings.cloudOffline,
                      ),
                    ],
                    onChanged: (seg) => _goToShellPage(
                      seg == 0 ? _pageLocalTransfers : _pageCloudOffline,
                    ),
                  );
                },
              ),
            ),
          ),
        ),
        const Divider(height: 1),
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
                _openEntry(context, fav.toFileEntry());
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
              _openEntry(context, item.toFileEntry());
            },
          );
        },
      ),
    );
  }

  Widget _buildFilesTab(
    BuildContext context,
    AppLocalizations strings,
    BrowserState state,
    ServerConfig? activeServer,
    List<ServerConfig> servers, {
    required bool effectiveInHome,
  }) {
    final notifier = ref.read(browserProvider.notifier);
    final activeServerId = ref.watch(activeServerIdProvider);
    final isLocal = ref.watch(isLocalStorageActiveProvider);
    final hasAllFiles = ref.watch(allFilesPermissionProvider).value ?? true;
    final roots = ref.watch(localRootsProvider);
    final isAndroid = ref.watch(isAndroidHostProvider);

    if (effectiveInHome) {
      return MobileFilesHomeView(
        strings: strings,
        servers: servers,
        reordering: _reorderingSites && servers.length > 1,
        onToggleReordering: (next) => setState(() => _reorderingSites = next),
        onOpenLocal: _openLocalPath,
        onOpenServer: _openServer,
        onAddSite: () => unawaited(_openAddSiteDialog()),
        onRefreshCapacities: _refreshHomeCapacities,
      );
    }
    if (isLocal && !hasAllFiles) {
      return _buildAllFilesPermissionCard(context, strings, roots);
    }
    final atEffectiveRoot = isAtEffectiveRootPath(
      serverId: activeServerId,
      currentPath: state.path,
      localRoots: roots,
      isAndroid: isAndroid,
    );

    return Column(
      children: [
        if (!atEffectiveRoot) _buildBreadcrumbStrip(context, strings, state),
        if (state.errorMessage != null)
          BrowserErrorBanner(
            paneId: BrowserPaneId.primary,
            error: state.error,
            rawError: state.errorMessage!,
            requiresPassword: state.requiresPassword,
            requires2fa: state.requires2fa,
            currentPath: state.path,
            failedTargetPath: state.pendingTargetPath,
            rounded: true,
          ),
        Expanded(
          child: state.isLoading && state.entries.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : Stack(
                  fit: StackFit.expand,
                  children: [
                    RefreshIndicator(
                      onRefresh: notifier.refresh,
                      child: state.entries.isEmpty
                          ? ListView(
                              physics: const AlwaysScrollableScrollPhysics(),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 24,
                                vertical: 48,
                              ),
                              children: [
                                Center(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.folder_open_rounded,
                                        size: 48,
                                        color: Theme.of(context)
                                            .colorScheme
                                            .onSurfaceVariant,
                                      ),
                                      const SizedBox(height: 10),
                                      Text(strings.emptyFolder),
                                    ],
                                  ),
                                ),
                              ],
                            )
                          : ref.watch(browserGridViewProvider)
                          ? _buildPosterGrid(context, strings, state)
                          : _buildFileList(context, strings, state),
                    ),
                    if (state.isLoading && state.entries.isNotEmpty)
                      const Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: IgnorePointer(
                          child: LinearProgressIndicator(minHeight: 2),
                        ),
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _buildBreadcrumbStrip(
    BuildContext context,
    AppLocalizations strings,
    BrowserState state,
  ) {
    final notifier = ref.read(browserProvider.notifier);
    final serverId = ref.watch(activeServerIdProvider);
    final roots = ref.watch(localRootsProvider);
    final isAndroid = ref.watch(isAndroidHostProvider);
    final crumbParts = resolveBreadcrumbParts(
      serverId: serverId,
      currentPath: state.path,
      localRoots: roots,
      isAndroid: isAndroid,
      l10n: strings,
    );
    final segments = crumbParts.relativeSegments;
    final scheme = Theme.of(context).colorScheme;
    if (_lastBreadcrumbPath != state.path) {
      _lastBreadcrumbPath = state.path;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_breadcrumbScrollController.hasClients) return;
        final max = _breadcrumbScrollController.position.maxScrollExtent;
        if (max > 0) {
          if (MediaQuery.disableAnimationsOf(context)) {
            _breadcrumbScrollController.jumpTo(max);
          } else {
            _breadcrumbScrollController.animateTo(
              max,
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
            );
          }
        }
      });
    }
    final canFavCurrentDir = serverId != null && segments.isNotEmpty;
    final isCurrentDirFav =
        canFavCurrentDir &&
        ref.watch(libraryProvider).isFavorite(serverId, state.path);

    return SizedBox(
      height: 48,
      child: Row(
        children: [
          Expanded(
            child: ListView(
              controller: _breadcrumbScrollController,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(12, 0, 6, 0),
              children: [
                ActionChip(
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                  avatar: Icon(
                    serverId == kLocalServerId
                        ? Icons.smartphone_rounded
                        : Icons.home_outlined,
                    size: 16,
                    color: scheme.primary,
                  ),
                  label: Text(crumbParts.rootLabel ?? strings.home),
                  onPressed: () {
                    unawaited(
                      notifier.navigateTo(crumbParts.rootPath).then((ok) {
                        if (ok && mounted) {
                          _exitSearchIfActive(reload: false);
                        }
                      }),
                    );
                  },
                ),
                for (var i = 0; i < segments.length; i++) ...[
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 2),
                    child: Icon(Icons.chevron_right_rounded, size: 16),
                  ),
                  ActionChip(
                    materialTapTargetSize: MaterialTapTargetSize.padded,
                    label: Text(
                      segments[i],
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onPressed: () {
                      final target = joinBreadcrumbTarget(
                        crumbParts.rootPath,
                        segments.sublist(0, i + 1),
                      );
                      unawaited(
                        notifier.navigateTo(target).then((ok) {
                          if (ok && mounted) {
                            _exitSearchIfActive(reload: false);
                          }
                        }),
                      );
                    },
                  ),
                ],
              ],
            ),
          ),
          if (canFavCurrentDir)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: IconButton(
                tooltip: isCurrentDirFav
                    ? (strings.removeFolderFromFavorites)
                    : (strings.addFolderToFavorites),
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                icon: Icon(
                  isCurrentDirFav
                      ? Icons.star_rounded
                      : Icons.star_border_rounded,
                  size: 20,
                  color: isCurrentDirFav
                      ? (Theme.of(context).brightness == Brightness.dark
                            ? const Color(0xFFFBBF24)
                            : const Color(0xFFB45309))
                      : scheme.onSurfaceVariant,
                ),
                onPressed: () {
                  final entry = FileEntry(
                    name: segments.last,
                    path: state.path,
                    isDir: true,
                    size: 0,
                    modifiedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
                    fileType: FileType.directory,
                  );
                  ref
                      .read(libraryProvider.notifier)
                      .toggleFavorite(serverId: serverId, entry: entry);
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildFileList(
    BuildContext context,
    AppLocalizations strings,
    BrowserState state,
  ) {
    final activeServerId = ref.watch(activeServerIdProvider);
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (state.hasMore &&
            !state.isLoadingMore &&
            notification.metrics.extentAfter < 500) {
          unawaited(ref.read(browserProvider.notifier).loadMore());
        }
        return false;
      },
      child: ListView.builder(
        key: ValueKey<String>(
          'mobile-list-${activeServerId ?? ''}-${state.path}-${state.isSearching}',
        ),
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 84),
        prototypeItem: Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: FileListTile(
            entry: const FileEntry(
              name: 'Sample',
              path: '/Sample',
              isDir: false,
              size: 1024,
              modifiedAt: 0,
              fileType: FileType.other,
            ),
            strings: strings,
            trailing: const SizedBox(width: 48, height: 48),
          ),
        ),
        itemCount: state.entries.length + (state.hasMore ? 1 : 0),
        itemBuilder: (itemContext, index) {
          if (index >= state.entries.length) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Center(
                child: state.isLoadingMore
                    ? const CircularProgressIndicator(strokeWidth: 2)
                    : TextButton(
                        onPressed: () =>
                            ref.read(browserProvider.notifier).loadMore(),
                        child: Text(strings.loadMore),
                      ),
              ),
            );
          }
          final entry = state.entries[index];
          final isSelected = _selectedPaths.contains(entry.path);
          return GestureDetector(
            onLongPress: () => setState(() {
              if (isSelected) {
                _selectedPaths.remove(entry.path);
              } else {
                _selectedPaths.add(entry.path);
              }
            }),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: FileListTile(
                entry: entry,
                strings: strings,
                selected: isSelected,
                onTap: () {
                  if (_selectedPaths.isNotEmpty) {
                    setState(() {
                      if (isSelected) {
                        _selectedPaths.remove(entry.path);
                      } else {
                        _selectedPaths.add(entry.path);
                      }
                    });
                  } else {
                    _openEntry(this.context, entry);
                  }
                },
                trailing: _selectedPaths.isNotEmpty
                    ? SizedBox(
                        width: 48,
                        height: 48,
                        child: Center(
                          child: Icon(
                            isSelected
                                ? Icons.check_circle_rounded
                                : Icons.radio_button_unchecked_rounded,
                            size: 20,
                            color: isSelected
                                ? Theme.of(itemContext).colorScheme.primary
                                : Theme.of(itemContext)
                                      .colorScheme
                                      .onSurfaceVariant,
                          ),
                        ),
                      )
                    : Builder(
                        builder: (btnCtx) => IconButton(
                          tooltip: strings.more,
                          constraints: const BoxConstraints(
                            minWidth: 48,
                            minHeight: 48,
                          ),
                          icon: const Icon(Icons.more_vert_rounded, size: 20),
                          onPressed: () {
                            Offset? anchor;
                            final box = btnCtx.findRenderObject();
                            if (box is RenderBox) {
                              anchor = box.localToGlobal(
                                Offset(box.size.width, box.size.height),
                              );
                            }
                            _openEntrySheet(
                              this.context,
                              strings,
                              entry,
                              anchorPosition: anchor,
                            );
                          },
                        ),
                      ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildPosterGrid(
    BuildContext context,
    AppLocalizations strings,
    BrowserState state,
  ) {
    final activeServerId = ref.watch(activeServerIdProvider);
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (state.hasMore &&
            !state.isLoadingMore &&
            notification.metrics.extentAfter < 600) {
          unawaited(ref.read(browserProvider.notifier).loadMore());
        }
        return false;
      },
      child: LayoutBuilder(
        builder: (layoutContext, constraints) {
          // Adaptive column count across portrait phones (2), landscape phones (4),
          // and tablets (3-5), with 2:3-friendly poster card aspect ratio (0.72).
          final cols = ((constraints.maxWidth - 24 + 10) / (172 + 10))
              .floor()
              .clamp(2, 5);
          return GridView.builder(
            key: ValueKey<String>(
              'mobile-grid-${activeServerId ?? ''}-${state.path}-${state.isSearching}',
            ),
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 88),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: cols,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 0.72,
            ),
            itemCount: state.entries.length + (state.hasMore ? 1 : 0),
            itemBuilder: (itemContext, index) {
              if (index >= state.entries.length) {
                return Center(
                  child: state.isLoadingMore
                      ? const CircularProgressIndicator(strokeWidth: 2)
                      : TextButton(
                          onPressed: () =>
                              ref.read(browserProvider.notifier).loadMore(),
                          child: Text(strings.loadMore),
                        ),
                );
              }
              final entry = state.entries[index];
              final isSelected = _selectedPaths.contains(entry.path);
              final scheme = Theme.of(itemContext).colorScheme;
              return Semantics(
                selected: isSelected,
                child: Material(
                  color: isSelected
                      ? scheme.primary.withValues(alpha: 0.14)
                      : AppTheme.panelSurface(itemContext),
                  borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                    onTap: () {
                      if (_selectedPaths.isNotEmpty) {
                        setState(() {
                          if (isSelected) {
                            _selectedPaths.remove(entry.path);
                          } else {
                            _selectedPaths.add(entry.path);
                          }
                        });
                      } else {
                        _openEntry(this.context, entry);
                      }
                    },
                    onLongPress: () =>
                        setState(() => _selectedPaths.add(entry.path)),
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                        border: Border.all(
                          color: isSelected
                              ? scheme.primary
                              : Theme.of(itemContext).colorScheme.outlineVariant
                                    .withValues(alpha: 0.4),
                          width: isSelected ? 1.5 : 1,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(
                                AppTheme.radiusSm,
                              ),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  EntryArtwork(entry: entry),
                                  if (isSelected)
                                    Positioned(
                                      top: 4,
                                      right: 4,
                                      child: Container(
                                        width: 22,
                                        height: 22,
                                        decoration: BoxDecoration(
                                          color: scheme.primary,
                                          shape: BoxShape.circle,
                                          border: Border.all(
                                            color: scheme.onPrimary,
                                            width: 1.5,
                                          ),
                                        ),
                                        child: Icon(
                                          Icons.check_rounded,
                                          size: 14,
                                          color: scheme.onPrimary,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      entry.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(itemContext)
                                          .textTheme
                                          .bodySmall
                                          ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                          ),
                                    ),
                                    Text(
                                      entry.isDir
                                          ? strings.folder
                                          : formatFileSize(entry.size),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(itemContext)
                                          .textTheme
                                          .labelSmall
                                          ?.copyWith(
                                            color: scheme.onSurfaceVariant,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                              if (_selectedPaths.isEmpty)
                                Builder(
                                  builder: (btnCtx) => IconButton(
                                    tooltip: strings.actions,
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 44,
                                      minHeight: 44,
                                    ),
                                    style: IconButton.styleFrom(
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                    ),
                                    visualDensity: VisualDensity.standard,
                                    iconSize: 18,
                                    onPressed: () {
                                      final box =
                                          btnCtx.findRenderObject()
                                              as RenderBox?;
                                      final anchor = box?.localToGlobal(
                                        Offset(box.size.width, box.size.height),
                                      );
                                      _openEntrySheet(
                                        this.context,
                                        strings,
                                        entry,
                                        anchorPosition: anchor,
                                      );
                                    },
                                    icon: Icon(
                                      Icons.more_vert_rounded,
                                      color: scheme.onSurfaceVariant,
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
              );
            },
          );
        },
      ),
    );
  }

  void _openEntrySheet(
    BuildContext context,
    AppLocalizations strings,
    FileEntry entry, {
    Offset? anchorPosition,
  }) {
    unawaited(
      showMobileEntryActionSheet(
        context: context,
        ref: ref,
        strings: strings,
        entry: entry,
        anchorPosition: anchorPosition,
        onOpen: () => _openEntry(context, entry),
        onMove: () => unawaited(_promptMoveMobile(context, strings, entry)),
        onCopyTo: () =>
            unawaited(_promptMoveMobile(context, strings, entry, isCopy: true)),
        onShare: entry.isDir
            ? null
            : () {
                final sid = ref.read(activeServerIdProvider);
                if (sid == null) return;
                unawaited(
                  showOrbisShareDialog(
                    context: context,
                    ref: ref,
                    serverId: sid,
                    entry: entry,
                  ),
                );
              },
        onRename: () => unawaited(_promptRenameMobile(context, strings, entry)),
        onOpenExternally: () =>
            unawaited(_openExternallyMobile(context, strings, entry)),
        onDownload: () => unawaited(_enqueueDownload(entry)),
      ),
    );
  }

  void _openEntry(BuildContext context, FileEntry entry) {
    if (!entry.isDir) {
      ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
    }
    BrowserEntryActions.openEntry(
      context,
      ref,
      entry,
      onOpenEntry: widget.onOpenEntry,
      onEnteredDir: () {
        if (mounted) {
          _exitSearchIfActive(reload: false);
        }
      },
    );
  }

  void _showMobileActionSnackBar({
    required ScaffoldMessengerState messenger,
    required ProviderContainer container,
    required String message,
    UndoableFileAction? undoAction,
  }) {
    if (!messenger.mounted) return;
    if (undoAction != null) {
      showUndoableActionSnackBarWithMessenger(
        messenger: messenger,
        container: container,
        message: message,
        action: undoAction,
        duration: kMobileUndoSnackBarDuration,
        allowRedoOnUndo: true,
      );
      return;
    }
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _pasteRemoteClipboardMobile() async {
    if (_isPasting) return;
    setState(() => _isPasting = true);
    final undoNotifier = ref.read(fileUndoProvider.notifier);
    final repo = ref.read(coreRepositoryProvider);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final container = messenger != null
        ? ProviderScope.containerOf(messenger.context, listen: false)
        : null;
    try {
      await BrowserEntryActions.pasteClipboardWithConflictResolution(
        context,
        ref,
        openTransferDrawer: false,
        suppressSuccessToast: true,
        onTransferSucceeded:
            ({
              required srcServerId,
              required dstServerId,
              required dstDir,
              required isMove,
              required outcome,
            }) async {
              final undoAction = await recordUndoableFileTransferWith(
                undoNotifier: undoNotifier,
                repo: repo,
                srcServerId: srcServerId,
                dstServerId: dstServerId,
                dstDir: dstDir,
                isMove: isMove,
                outcome: outcome,
              );
              if (outcome.hasError ||
                  messenger == null ||
                  !messenger.mounted ||
                  container == null) {
                return;
              }
              final liveStrings = container.read(appLocalizationsProvider);
              final crossSite = srcServerId != dstServerId;
              final message = crossSite || outcome.queuedTasks > 0
                  ? liveStrings.queuedItemSForTransfer(outcome.executedCount)
                  : isMove
                  ? liveStrings.movedItemSHere(outcome.executedCount)
                  : liveStrings.copiedItemSHere(outcome.executedCount);
              _showMobileActionSnackBar(
                messenger: messenger,
                container: container,
                message: message,
                undoAction: undoAction,
              );
            },
      );
    } finally {
      if (mounted) {
        setState(() => _isPasting = false);
      }
    }
  }

  Future<void> _enqueueDownload(FileEntry entry) =>
      _downloadEntries(<FileEntry>[entry]);

  Future<void> _downloadEntries(List<FileEntry> entries) =>
      BrowserEntryActions.downloadEntries(
        context,
        ref,
        entries: entries,
        fallbackSrcDir: ref.read(browserProvider).path,
        isMobileOverride: true,
      );

  Future<void> _promptUploadMobile(BuildContext context) =>
      BrowserEntryActions.promptUpload(
        context,
        ref,
        currentDir: ref.read(browserProvider).path,
      );

  Future<void> _promptNewFolder(
    BuildContext context,
    AppLocalizations strings,
  ) async {
    final undoNotifier = ref.read(fileUndoProvider.notifier);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final container = messenger != null
        ? ProviderScope.containerOf(messenger.context, listen: false)
        : null;
    final created = await BrowserEntryActions.promptNewFolder(
      context,
      ref,
      checkExistenceBeforeCreate: true,
    );
    if (created == null) return;
    if (!created.existedBefore &&
        BrowserEntryActions.isSingleSegmentFolderName(created.folderName)) {
      final action = undoNotifier.recordCreateFolder(
        serverId: created.serverId,
        parentDir: created.parentDir,
        folderName: created.folderName,
      );
      if (messenger == null || !messenger.mounted || container == null) return;
      final liveStrings = container.read(appLocalizationsProvider);
      _showMobileActionSnackBar(
        messenger: messenger,
        container: container,
        message: liveStrings.createdFolderToast(created.folderName),
        undoAction: action,
      );
    } else {
      undoNotifier.notifyDirectoryMutation(
        serverId: created.serverId,
        affectedDirs: <String>[created.parentDir],
      );
    }
  }

  Future<void> _promptRenameMobile(
    BuildContext context,
    AppLocalizations strings,
    FileEntry entry,
  ) async {
    final undoNotifier = ref.read(fileUndoProvider.notifier);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final container = messenger != null
        ? ProviderScope.containerOf(messenger.context, listen: false)
        : null;
    final renamed = await BrowserEntryActions.promptRename(context, ref, entry);
    if (renamed == null) return;
    final action = undoNotifier.recordRename(
      serverId: renamed.serverId,
      parentDir: renamed.parentDir,
      oldName: renamed.oldName,
      newName: renamed.newName,
    );
    if (messenger == null || !messenger.mounted || container == null) return;
    final liveStrings = container.read(appLocalizationsProvider);
    _showMobileActionSnackBar(
      messenger: messenger,
      container: container,
      message: liveStrings.renamedItemToast(renamed.newName),
      undoAction: action,
    );
  }

  Widget _buildAllFilesPermissionCard(
    BuildContext context,
    AppLocalizations strings,
    List<LocalRootEntry> roots,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: (constraints.maxHeight - 48).clamp(
                0.0,
                double.infinity,
              ),
            ),
            child: Center(
              child: AppTheme.frostedPanel(
                context,
                borderRadius: AppTheme.radiusXl,
                elevated: true,
                child: Padding(
                  padding: const EdgeInsets.all(22),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.folder_special_rounded,
                        size: 48,
                        color: scheme.primary,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        strings.allFilesAccessRequired,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        strings.grantFullLocalStorageAccess,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 18),
                      FilledButton.icon(
                        onPressed: () async {
                          final granted = await ref
                              .read(allFilesPermissionProvider.notifier)
                              .request();
                          if (granted && mounted) {
                            final freshRoots = ref.read(localRootsProvider);
                            final target = freshRoots.isNotEmpty
                                ? freshRoots.first.path
                                : (roots.isNotEmpty ? roots.first.path : '/');
                            unawaited(
                              ref
                                  .read(browserProvider.notifier)
                                  .navigateTo(
                                    target,
                                    replaceCurrentListing: true,
                                  ),
                            );
                          }
                        },
                        icon: const Icon(
                          Icons.verified_user_outlined,
                          size: 18,
                        ),
                        label: Text(strings.grantAllFilesAccess),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _promptMoveMobile(
    BuildContext context,
    AppLocalizations strings,
    FileEntry entry, {
    bool isCopy = false,
  }) {
    final undoNotifier = ref.read(fileUndoProvider.notifier);
    final repo = ref.read(coreRepositoryProvider);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final container = messenger != null
        ? ProviderScope.containerOf(messenger.context, listen: false)
        : null;
    return BrowserEntryActions.promptMoveOrCopy(
      context,
      ref,
      targets: <FileEntry>[entry],
      isCopy: isCopy,
      suppressSuccessToast: true,
      onTransferSucceeded:
          ({
            required srcServerId,
            required dstServerId,
            required dstServerName,
            required dstDir,
            required isMove,
            required outcome,
          }) async {
            final undoAction = await recordUndoableFileTransferWith(
              undoNotifier: undoNotifier,
              repo: repo,
              srcServerId: srcServerId,
              dstServerId: dstServerId,
              dstDir: dstDir,
              isMove: isMove,
              outcome: outcome,
            );
            if (outcome.hasError ||
                messenger == null ||
                !messenger.mounted ||
                container == null) {
              return;
            }
            final liveStrings = container.read(appLocalizationsProvider);
            final message = outcome.queuedTasks > 0
                ? liveStrings.queuedTransferS(
                    outcome.queuedTasks,
                    dstServerName,
                  )
                : isMove
                ? liveStrings.movedItemSTo(
                    outcome.executedCount,
                    dstServerName,
                    dstDir,
                  )
                : liveStrings.copiedItemSTo(
                    outcome.executedCount,
                    dstServerName,
                    dstDir,
                  );
            _showMobileActionSnackBar(
              messenger: messenger,
              container: container,
              message: message,
              undoAction: undoAction,
            );
          },
    );
  }

  Future<void> _openExternallyMobile(
    BuildContext context,
    AppLocalizations strings,
    FileEntry entry,
  ) => BrowserEntryActions.openExternally(context, ref, entry);
}
