import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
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
import 'package:orbis/core/providers/offline_download_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_drag_drop.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_undo.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_pane_action_coordinator.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/widgets/breadcrumb_bar.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/features/transfers/offline_download_dialog.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Callbacks and live state contract for [handleDesktopShellKeyEvent].
class DesktopShellKeyContext {
  /// Creates a keyboard dispatch context.
  const DesktopShellKeyContext({
    required this.ref,
    required this.state,
    required this.section,
    required this.searchController,
    required this.searchFocus,
    required this.shellFocus,
    required this.primaryViewportFocus,
    required this.splitScopeNode,
    required this.splitViewOpen,
    required this.narrowPrimarySearchOpen,
    required this.activeLocalFilter,
    required this.selectedPaths,
    required this.selectedEntries,
    required this.onClearFilter,
    required this.onCloseNarrowSearch,
    required this.onOpenNarrowSearch,
    required this.onToggleTransfers,
    required this.onSetSplitViewOpen,
    required this.onToggleInspector,
    required this.onToggleViewMode,
    required this.onNavigateBack,
    required this.onNavigateForward,
    required this.onOpenHub,
    required this.onClearSelection,
    required this.onSelectAll,
    required this.onStageClipboard,
    required this.onPasteClipboard,
    required this.onNewFolder,
    required this.onRename,
    required this.onDelete,
    this.onPermanentDelete,
    required this.onOpenEntry,
  });

  final WidgetRef ref;
  final BrowserState state;
  final DesktopContentSection section;
  final TextEditingController searchController;
  final FocusNode searchFocus;
  final FocusNode shellFocus;
  final FocusNode primaryViewportFocus;
  final FocusScopeNode splitScopeNode;
  final bool splitViewOpen;
  final bool narrowPrimarySearchOpen;
  final String activeLocalFilter;
  final Set<String> selectedPaths;
  final List<FileEntry> selectedEntries;
  final void Function({bool reloadIfSearching}) onClearFilter;
  final VoidCallback onCloseNarrowSearch;
  final VoidCallback onOpenNarrowSearch;
  final VoidCallback onToggleTransfers;
  final ValueChanged<bool> onSetSplitViewOpen;
  final VoidCallback onToggleInspector;
  final VoidCallback onToggleViewMode;
  final VoidCallback onNavigateBack;
  final VoidCallback onNavigateForward;
  final VoidCallback onOpenHub;
  final VoidCallback onClearSelection;
  final VoidCallback onSelectAll;
  final void Function(List<FileEntry> targets, {required bool isCut})
  onStageClipboard;
  final VoidCallback onPasteClipboard;
  final VoidCallback onNewFolder;
  final ValueChanged<FileEntry> onRename;
  final ValueChanged<List<FileEntry>> onDelete;
  final ValueChanged<List<FileEntry>>? onPermanentDelete;
  final ValueChanged<FileEntry> onOpenEntry;
}

