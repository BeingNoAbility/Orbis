part of '../desktop_shell.dart';

/// Keyboard shortcut dispatcher and desktop toolbar chrome.
extension _DesktopShellToolbar on _DesktopShellState {
  KeyEventResult _handleKeyEvent(
    BuildContext context,
    KeyEvent event,
    BrowserState state,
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
        _clearFilterState();
        if (_narrowPrimarySearchOpen) {
          _updateState(() => _narrowPrimarySearchOpen = false);
        }
        _primaryViewportFocus.requestFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    final notifier = ref.read(browserProvider.notifier);
    final shortcuts = ref.read(appSettingsProvider).shortcuts;
    bool hit(String id, String fallback) =>
        ShortcutMatcher.matchesEvent(event, shortcuts[id] ?? fallback);

    // F6 toggles active keyboard focus between Primary and Split Secondary panes.
    if (_splitViewOpen && event.logicalKey == LogicalKeyboardKey.f6) {
      if (_splitScopeNode.hasFocus) {
        _primaryViewportFocus.requestFocus();
      } else {
        _splitScopeNode.requestFocus();
      }
      return KeyEventResult.handled;
    }

    if (hit('toggleTransfers', 'Ctrl+J')) {
      _toggleTransferDrawer();
      return KeyEventResult.handled;
    }
    if (_splitViewOpen && _splitScopeNode.hasFocus) {
      // Secondary Split View pane owns its own scoped file shortcuts.
      if (hit('toggleSplitView', 'Ctrl+\\')) {
        _setSplitViewOpen(false);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (_selectedPaths.isNotEmpty) {
        _clearSelection();
        return KeyEventResult.handled;
      }
      if (_search.text.isNotEmpty ||
          _activeTab.localFilter.isNotEmpty ||
          state.isSearching) {
        _clearFilterState();
        return KeyEventResult.handled;
      }
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft &&
        HardwareKeyboard.instance.isAltPressed) {
      _navigateBack();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight &&
        HardwareKeyboard.instance.isAltPressed) {
      _navigateForward();
      return KeyEventResult.handled;
    }
    if (_section != DesktopContentSection.files) {
      return KeyEventResult.ignored;
    }
    if (hit('undo', 'Ctrl+Z')) {
      unawaited(executeDesktopUndoWithFeedback(context: context, ref: ref));
      return KeyEventResult.handled;
    }
    if (hit('redo', 'Ctrl+Y') || matchesDesktopRedoAlias(event, shortcuts)) {
      unawaited(executeDesktopRedoWithFeedback(context: context, ref: ref));
      return KeyEventResult.handled;
    }
    if (hit('refresh', 'F5')) {
      notifier.refresh();
      return KeyEventResult.handled;
    }
    if (hit('focusSearch', 'Ctrl+F')) {
      if (!_narrowPrimarySearchOpen) {
        _updateState(() => _narrowPrimarySearchOpen = true);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchFocus.requestFocus();
      });
      return KeyEventResult.handled;
    }
    if (hit('toggleInspector', 'Ctrl+I')) {
      final next = !_inspectorOpen;
      _updateState(() => _inspectorOpen = next);
      if (next && MediaQuery.sizeOf(context).width < 1480) {
        ref.read(transferDrawerProvider.notifier).setOpen(false);
      }
      return KeyEventResult.handled;
    }
    if (hit('toggleSplitView', 'Ctrl+\\')) {
      _setSplitViewOpen(!_splitViewOpen);
      return KeyEventResult.handled;
    }
    if (hit('toggleViewMode', 'Ctrl+Shift+V')) {
      _toggleViewMode();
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
      } else if (clip != null && mounted) {
        final strings = ref.read(appLocalizationsProvider);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              !perms.canWrite
                  ? (strings.currentFolderOrSiteIs)
                  : (strings.cannotPasteClipboardItemsHere),
            ),
          ),
        );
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
      final atRoot = isAtEffectiveRootPath(
        serverId: ref.read(activeServerIdProvider),
        currentPath: state.path,
        localRoots: ref.read(localRootsProvider),
        isAndroid: ref.read(isAndroidHostProvider),
      );
      if (!atRoot) {
        unawaited(
          notifier.goUp().then((ok) {
            if (ok && mounted) {
              _clearFilterState(reloadIfSearching: false);
            }
          }),
        );
      } else {
        _openSection(DesktopContentSection.hub);
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      // WCAG 2.1.1 Keyboard: never hijack Enter when focus rests on a child button
      // or interactive control (only activate file open when the shell itself has focus).
      final primaryFocus = FocusManager.instance.primaryFocus;
      if (primaryFocus == _shellFocus ||
          primaryFocus == _primaryViewportFocus ||
          primaryFocus == null) {
        final picked = _selectedEntries(state);
        if (picked.length == 1) {
          _open(picked.first);
          return KeyEventResult.handled;
        }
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

  Widget _toolbar(BuildContext context) {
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
        ? (strings.local)
        : (activeServer?.name ?? (strings.home));
    final inFiles = _section == DesktopContentSection.files;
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
    final pathSegments = state.path
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    final canFavoriteCurrentDir =
        inFiles &&
        activeServerId != null &&
        !atEffectiveRoot &&
        pathSegments.isNotEmpty;
    final isCurrentDirStarred =
        canFavoriteCurrentDir &&
        ref.watch(libraryProvider).isFavorite(activeServerId, state.path);
    final canGoBack =
        _activeTab.navBackStack.isNotEmpty || !inFiles || !atEffectiveRoot;
    final canGoForward = _activeTab.navForwardStack.isNotEmpty;
    final hasOfflineTools =
        ref.watch(activeOfflineToolsProvider).isNotEmpty && perms.canOfflineDl;
    final isGridView = ref.watch(browserGridViewProvider);

    return Container(
      height: caps.isTouchPrimary ? 60 : 54,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      color: AppTheme.chromeSurface(context),
      child: LayoutBuilder(
        builder: (context, toolbarConstraints) {
          final isTightToolbar = toolbarConstraints.maxWidth < 600;
          final isUltraTight = toolbarConstraints.maxWidth < 430;
          final showExpandedNarrowSearch =
              inFiles && isUltraTight && _narrowPrimarySearchOpen;
          final activeServerForSearch = ref.watch(activeServerProvider);
          final supportsDeepSearch =
              isLocal ||
              activeServerForSearch?.serverType == ServerType.openList;
          Widget buildSearchField({required bool closeOnClear}) {
            return TextField(
              controller: _search,
              focusNode: _searchFocus,
              decoration: InputDecoration(
                hintText: supportsDeepSearch
                    ? (strings.filterPageEnterToSearch)
                    : (strings.filterCurrentFolder),
                prefixIcon: Icon(
                  state.isSearching ? Icons.travel_explore : Icons.search,
                  size: 16,
                  color: state.isSearching ? scheme.primary : null,
                ),
                contentPadding: const EdgeInsets.symmetric(vertical: 4),
                suffixIcon:
                    (closeOnClear ||
                        state.isSearching ||
                        _activeTab.localFilter.isNotEmpty)
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (supportsDeepSearch &&
                              _activeTab.localFilter.isNotEmpty &&
                              !state.isSearching)
                            IconButton(
                              tooltip: strings.searchEntireServerEnter,
                              iconSize: 16,
                              visualDensity: VisualDensity.compact,
                              onPressed: () =>
                                  notifier.search(_search.text.trim()),
                              icon: const Icon(Icons.keyboard_return_rounded),
                            ),
                          IconButton(
                            tooltip: strings.clearSearch,
                            iconSize: 16,
                            visualDensity: VisualDensity.compact,
                            onPressed: () {
                              _search.clear();
                              _updateState(() {
                                _activeTab.localFilter = '';
                                _activeTab.searchText = '';
                                if (closeOnClear) {
                                  _narrowPrimarySearchOpen = false;
                                }
                              });
                              notifier.clearSearch();
                            },
                            icon: const Icon(Icons.close),
                          ),
                        ],
                      )
                    : null,
              ),
              onChanged: (value) => _updateState(() {
                _activeTab.localFilter = value.trim();
                _activeTab.searchText = value;
              }),
              onSubmitted: (query) {
                if (supportsDeepSearch) {
                  notifier.search(query);
                }
              },
            );
          }

          return Row(
            children: [
              IconButton(
                tooltip: strings.backAltLeft,
                visualDensity: density,
                onPressed: canGoBack ? _navigateBack : null,
                icon: Icon(Icons.arrow_back_rounded, size: iconSize),
              ),
              if (!isUltraTight)
                IconButton(
                  tooltip: strings.forwardAltRight,
                  visualDensity: density,
                  onPressed: canGoForward ? _navigateForward : null,
                  icon: Icon(Icons.arrow_forward_rounded, size: iconSize),
                ),
              if (inFiles && !showExpandedNarrowSearch)
                IconButton(
                  tooltip: atEffectiveRoot
                      ? (strings.backToAllLocations)
                      : strings.backToParent,
                  visualDensity: density,
                  onPressed: atEffectiveRoot
                      ? () => _openSection(DesktopContentSection.hub)
                      : notifier.goUp,
                  icon: Icon(Icons.arrow_upward, size: iconSize),
                ),
              const SizedBox(width: 4),
              Expanded(
                flex: 3,
                child: showExpandedNarrowSearch
                    ? ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: caps.isTouchPrimary ? 40 : 34,
                        ),
                        child: buildSearchField(closeOnClear: true),
                      )
                    : inFiles
                    ? BreadcrumbBar(
                        path: state.path,
                        rootPath: effectiveRootPath,
                        hubLabel: strings.allLocationsShort,
                        onOpenHub: () =>
                            _openSection(DesktopContentSection.hub),
                        rootLabel: rootCrumbLabel,
                        onNavigate: notifier.navigateTo,
                        onRefresh: notifier.refresh,
                        crumbBuilder: activeServerId == null
                            ? null
                            : (crumbCtx, targetPath, crumbChild) =>
                                  DesktopBreadcrumbDropTarget(
                                    dstServerId: activeServerId,
                                    targetPath: targetPath,
                                    evaluateDrop: (payload, dstDir) =>
                                        _evaluatePrimaryDrop(payload, dstDir),
                                    onAcceptDrop: (payload, dstDir, isMove) =>
                                        unawaited(
                                          _handleDropIntoPrimary(
                                            context,
                                            payload,
                                            dstDir,
                                            isMove: isMove,
                                          ),
                                        ),
                                    child: crumbChild,
                                  ),
                        isFavorite: isCurrentDirStarred,
                        favoriteTooltip: isCurrentDirStarred
                            ? (strings.removeFolderFromFavorites)
                            : (strings.addCurrentFolderToFavorites),
                        onToggleFavorite: canFavoriteCurrentDir
                            ? () {
                                final folderEntry = FileEntry(
                                  name: pathSegments.last,
                                  path: state.path,
                                  isDir: true,
                                  size: 0,
                                  modifiedAt:
                                      DateTime.now().millisecondsSinceEpoch ~/
                                      1000,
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
                              DesktopContentSection.favorites =>
                                Icons.star_rounded,
                              DesktopContentSection.history =>
                                Icons.history_rounded,
                              DesktopContentSection.files =>
                                Icons.folder_outlined,
                            },
                            size: 17,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              switch (_section) {
                                DesktopContentSection.hub =>
                                  strings.allLocations,
                                DesktopContentSection.favorites =>
                                  strings.favoritesNavLabel,
                                DesktopContentSection.history =>
                                  strings.recentHistory,
                                DesktopContentSection.files => rootCrumbLabel,
                              },
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleSmall
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                          ),
                        ],
                      ),
              ),
              if (inFiles && perms.isReadOnly && !isTightToolbar) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.secondaryContainer.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                  ),
                  child: Text(
                    strings.readOnly,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: scheme.onSecondaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
              if (inFiles) ...[
                if (!isUltraTight) ...[
                  const SizedBox(width: 8),
                  Flexible(
                    flex: 2,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: isTightToolbar ? 168 : 248,
                        minWidth: isTightToolbar ? 88 : 120,
                        maxHeight: caps.isTouchPrimary ? 40 : 34,
                      ),
                      child: buildSearchField(closeOnClear: false),
                    ),
                  ),
                ] else if (!showExpandedNarrowSearch)
                  IconButton(
                    tooltip: strings.searchAction,
                    visualDensity: density,
                    onPressed: () {
                      _updateState(() => _narrowPrimarySearchOpen = true);
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted) _searchFocus.requestFocus();
                      });
                    },
                    icon: Icon(
                      state.isSearching || _activeTab.localFilter.isNotEmpty
                          ? Icons.travel_explore
                          : Icons.search,
                      size: iconSize,
                      color:
                          state.isSearching || _activeTab.localFilter.isNotEmpty
                          ? scheme.primary
                          : null,
                    ),
                  ),
                const SizedBox(width: 4),
                if (!isTightToolbar) ...[
                  if (isLocal)
                    IconButton(
                      tooltip: _showHiddenFiles
                          ? (strings.hideDotfiles)
                          : (strings.showHiddenDotfiles),
                      visualDensity: density,
                      onPressed: () => _updateState(
                        () => _showHiddenFiles = !_showHiddenFiles,
                      ),
                      icon: Icon(
                        _showHiddenFiles
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: iconSize,
                        color: _showHiddenFiles ? scheme.primary : null,
                      ),
                    ),
                  if (isGridView)
                    Builder(
                      builder: (btnCtx) => IconButton(
                        tooltip: strings.sortOrderTooltip,
                        visualDensity: density,
                        onPressed: () async {
                          final box = btnCtx.findRenderObject() as RenderBox?;
                          final anchor = box == null
                              ? const Offset(900, 92)
                              : box.localToGlobal(
                                  Offset(box.size.width, box.size.height),
                                );
                          final picked = await showOrbisFrostedMenu(
                            context: context,
                            anchorPosition: anchor,
                            minWidth: 184,
                            maxWidth: 232,
                            alignRight: true,
                            entries: <OrbisMenuEntry>[
                              for (final (field, label, icon)
                                  in <(SortField, String, IconData)>[
                                    (
                                      SortField.name,
                                      strings.sortName,
                                      Icons.sort_by_alpha_rounded,
                                    ),
                                    (
                                      SortField.size,
                                      strings.sortSize,
                                      Icons.data_usage_rounded,
                                    ),
                                    (
                                      SortField.modifiedAt,
                                      strings.sortModified,
                                      Icons.schedule_rounded,
                                    ),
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
                              notifier.sortBy(field);
                              break;
                            }
                          }
                        },
                        icon: Icon(Icons.sort_rounded, size: iconSize),
                      ),
                    ),
                ],
                IconButton(
                  tooltip: isGridView
                      ? strings.switchToList
                      : strings.switchToGrid,
                  visualDensity: density,
                  onPressed: _toggleViewMode,
                  icon: Icon(
                    isGridView
                        ? Icons.view_list_outlined
                        : Icons.grid_view_outlined,
                    size: iconSize,
                  ),
                ),
                if (!isTightToolbar) ...[
                  IconButton(
                    tooltip: strings.inspectorPane,
                    visualDensity: density,
                    onPressed: () {
                      final next = !_inspectorOpen;
                      _updateState(() => _inspectorOpen = next);
                      if (next && _splitViewOpen) {
                        _setSplitViewOpen(false);
                      }
                      if (next && MediaQuery.sizeOf(context).width < 1480) {
                        ref
                            .read(transferDrawerProvider.notifier)
                            .setOpen(false);
                      }
                    },
                    icon: Icon(
                      _inspectorOpen ? Icons.info : Icons.info_outline,
                      size: iconSize,
                      color: _inspectorOpen ? scheme.primary : null,
                    ),
                  ),
                  if (hasOfflineTools)
                    IconButton(
                      tooltip: strings.cloudOfflineDownload,
                      visualDensity: density,
                      onPressed: () => showOfflineDownloadDialog(
                        context: context,
                        ref: ref,
                        targetPath: state.path,
                        serverId: activeServerId,
                      ),
                      icon: Icon(Icons.cloud_download_outlined, size: iconSize),
                    ),
                  if (!isLocal)
                    IconButton(
                      tooltip: perms.canWrite
                          ? strings.uploadFile
                          : (strings.readOnlyAccount),
                      visualDensity: density,
                      onPressed: perms.canWrite
                          ? () => _promptUpload(context, ref, state.path)
                          : null,
                      icon: Icon(Icons.upload_file_outlined, size: iconSize),
                    ),
                  if (!isLocal && !caps.isTouchPrimary)
                    IconButton(
                      tooltip: perms.canWrite
                          ? strings.uploadFolder
                          : (strings.readOnlyAccount),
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
                      icon: Icon(
                        Icons.drive_folder_upload_outlined,
                        size: iconSize,
                      ),
                    ),
                  IconButton(
                    tooltip: perms.canWrite
                        ? strings.newFolder
                        : (strings.readOnlyCannotCreateFolder),
                    visualDensity: density,
                    onPressed: perms.canWrite
                        ? () => _promptNewFolder(context, ref)
                        : null,
                    icon: Icon(
                      Icons.create_new_folder_outlined,
                      size: iconSize,
                    ),
                  ),
                ] else
                  Builder(
                    builder: (btnCtx) => IconButton(
                      tooltip: strings.moreActions,
                      visualDensity: density,
                      onPressed: () async {
                        final box = btnCtx.findRenderObject() as RenderBox?;
                        final anchor = box == null
                            ? const Offset(360, 92)
                            : box.localToGlobal(
                                Offset(box.size.width, box.size.height),
                              );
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
                            if (!isLocal &&
                                !caps.isTouchPrimary &&
                                perms.canWrite)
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
                                  label: _showHiddenFiles
                                      ? strings.hideDotfiles
                                      : strings.showHiddenDotfiles,
                                  icon: _showHiddenFiles
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                ),
                              ),
                            if (isGridView) ...[
                              const OrbisMenuDivider(),
                              for (final (field, label, icon)
                                  in <(SortField, String, IconData)>[
                                    (
                                      SortField.name,
                                      strings.sortName,
                                      Icons.sort_by_alpha_rounded,
                                    ),
                                    (
                                      SortField.size,
                                      strings.sortSize,
                                      Icons.data_usage_rounded,
                                    ),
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
                                icon: _inspectorOpen
                                    ? Icons.info
                                    : Icons.info_outline,
                                checked: _inspectorOpen,
                              ),
                            ),
                          ],
                        );
                        if (picked == null || !context.mounted) return;
                        switch (picked) {
                          case 'new_folder':
                            await _promptNewFolder(context, ref);
                          case 'upload':
                            await _promptUpload(context, ref, state.path);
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
                            _updateState(
                              () => _showHiddenFiles = !_showHiddenFiles,
                            );
                          case 'sort_name':
                            notifier.sortBy(SortField.name);
                          case 'sort_size':
                            notifier.sortBy(SortField.size);
                          case 'sort_modifiedAt':
                            notifier.sortBy(SortField.modifiedAt);
                          case 'inspector':
                            final next = !_inspectorOpen;
                            _updateState(() => _inspectorOpen = next);
                            if (next && _splitViewOpen) {
                              _setSplitViewOpen(false);
                            }
                            if (next &&
                                MediaQuery.sizeOf(context).width < 1480) {
                              ref
                                  .read(transferDrawerProvider.notifier)
                                  .setOpen(false);
                            }
                        }
                      },
                      icon: Icon(Icons.more_horiz_rounded, size: iconSize),
                    ),
                  ),
              ],
            ],
          );
        },
      ),
    );
  }
}
