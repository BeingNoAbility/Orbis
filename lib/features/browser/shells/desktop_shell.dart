import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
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
import 'package:orbis/features/browser/shells/desktop/desktop_hub_views.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_inspector_pane.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_sidebar.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_split_pane.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/widgets/breadcrumb_bar.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/orbis_dialogs.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/features/browser/widgets/orbis_share_dialog.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/features/transfers/offline_download_dialog.dart';
import 'package:orbis/features/transfers/transfers_panel.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;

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
  final FocusScopeNode _splitScopeNode = FocusScopeNode(
    debugLabel: 'desktop-split-scope',
  );
  final ValueNotifier<int> _splitRefreshTick = ValueNotifier<int>(0);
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
  bool _inspectorOpen = false;
  bool _splitViewOpen = false;
  bool _showHiddenFiles = false;
  bool _restoringTabServer = false;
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
    _search.dispose();
    _searchFocus.dispose();
    _shellFocus.dispose();
    _splitScopeNode.dispose();
    _splitRefreshTick.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _updateState(VoidCallback fn) => setState(fn);

  @override
  Widget build(BuildContext context) {
    ref.listen<BrowserState>(browserProvider, (prev, next) {
      _syncSelectionForState(next);
      _syncActiveTab(next);
      _syncNavHistory(next);
      if (next.requiresPassword && prev?.requiresPassword != true) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            unawaited(
              BrowserEntryActions.promptFolderPassword(
                context,
                ref,
                path: next.path,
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
      setState(() {
        _activeTab.serverId = next;
        _activeTab.path = '/';
        _activeTab.snapshot = null;
        _activeTab.selectedPaths.clear();
        _activeTab.localFilter = '';
        _activeTab.searchText = '';
        _lastPath = '/';
        _search.clear();
      });
      if (ref.read(browserProvider).isSearching) {
        unawaited(ref.read(browserProvider.notifier).clearSearch());
      }
    });
    final drawerOpen = ref.watch(transferDrawerProvider);
    final state = ref.watch(browserProvider);
    final perms = ref.watch(activeDirectoryPermissionsProvider);
    if (_activeTab.trackedNavEntry == null) {
      _syncNavHistory(state);
    }
    final inFiles = _section == DesktopContentSection.files;
    final selected = inFiles ? _selectedEntries(state) : const <FileEntry>[];
    final inspectedEntry = inFiles
        ? (selected.length == 1
              ? selected.first
              : (selected.isEmpty && state.entries.isNotEmpty
                    ? state.entries.first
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
                final canMoveToSplit =
                    showSplit &&
                    activeServerId != null &&
                    perms.canMove &&
                    canAcceptTransferInto(
                      srcServerId: activeServerId,
                      dstServerId: _splitServerId,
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
                final strings = ref.watch(appStringsProvider);
                final statusCustomSummary = switch (_section) {
                  DesktopContentSection.files => null,
                  DesktopContentSection.hub =>
                    strings.l10n.cloudSitesLocalLocations(
                      serversList.length,
                      localRootsList.length,
                    ),
                  DesktopContentSection.favorites => strings.l10n.favorites(
                    libraryState.favorites.length,
                  ),
                  DesktopContentSection.history => strings.l10n.recentItems(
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
                        child: Listener(
                          behavior: HitTestBehavior.translucent,
                          onPointerDown: (event) {
                            if (_splitScopeNode.hasFocus) {
                              _shellFocus.requestFocus();
                            }
                            if (event.buttons == kBackMouseButton) {
                              _navigateBack();
                            } else if (event.buttons == kForwardMouseButton) {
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
                                  splitViewOpen: inFiles && _splitViewOpen,
                                  onToggleSplitView: inFiles
                                      ? () {
                                          final next = !_splitViewOpen;
                                          setState(() {
                                            _splitViewOpen = next;
                                            if (next) {
                                              _inspectorOpen = false;
                                            }
                                          });
                                          if (next &&
                                              MediaQuery.sizeOf(context).width <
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
                                    rawError: state.errorMessage!,
                                    requiresPassword: state.requiresPassword,
                                    currentPath: state.path,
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
                                    onMoveToSplit:
                                        canMoveToSplit && selected.isNotEmpty
                                        ? () => unawaited(
                                            _transferToSplitPane(
                                              context,
                                              selected,
                                              isMove: true,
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
                                  onOpenTransfers: () {
                                    ref
                                        .read(transferDrawerProvider.notifier)
                                        .setOpen(true);
                                    if (MediaQuery.sizeOf(context).width <
                                            1560 &&
                                        _splitViewOpen) {
                                      setState(() => _splitViewOpen = false);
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
                      ),
                      if (showSplit) ...[
                        const SizedBox(width: AppTheme.gutter),
                        Expanded(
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
                              refreshTrigger: _splitRefreshTick,
                              focusScopeNode: _splitScopeNode,
                              onOpenEntry: (sid, entry) {
                                if (sid == ref.read(activeServerIdProvider)) {
                                  widget.onOpenEntry(entry);
                                } else if (GoRouter.maybeOf(context) != null) {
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
                                    if (dstSid == null) return false;
                                    final outcome =
                                        await BrowserEntryActions.transferWithConflictResolution(
                                          context,
                                          ref,
                                          srcServerId: srcServerId,
                                          srcDir: srcDir,
                                          dstServerId: dstSid,
                                          dstDir: ref
                                              .read(browserProvider)
                                              .path,
                                          names: names,
                                          isMove: isMove,
                                          openTransferDrawer: true,
                                        );
                                    if (outcome.cancelled || outcome.hasError) {
                                      return false;
                                    }
                                    if (context.mounted) {
                                      final s = ref.read(appStringsProvider);
                                      if (outcome.executedCount == 0 &&
                                          outcome.skippedCount > 0) {
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                              SnackBar(
                                                content: Text(
                                                  s.l10n.conflictAllSkipped(
                                                    outcome.skippedCount,
                                                  ),
                                                ),
                                              ),
                                            );
                                      } else if (outcome.executedCount > 0) {
                                        ScaffoldMessenger.of(
                                          context,
                                        ).showSnackBar(
                                          SnackBar(
                                            content: Text(
                                              outcome.queuedTasks > 0
                                                  ? s.l10n
                                                        .queuedFileSForTransfer(
                                                          outcome.queuedTasks,
                                                        )
                                                  : isMove
                                                  ? s.l10n.movedItemSHere(
                                                      outcome.executedCount,
                                                    )
                                                  : s.l10n.copiedItemSHere(
                                                      outcome.executedCount,
                                                    ),
                                            ),
                                          ),
                                        );
                                      }
                                    }
                                    return outcome.executedCount > 0;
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