/// Top-level keyboard shortcut dispatcher for the Primary Desktop shell.
KeyEventResult handleDesktopShellKeyEvent(
  BuildContext context,
  KeyEvent event,
  DesktopShellKeyContext ctx,
) {
  if (event is! KeyDownEvent) return KeyEventResult.ignored;
  if (ModalRoute.of(context)?.isCurrent == false) {
    return KeyEventResult.ignored;
  }
  final focusedWidget = FocusManager.instance.primaryFocus?.context?.widget;
  final editingText =
      ctx.searchFocus.hasFocus ||
      focusedWidget is EditableText ||
      FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<EditableText>() !=
          null;
  if (editingText) {
    if (event.logicalKey == LogicalKeyboardKey.escape &&
        ctx.searchFocus.hasFocus) {
      ctx.onClearFilter(reloadIfSearching: true);
      if (ctx.narrowPrimarySearchOpen) {
        ctx.onCloseNarrowSearch();
      }
      ctx.primaryViewportFocus.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  final shortcuts = ctx.ref.read(appSettingsProvider).shortcuts;
  final globalResult = _handleGlobalShellShortcuts(event, ctx, shortcuts);
  if (globalResult != null) return globalResult;

  if (ctx.section != DesktopContentSection.files) {
    return KeyEventResult.ignored;
  }
  return _handleFileManagerShortcuts(context, event, ctx, shortcuts);
}

KeyEventResult? _handleGlobalShellShortcuts(
  KeyDownEvent event,
  DesktopShellKeyContext ctx,
  Map<String, String> shortcuts,
) {
  bool hit(String id, String fallback) =>
      ShortcutMatcher.matchesEvent(event, shortcuts[id] ?? fallback);

  if (ctx.splitViewOpen && event.logicalKey == LogicalKeyboardKey.f6) {
    if (ctx.splitScopeNode.hasFocus) {
      ctx.primaryViewportFocus.requestFocus();
    } else {
      ctx.splitScopeNode.requestFocus();
    }
    return KeyEventResult.handled;
  }
  if (hit('toggleTransfers', 'Ctrl+J')) {
    ctx.onToggleTransfers();
    return KeyEventResult.handled;
  }
  if (ctx.splitViewOpen && ctx.splitScopeNode.hasFocus) {
    if (hit('toggleSplitView', 'Ctrl+\\')) {
      ctx.onSetSplitViewOpen(false);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }
  if (event.logicalKey == LogicalKeyboardKey.escape) {
    if (ctx.selectedPaths.isNotEmpty) {
      ctx.onClearSelection();
      return KeyEventResult.handled;
    }
    if (ctx.searchController.text.isNotEmpty ||
        ctx.activeLocalFilter.isNotEmpty ||
        ctx.state.isSearching) {
      ctx.onClearFilter(reloadIfSearching: true);
      return KeyEventResult.handled;
    }
  }
  if (event.logicalKey == LogicalKeyboardKey.arrowLeft &&
      HardwareKeyboard.instance.isAltPressed) {
    ctx.onNavigateBack();
    return KeyEventResult.handled;
  }
  if (event.logicalKey == LogicalKeyboardKey.arrowRight &&
      HardwareKeyboard.instance.isAltPressed) {
    ctx.onNavigateForward();
    return KeyEventResult.handled;
  }
  return null;
}

KeyEventResult _handleFileManagerShortcuts(
  BuildContext context,
  KeyDownEvent event,
  DesktopShellKeyContext ctx,
  Map<String, String> shortcuts,
) {
  final ref = ctx.ref;
  final notifier = ref.read(browserProvider.notifier);
  bool hit(String id, String fallback) =>
      ShortcutMatcher.matchesEvent(event, shortcuts[id] ?? fallback);

  if (hit('undo', 'Ctrl+Z')) {
    unawaited(executeDesktopUndoWithFeedback(context: context, ref: ref));
    return KeyEventResult.handled;
  }
  if (hit('redo', 'Ctrl+Y') || matchesDesktopRedoAlias(event, shortcuts)) {
    unawaited(executeDesktopRedoWithFeedback(context: context, ref: ref));
    return KeyEventResult.handled;
  }
  if (hit('refresh', 'F5')) {
    unawaited(notifier.refresh());
    return KeyEventResult.handled;
  }
  if (hit('focusSearch', 'Ctrl+F')) {
    ctx.onOpenNarrowSearch();
    return KeyEventResult.handled;
  }
  if (hit('toggleInspector', 'Ctrl+I')) {
    ctx.onToggleInspector();
    return KeyEventResult.handled;
  }
  if (hit('toggleSplitView', 'Ctrl+\\')) {
    ctx.onSetSplitViewOpen(!ctx.splitViewOpen);
    return KeyEventResult.handled;
  }
  if (hit('toggleViewMode', 'Ctrl+Shift+V')) {
    ctx.onToggleViewMode();
    return KeyEventResult.handled;
  }
  if (hit('selectAll', 'Ctrl+A')) {
    ctx.onSelectAll();
    return KeyEventResult.handled;
  }
  if (hit('copy', 'Ctrl+C') && ctx.selectedPaths.isNotEmpty) {
    ctx.onStageClipboard(ctx.selectedEntries, isCut: false);
    return KeyEventResult.handled;
  }
  if (hit('cut', 'Ctrl+X') && ctx.selectedPaths.isNotEmpty) {
    if (ref.read(activeDirectoryPermissionsProvider).canMove) {
      ctx.onStageClipboard(ctx.selectedEntries, isCut: true);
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
      ctx.onPasteClipboard();
    } else if (clip != null && context.mounted) {
      final strings = ref.read(appLocalizationsProvider);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            !perms.canWrite
                ? strings.currentFolderOrSiteIs
                : strings.cannotPasteClipboardItemsHere,
          ),
        ),
      );
    }
    return KeyEventResult.handled;
  }
  if (hit('newFolder', 'Ctrl+Shift+N')) {
    if (ref.read(activeDirectoryPermissionsProvider).canWrite) {
      ctx.onNewFolder();
    }
    return KeyEventResult.handled;
  }
  if (hit('rename', 'F2')) {
    if (ctx.selectedEntries.length == 1 &&
        ref.read(activeDirectoryPermissionsProvider).canRename) {
      ctx.onRename(ctx.selectedEntries.first);
    }
    return KeyEventResult.handled;
  }
  if (hit('goUp', 'Backspace')) {
    final atRoot = isAtEffectiveRootPath(
      serverId: ref.read(activeServerIdProvider),
      currentPath: ctx.state.path,
      localRoots: ref.read(localRootsProvider),
      isAndroid: ref.read(isAndroidHostProvider),
    );
    if (!atRoot) {
      unawaited(
        notifier.goUp().then((ok) {
          if (ok && context.mounted) {
            ctx.onClearFilter(reloadIfSearching: false);
          }
        }),
      );
    } else {
      ctx.onOpenHub();
    }
    return KeyEventResult.handled;
  }
  if (event.logicalKey == LogicalKeyboardKey.enter ||
      event.logicalKey == LogicalKeyboardKey.numpadEnter) {
    final primaryFocus = FocusManager.instance.primaryFocus;
    if (primaryFocus == ctx.shellFocus ||
        primaryFocus == ctx.primaryViewportFocus ||
        primaryFocus == null) {
      if (ctx.selectedEntries.length == 1) {
        ctx.onOpenEntry(ctx.selectedEntries.first);
        return KeyEventResult.handled;
      }
    }
  }
  final kb = HardwareKeyboard.instance;
  final isShiftDelete =
      event.logicalKey == LogicalKeyboardKey.delete &&
      kb.isShiftPressed &&
      !kb.isControlPressed &&
      !kb.isMetaPressed &&
      !kb.isAltPressed;
  if (isShiftDelete) {
    if (ctx.selectedEntries.isNotEmpty &&
        ref.read(activeDirectoryPermissionsProvider).canDelete) {
      (ctx.onPermanentDelete ?? ctx.onDelete)(ctx.selectedEntries);
      return KeyEventResult.handled;
    }
  }
  if (hit('delete', 'Delete')) {
    if (ctx.selectedEntries.isNotEmpty &&
        ref.read(activeDirectoryPermissionsProvider).canDelete) {
      ctx.onDelete(ctx.selectedEntries);
      return KeyEventResult.handled;
    }
  }
  return KeyEventResult.ignored;
}

/// Top navigation, breadcrumb, search, and primary action toolbar for [DesktopShell].
class DesktopShellToolbar extends ConsumerWidget {
  /// Creates the primary desktop shell toolbar.
  const DesktopShellToolbar({
    required this.section,
    required this.searchController,
    required this.searchFocus,
    required this.activeLocalFilter,
    required this.canGoBackHistory,
    required this.canGoForwardHistory,
    required this.showHiddenFiles,
    required this.inspectorOpen,
    required this.narrowSearchOpen,
    required this.onNavigateBack,
    required this.onNavigateForward,
    required this.onOpenHub,
    required this.onSearchTextChanged,
    required this.onClearSearch,
    required this.onOpenNarrowSearch,
    required this.onToggleHiddenFiles,
    required this.onToggleViewMode,
    required this.onToggleInspector,
    required this.onPromptUpload,
    required this.onPromptNewFolder,
    required this.onDropIntoPrimary,
    super.key,
  });

  final DesktopContentSection section;
  final TextEditingController searchController;
  final FocusNode searchFocus;
  final String activeLocalFilter;
  final bool canGoBackHistory;
  final bool canGoForwardHistory;
  final bool showHiddenFiles;
  final bool inspectorOpen;
  final bool narrowSearchOpen;
  final VoidCallback onNavigateBack;
  final VoidCallback onNavigateForward;
  final VoidCallback onOpenHub;
  final ValueChanged<String> onSearchTextChanged;
  final void Function({required bool closeNarrow}) onClearSearch;
  final VoidCallback onOpenNarrowSearch;
  final VoidCallback onToggleHiddenFiles;
  final VoidCallback onToggleViewMode;
  final VoidCallback onToggleInspector;
  final VoidCallback onPromptUpload;
  final VoidCallback onPromptNewFolder;
  final Future<void> Function(
    DesktopDragPayload payload,
    String dstDir, {
    required bool isMove,
  })
  onDropIntoPrimary;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(browserProvider);
    final notifier = ref.read(browserProvider.notifier);
    final strings = ref.watch(appLocalizationsProvider);
    final perms = ref.watch(activeDirectoryPermissionsProvider);
    final activeServer = ref.watch(activeServerProvider);
    final isLocal = ref.watch(isLocalStorageActiveProvider);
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
        ? strings.local
        : (activeServer?.name ?? strings.home);
    final inFiles = section == DesktopContentSection.files;
    final activeServerId = ref.watch(activeServerIdProvider);
    final isAndroidHost = ref.watch(isAndroidHostProvider);
    final localRoots = ref.watch(localRootsProvider);
    final effectiveRootPath = resolveEffectiveRootPath(
      serverId: activeServerId,
      currentPath: state.path,
      localRoots: localRoots,
      isAndroid: isAndroidHost,
    );
    final atEffectiveRoot = isAtEffectiveRootPath(
      serverId: activeServerId,
      currentPath: state.path,
      localRoots: localRoots,
      isAndroid: isAndroidHost,
    );
    final canGoBack = canGoBackHistory || !inFiles || !atEffectiveRoot;
    final hasOfflineTools =
        ref.watch(activeOfflineToolsProvider).isNotEmpty && perms.canOfflineDl;
    final isGridView = ref.watch(browserGridViewProvider);
    final supportsDeepSearch =
        isLocal || activeServer?.serverType == ServerType.openList;

    return Container(
      height: caps.isTouchPrimary ? 60 : 54,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      color: AppTheme.chromeSurface(context),
      child: LayoutBuilder(
        builder: (context, toolbarConstraints) {
          final isTightToolbar = toolbarConstraints.maxWidth < 600;
          final isUltraTight = toolbarConstraints.maxWidth < 430;
          final showExpandedNarrowSearch =
              inFiles && isUltraTight && narrowSearchOpen;
          return Row(
            children: [
              ..._buildLeadingNavButtons(
                strings: strings,
                density: density,
                iconSize: iconSize,
                canGoBack: canGoBack,
                inFiles: inFiles,
                isUltraTight: isUltraTight,
                showExpandedNarrowSearch: showExpandedNarrowSearch,
                atEffectiveRoot: atEffectiveRoot,
                notifier: notifier,
              ),
              const SizedBox(width: 4),
              Expanded(
                flex: 3,
                child: showExpandedNarrowSearch
                    ? ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: caps.isTouchPrimary ? 40 : 34,
                        ),
                        child: _buildSearchField(
                          state: state,
                          notifier: notifier,
                          strings: strings,
                          scheme: scheme,
                          supportsDeepSearch: supportsDeepSearch,
                          closeOnClear: true,
                        ),
                      )
                    : _buildCenterAddressOrTitle(
                        context: context,
                        ref: ref,
                        state: state,
                        notifier: notifier,
                        strings: strings,
                        scheme: scheme,
                        inFiles: inFiles,
                        activeServerId: activeServerId,
                        effectiveRootPath: effectiveRootPath,
                        atEffectiveRoot: atEffectiveRoot,
                        rootCrumbLabel: rootCrumbLabel,
                      ),
              ),
              if (inFiles && perms.isReadOnly && !isTightToolbar) ...[
                const SizedBox(width: 6),
                _ReadOnlyBadge(label: strings.readOnly),
              ],
              if (inFiles)
                ..._buildFilesTrailingControls(
                  context: context,
                  ref: ref,
                  state: state,
                  notifier: notifier,
                  strings: strings,
                  scheme: scheme,
                  perms: perms,
                  activeServerId: activeServerId,
                  isLocal: isLocal,
                  isGridView: isGridView,
                  hasOfflineTools: hasOfflineTools,
                  supportsDeepSearch: supportsDeepSearch,
                  caps: caps,
                  density: density,
                  iconSize: iconSize,
                  isTightToolbar: isTightToolbar,
                  isUltraTight: isUltraTight,
                  showExpandedNarrowSearch: showExpandedNarrowSearch,
                ),
            ],
          );
        },
      ),
    );
  }

  List<Widget> _buildLeadingNavButtons({
    required AppLocalizations strings,
    required VisualDensity density,
    required double iconSize,
    required bool canGoBack,
    required bool inFiles,
    required bool isUltraTight,
    required bool showExpandedNarrowSearch,
    required bool atEffectiveRoot,
    required DirectoryPaneNotifier notifier,
  }) {
    return <Widget>[
      IconButton(
        tooltip: strings.backAltLeft,
        visualDensity: density,
        onPressed: canGoBack ? onNavigateBack : null,
        icon: Icon(Icons.arrow_back_rounded, size: iconSize),
      ),
      if (!isUltraTight)
        IconButton(
          tooltip: strings.forwardAltRight,
          visualDensity: density,
          onPressed: canGoForwardHistory ? onNavigateForward : null,
          icon: Icon(Icons.arrow_forward_rounded, size: iconSize),
        ),
      if (inFiles && !showExpandedNarrowSearch)
        IconButton(
          tooltip: atEffectiveRoot
              ? strings.backToAllLocations
              : strings.backToParent,
          visualDensity: density,
          onPressed: atEffectiveRoot ? onOpenHub : notifier.goUp,
          icon: Icon(Icons.arrow_upward, size: iconSize),
        ),
    ];
  }

  Widget _buildCenterAddressOrTitle({
    required BuildContext context,
    required WidgetRef ref,
    required BrowserState state,
    required DirectoryPaneNotifier notifier,
    required AppLocalizations strings,
    required ColorScheme scheme,
    required bool inFiles,
    required String? activeServerId,
    required String effectiveRootPath,
    required bool atEffectiveRoot,
    required String rootCrumbLabel,
  }) {
    if (!inFiles) {
      return Row(
        children: [
          Icon(
            switch (section) {
              DesktopContentSection.hub => Icons.apps_rounded,
              DesktopContentSection.favorites => Icons.star_rounded,
              DesktopContentSection.history => Icons.history_rounded,
              DesktopContentSection.files => Icons.folder_outlined,
            },
            size: 17,
            color: scheme.primary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              switch (section) {
                DesktopContentSection.hub => strings.allLocations,
                DesktopContentSection.favorites => strings.favoritesNavLabel,
                DesktopContentSection.history => strings.recentHistory,
                DesktopContentSection.files => rootCrumbLabel,
              },
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleSmall
                  ?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      );
    }

    final pathSegments = state.path
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    final canFavoriteCurrentDir =
        activeServerId != null && !atEffectiveRoot && pathSegments.isNotEmpty;
    final isCurrentDirStarred =
        canFavoriteCurrentDir &&
        ref.watch(libraryProvider).isFavorite(activeServerId, state.path);

    return BreadcrumbBar(
      path: state.path,
      rootPath: effectiveRootPath,
      hubLabel: strings.allLocationsShort,
      onOpenHub: onOpenHub,
      rootLabel: rootCrumbLabel,
      onNavigate: notifier.navigateTo,
      onRefresh: notifier.refresh,
      crumbBuilder: activeServerId == null
          ? null
          : (crumbCtx, targetPath, crumbChild) => DesktopBreadcrumbDropTarget(
              dstServerId: activeServerId,
              targetPath: targetPath,
              evaluateDrop: (payload, dstDir) =>
                  DesktopPaneActionCoordinator.evaluatePaneDrop(
                    context,
                    ref,
                    paneId: BrowserPaneId.primary,
                    dstServerId: activeServerId,
                    dstDir: dstDir,
                    payload: payload,
                  ),
              onAcceptDrop: (payload, dstDir, isMove) =>
                  unawaited(onDropIntoPrimary(payload, dstDir, isMove: isMove)),
              child: crumbChild,
            ),
      isFavorite: isCurrentDirStarred,
      favoriteTooltip: isCurrentDirStarred
          ? strings.removeFolderFromFavorites
          : strings.addCurrentFolderToFavorites,
      onToggleFavorite: canFavoriteCurrentDir
          ? () {
              final folderEntry = FileEntry(
                name: pathSegments.last,
                path: state.path,
                isDir: true,
                size: 0,
                modifiedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
                fileType: FileType.directory,
              );
              ref
                  .read(libraryProvider.notifier)
                  .toggleFavorite(serverId: activeServerId, entry: folderEntry);
            }
          : null,
    );
  }

  Widget _buildSearchField({
    required BrowserState state,
    required DirectoryPaneNotifier notifier,
    required AppLocalizations strings,
    required ColorScheme scheme,
    required bool supportsDeepSearch,
    required bool closeOnClear,
  }) {
    return TextField(
      controller: searchController,
      focusNode: searchFocus,
      decoration: InputDecoration(
        hintText: supportsDeepSearch
            ? strings.filterPageEnterToSearch
            : strings.filterCurrentFolder,
        prefixIcon: Icon(
          state.isSearching ? Icons.travel_explore : Icons.search,
          size: 16,
          color: state.isSearching ? scheme.primary : null,
        ),
        contentPadding: const EdgeInsets.symmetric(vertical: 4),
        suffixIcon:
            (closeOnClear || state.isSearching || activeLocalFilter.isNotEmpty)
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (supportsDeepSearch &&
                      activeLocalFilter.isNotEmpty &&
                      !state.isSearching)
                    IconButton(
                      tooltip: strings.searchEntireServerEnter,
                      iconSize: 16,
                      visualDensity: VisualDensity.compact,
                      onPressed: () => unawaited(
                        notifier.search(searchController.text.trim()),
                      ),
                      icon: const Icon(Icons.keyboard_return_rounded),
                    ),
                  IconButton(
                    tooltip: strings.clearSearch,
                    iconSize: 16,
                    visualDensity: VisualDensity.compact,
                    onPressed: () => onClearSearch(closeNarrow: closeOnClear),
                    icon: const Icon(Icons.close),
                  ),
                ],
              )
            : null,
      ),
      onChanged: onSearchTextChanged,
      onSubmitted: (query) {
        if (supportsDeepSearch) {
          unawaited(notifier.search(query));
        }
      },
    );
  }

  List<Widget> _buildFilesTrailingControls({
    required BuildContext context,
    required WidgetRef ref,
    required BrowserState state,
    required DirectoryPaneNotifier notifier,
    required AppLocalizations strings,
    required ColorScheme scheme,
    required AccountPermissions perms,
    required String? activeServerId,
    required bool isLocal,
    required bool isGridView,
    required bool hasOfflineTools,
    required bool supportsDeepSearch,
    required PlatformCapabilities caps,
    required VisualDensity density,
    required double iconSize,
    required bool isTightToolbar,
    required bool isUltraTight,
    required bool showExpandedNarrowSearch,
  }) {
    return <Widget>[
      ..._buildSearchTriggerWidgets(
        state: state,
        notifier: notifier,
        strings: strings,
        scheme: scheme,
        supportsDeepSearch: supportsDeepSearch,
        caps: caps,
        density: density,
        iconSize: iconSize,
        isTightToolbar: isTightToolbar,
        isUltraTight: isUltraTight,
        showExpandedNarrowSearch: showExpandedNarrowSearch,
      ),
      const SizedBox(width: 4),
      if (!isTightToolbar) ...[
        if (isLocal)
          IconButton(
            tooltip: showHiddenFiles
                ? strings.hideDotfiles
                : strings.showHiddenDotfiles,
            visualDensity: density,
            onPressed: onToggleHiddenFiles,
            icon: Icon(
              showHiddenFiles
                  ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined,
              size: iconSize,
              color: showHiddenFiles ? scheme.primary : null,
            ),
          ),
        if (isGridView)
          Builder(
            builder: (btnCtx) => IconButton(
              tooltip: strings.sortOrderTooltip,
              visualDensity: density,
              onPressed: () => unawaited(
                DesktopPaneActionCoordinator.showSortFieldMenu(
                  context,
                  buttonContext: btnCtx,
                  strings: strings,
                  state: state,
                  onSort: notifier.sortBy,
                ),
              ),
              icon: Icon(Icons.sort_rounded, size: iconSize),
            ),
          ),
      ],
      IconButton(
        tooltip: isGridView ? strings.switchToList : strings.switchToGrid,
        visualDensity: density,
        onPressed: onToggleViewMode,
        icon: Icon(
          isGridView ? Icons.view_list_outlined : Icons.grid_view_outlined,
          size: iconSize,
        ),
      ),
      if (!isTightToolbar)
        ..._buildExpandedActionButtons(
          context: context,
          ref: ref,
          state: state,
          strings: strings,
          scheme: scheme,
          perms: perms,
          activeServerId: activeServerId,
          isLocal: isLocal,
          hasOfflineTools: hasOfflineTools,
          caps: caps,
          density: density,
          iconSize: iconSize,
        )
      else
        Builder(
          builder: (btnCtx) => IconButton(
            tooltip: strings.moreActions,
            visualDensity: density,
            onPressed: () => unawaited(
              _showTightOverflowMenu(
                context: context,
                buttonContext: btnCtx,
                ref: ref,
                state: state,
                notifier: notifier,
                strings: strings,
                perms: perms,
                activeServerId: activeServerId,
                isLocal: isLocal,
                isGridView: isGridView,
                hasOfflineTools: hasOfflineTools,
                caps: caps,
              ),
            ),
            icon: Icon(Icons.more_horiz_rounded, size: iconSize),
          ),
        ),
    ];
  }

  List<Widget> _buildSearchTriggerWidgets({
    required BrowserState state,
    required DirectoryPaneNotifier notifier,
    required AppLocalizations strings,
    required ColorScheme scheme,
    required bool supportsDeepSearch,
    required PlatformCapabilities caps,
    required VisualDensity density,
    required double iconSize,
    required bool isTightToolbar,
    required bool isUltraTight,
    required bool showExpandedNarrowSearch,
  }) {
    if (!isUltraTight) {
      return <Widget>[
        const SizedBox(width: 8),
        Flexible(
          flex: 2,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: isTightToolbar ? 168 : 248,
              minWidth: isTightToolbar ? 88 : 120,
              maxHeight: caps.isTouchPrimary ? 40 : 34,
            ),
            child: _buildSearchField(
              state: state,
              notifier: notifier,
              strings: strings,
              scheme: scheme,
              supportsDeepSearch: supportsDeepSearch,
              closeOnClear: false,
            ),
          ),
        ),
      ];
    }
    if (!showExpandedNarrowSearch) {
      final hasFilter = state.isSearching || activeLocalFilter.isNotEmpty;
      return <Widget>[
        IconButton(
          tooltip: strings.searchAction,
          visualDensity: density,
          onPressed: onOpenNarrowSearch,
          icon: Icon(
            hasFilter ? Icons.travel_explore : Icons.search,
            size: iconSize,
            color: hasFilter ? scheme.primary : null,
          ),
        ),
      ];
    }
    return const <Widget>[];
  }

  List<Widget> _buildExpandedActionButtons({
    required BuildContext context,
    required WidgetRef ref,
    required BrowserState state,
    required AppLocalizations strings,
    required ColorScheme scheme,
    required AccountPermissions perms,
    required String? activeServerId,
    required bool isLocal,
    required bool hasOfflineTools,
    required PlatformCapabilities caps,
    required VisualDensity density,
    required double iconSize,
  }) {
    return <Widget>[
      IconButton(
        tooltip: strings.inspectorPane,
        visualDensity: density,
        onPressed: onToggleInspector,
        icon: Icon(
          inspectorOpen ? Icons.info : Icons.info_outline,
          size: iconSize,
          color: inspectorOpen ? scheme.primary : null,
        ),
      ),
      if (hasOfflineTools)
        IconButton(
          tooltip: strings.cloudOfflineDownload,
          visualDensity: density,
          onPressed: () => unawaited(
            showOfflineDownloadDialog(
              context: context,
              ref: ref,
              targetPath: state.path,
              serverId: activeServerId,
            ),
          ),
          icon: Icon(Icons.cloud_download_outlined, size: iconSize),
        ),
      if (!isLocal)
        IconButton(
          tooltip: perms.canWrite
              ? strings.uploadFile
              : strings.readOnlyAccount,
          visualDensity: density,
          onPressed: perms.canWrite ? onPromptUpload : null,
          icon: Icon(Icons.upload_file_outlined, size: iconSize),
        ),
      if (!isLocal && !caps.isTouchPrimary)
        IconButton(
          tooltip: perms.canWrite
              ? strings.uploadFolder
              : strings.readOnlyAccount,
          visualDensity: density,
          onPressed: perms.canWrite
              ? () => unawaited(
                  BrowserEntryActions.promptUploadFolder(
                    context,
                    ref,
                    currentDir: state.path,
                    openTransferDrawer: true,
                  ),
                )
              : null,
          icon: Icon(Icons.drive_folder_upload_outlined, size: iconSize),
        ),
      IconButton(
        tooltip: perms.canWrite
            ? strings.newFolder
            : strings.readOnlyCannotCreateFolder,
        visualDensity: density,
        onPressed: perms.canWrite ? onPromptNewFolder : null,
        icon: Icon(Icons.create_new_folder_outlined, size: iconSize),
      ),
    ];
  }

  Future<void> _showTightOverflowMenu({
    required BuildContext context,
    required BuildContext buttonContext,
    required WidgetRef ref,
    required BrowserState state,
    required DirectoryPaneNotifier notifier,
    required AppLocalizations strings,
    required AccountPermissions perms,
    required String? activeServerId,
    required bool isLocal,
    required bool isGridView,
    required bool hasOfflineTools,
    required PlatformCapabilities caps,
  }) async {
    final box = buttonContext.findRenderObject() as RenderBox?;
    final anchor = box == null
        ? const Offset(360, 92)
        : box.localToGlobal(Offset(box.size.width, box.size.height));
    final picked = await showOrbisFrostedMenu(
      context: context,
      anchorPosition: anchor,
      alignRight: true,
      minWidth: 196,
      maxWidth: 248,
      entries: <OrbisMenuEntry>[
        if (perms.canWrite)
          OrbisMenuAction(
            OrbisMenuItem(
              id: 'new_folder',
              label: strings.newFolder,
              icon: Icons.create_new_folder_outlined,
            ),
          ),
        if (!isLocal && perms.canWrite)
          OrbisMenuAction(
            OrbisMenuItem(
              id: 'upload',
              label: strings.uploadFile,
              icon: Icons.upload_file_outlined,
            ),
          ),
        if (!isLocal && !caps.isTouchPrimary && perms.canWrite)
          OrbisMenuAction(
            OrbisMenuItem(
              id: 'upload_folder',
              label: strings.uploadFolder,
              icon: Icons.drive_folder_upload_outlined,
            ),
          ),
        if (hasOfflineTools)
          OrbisMenuAction(
            OrbisMenuItem(
              id: 'offline_dl',
              label: strings.cloudOfflineDownload,
              icon: Icons.cloud_download_outlined,
            ),
          ),
        if (isLocal)
          OrbisMenuAction(
            OrbisMenuItem(
              id: 'toggle_hidden',
              label: showHiddenFiles
                  ? strings.hideDotfiles
                  : strings.showHiddenDotfiles,
              icon: showHiddenFiles
                  ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined,
            ),
          ),
        if (isGridView) ...[
          const OrbisMenuDivider(),
          for (final (field, label, icon) in <(SortField, String, IconData)>[
            (SortField.name, strings.sortName, Icons.sort_by_alpha_rounded),
            (SortField.size, strings.sortSize, Icons.data_usage_rounded),
            (
              SortField.modifiedAt,
              strings.sortModified,
              Icons.schedule_rounded,
            ),
          ])
            OrbisMenuAction(
              OrbisMenuItem(
                id: 'sort_${field.name}',
                label: label,
                icon: icon,
                checked: state.sortField == field,
                trailingHint: state.sortField == field
                    ? (state.ascending ? '↑' : '↓')
                    : null,
              ),
            ),
        ],
        const OrbisMenuDivider(),
        OrbisMenuAction(
          OrbisMenuItem(
            id: 'inspector',
            label: strings.inspectorPane,
            icon: inspectorOpen ? Icons.info : Icons.info_outline,
            checked: inspectorOpen,
          ),
        ),
      ],
    );
    if (picked == null || !context.mounted) return;
    switch (picked) {
      case 'new_folder':
        onPromptNewFolder();
      case 'upload':
        onPromptUpload();
      case 'upload_folder':
        await BrowserEntryActions.promptUploadFolder(
          context,
          ref,
          currentDir: state.path,
          openTransferDrawer: true,
        );
      case 'offline_dl':
        await showOfflineDownloadDialog(
          context: context,
          ref: ref,
          targetPath: state.path,
          serverId: activeServerId,
        );
      case 'toggle_hidden':
        onToggleHiddenFiles();
      case 'sort_name':
        notifier.sortBy(SortField.name);
      case 'sort_size':
        notifier.sortBy(SortField.size);
      case 'sort_modifiedAt':
        notifier.sortBy(SortField.modifiedAt);
      case 'inspector':
        onToggleInspector();
    }
  }
}

class _ReadOnlyBadge extends StatelessWidget {
  const _ReadOnlyBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: scheme.onSecondaryContainer,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
