part of '../desktop_shell.dart';

/// Keyboard shortcut dispatcher and desktop toolbar chrome.
extension _DesktopShellToolbar on _DesktopShellState {
  KeyEventResult _handleKeyEvent(
    BuildContext context,
    KeyEvent event,
    BrowserState state,
  ) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final focusedWidget = FocusManager.instance.primaryFocus?.context?.widget;
    final editingText =
        _searchFocus.hasFocus ||
        focusedWidget is EditableText ||
        FocusManager.instance.primaryFocus?.context
                ?.findAncestorWidgetOfExactType<EditableText>() !=
            null;
    if (editingText) return KeyEventResult.ignored;

    final notifier = ref.read(browserProvider.notifier);
    final shortcuts = ref.read(appSettingsProvider).shortcuts;
    bool hit(String id, String fallback) =>
        ShortcutMatcher.matchesEvent(event, shortcuts[id] ?? fallback);

    if (hit('toggleTransfers', 'Ctrl+J')) {
      _toggleTransferDrawer();
      return KeyEventResult.handled;
    }
    if (_splitViewOpen && _splitScopeNode.hasFocus) {
      // Secondary Split View pane owns its own scoped file shortcuts.
      if (hit('toggleSplitView', 'Ctrl+\\')) {
        _updateState(() => _splitViewOpen = false);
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
    if (hit('refresh', 'F5')) {
      notifier.refresh();
      return KeyEventResult.handled;
    }
    if (hit('focusSearch', 'Ctrl+F')) {
      _searchFocus.requestFocus();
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
      _updateState(() {
        _splitViewOpen = !_splitViewOpen;
        if (_splitViewOpen) _inspectorOpen = false;
      });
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
        final strings = ref.read(appStringsProvider);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              !perms.canWrite
                  ? (strings.l10n.currentFolderOrSiteIs)
                  : (strings.l10n.cannotPasteClipboardItemsHere),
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
      _clearFilterState();
      if (!state.isAtRoot) {
        notifier.goUp();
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
      if (primaryFocus == _shellFocus || primaryFocus == null) {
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
    final strings = ref.watch(appStringsProvider);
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
        ? (strings.l10n.local)
        : (activeServer?.name ?? (strings.l10n.home));
    final inFiles = _section == DesktopContentSection.files;
    final activeServerId = ref.watch(activeServerIdProvider);
    final pathSegments = state.path
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    final canFavoriteCurrentDir =
        inFiles && activeServerId != null && pathSegments.isNotEmpty;
    final isCurrentDirStarred =
        canFavoriteCurrentDir &&
        ref.watch(libraryProvider).isFavorite(activeServerId, state.path);
    final canGoBack =
        _activeTab.navBackStack.isNotEmpty || !inFiles || !state.isAtRoot;
    final canGoForward = _activeTab.navForwardStack.isNotEmpty;

    return Container(
      height: caps.isTouchPrimary ? 60 : 54,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      color: AppTheme.chromeSurface(context),
      child: Row(
        children: [
          IconButton(
            tooltip: strings.l10n.backAltLeft,
            visualDensity: density,
            onPressed: canGoBack ? _navigateBack : null,
            icon: Icon(Icons.arrow_back_rounded, size: iconSize),
          ),
          IconButton(
            tooltip: strings.l10n.forwardAltRight,
            visualDensity: density,
            onPressed: canGoForward ? _navigateForward : null,
            icon: Icon(Icons.arrow_forward_rounded, size: iconSize),
          ),
          if (inFiles)
            IconButton(
              tooltip: state.isAtRoot
                  ? (strings.l10n.allLocations2)
                  : strings.backToParent,
              visualDensity: density,
              onPressed: state.isAtRoot
                  ? () => _openSection(DesktopContentSection.hub)
                  : notifier.goUp,
              icon: Icon(Icons.arrow_upward, size: iconSize),
            ),
          const SizedBox(width: 4),
          Expanded(
            flex: 3,
            child: inFiles
                ? BreadcrumbBar(
                    path: state.path,
                    hubLabel: strings.l10n.all2,
                    onOpenHub: () => _openSection(DesktopContentSection.hub),
                    rootLabel: rootCrumbLabel,
                    onNavigate: notifier.navigateTo,
                    onRefresh: notifier.refresh,
                    isFavorite: isCurrentDirStarred,
                    favoriteTooltip: isCurrentDirStarred
                        ? (strings.l10n.removeFolderFromFavorites)
                        : (strings.l10n.addFolderToFavorites2),
                    onToggleFavorite: canFavoriteCurrentDir
                        ? () {
                            final folderEntry = FileEntry(
                              name: pathSegments.last,
                              path: state.path,
                              isDir: true,
                              size: 0,
                              modifiedAt:
                                  DateTime.now().millisecondsSinceEpoch ~/ 1000,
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
                          DesktopContentSection.favorites => Icons.star_rounded,
                          DesktopContentSection.history =>
                            Icons.history_rounded,
                          DesktopContentSection.files => Icons.folder_outlined,
                        },
                        size: 17,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        switch (_section) {
                          DesktopContentSection.hub =>
                            strings.l10n.allLocations,
                          DesktopContentSection.favorites =>
                            strings.l10n.favorites3,
                          DesktopContentSection.history =>
                            strings.l10n.recentHistory,
                          DesktopContentSection.files => rootCrumbLabel,
                        },
                        style: Theme.of(context).textTheme.titleSmall
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
          ),
          if (inFiles && perms.isReadOnly) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: scheme.secondaryContainer.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(AppTheme.radiusSm),
              ),
              child: Text(
                strings.l10n.readOnly,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: scheme.onSecondaryContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
          if (inFiles) ...[
            const SizedBox(width: 8),
            Flexible(
              flex: 2,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: 248,
                  minWidth: 120,
                  maxHeight: caps.isTouchPrimary ? 40 : 34,
                ),
                child: Builder(
                  builder: (context) {
                    final activeServer = ref.watch(activeServerProvider);
                    final supportsDeepSearch =
                        isLocal ||
                        activeServer?.serverType == ServerType.openList;
                    return TextField(
                      controller: _search,
                      focusNode: _searchFocus,
                      decoration: InputDecoration(
                        hintText: supportsDeepSearch
                            ? (strings.l10n.filterPageEnterToSearch)
                            : (strings.l10n.filterCurrentFolder),
                        prefixIcon: Icon(
                          state.isSearching
                              ? Icons.travel_explore
                              : Icons.search,
                          size: 16,
                          color: state.isSearching ? scheme.primary : null,
                        ),
                        contentPadding: const EdgeInsets.symmetric(vertical: 4),
                        suffixIcon:
                            (state.isSearching ||
                                _activeTab.localFilter.isNotEmpty)
                            ? Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (supportsDeepSearch &&
                                      _activeTab.localFilter.isNotEmpty &&
                                      !state.isSearching)
                                    IconButton(
                                      tooltip:
                                          strings.l10n.searchEntireServerEnter,
                                      iconSize: 16,
                                      visualDensity: VisualDensity.compact,
                                      onPressed: () =>
                                          notifier.search(_search.text.trim()),
                                      icon: const Icon(
                                        Icons.keyboard_return_rounded,
                                      ),
                                    ),
                                  IconButton(
                                    tooltip: strings.l10n.clearSearch,
                                    iconSize: 16,
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () {
                                      _search.clear();
                                      _updateState(() {
                                        _activeTab.localFilter = '';
                                        _activeTab.searchText = '';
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
                  },
                ),
              ),
            ),
            const SizedBox(width: 4),
            if (isLocal)
              IconButton(
                tooltip: _showHiddenFiles
                    ? (strings.l10n.hideDotfiles)
                    : (strings.l10n.showHiddenDotfiles),
                visualDensity: density,
                onPressed: () =>
                    _updateState(() => _showHiddenFiles = !_showHiddenFiles),
                icon: Icon(
                  _showHiddenFiles
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: iconSize,
                  color: _showHiddenFiles ? scheme.primary : null,
                ),
              ),
            if (ref.watch(browserGridViewProvider))
              Builder(
                builder: (btnCtx) => IconButton(
                  tooltip: strings.l10n.sortOrderTooltip,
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
            IconButton(
              tooltip: ref.watch(browserGridViewProvider)
                  ? strings.switchToList
                  : strings.switchToGrid,
              visualDensity: density,
              onPressed: _toggleViewMode,
              icon: Icon(
                ref.watch(browserGridViewProvider)
                    ? Icons.view_list_outlined
                    : Icons.grid_view_outlined,
                size: iconSize,
              ),
            ),
            IconButton(
              tooltip: strings.inspectorPane,
              visualDensity: density,
              onPressed: () {
                final next = !_inspectorOpen;
                _updateState(() => _inspectorOpen = next);
                if (next && MediaQuery.sizeOf(context).width < 1480) {
                  ref.read(transferDrawerProvider.notifier).setOpen(false);
                }
              },
              icon: Icon(
                _inspectorOpen ? Icons.info : Icons.info_outline,
                size: iconSize,
                color: _inspectorOpen ? scheme.primary : null,
              ),
            ),
            if (ref.watch(activeOfflineToolsProvider).isNotEmpty &&
                perms.canOfflineDl)
              IconButton(
                tooltip: strings.l10n.cloudOfflineDownload,
                visualDensity: density,
                onPressed: () => showOfflineDownloadDialog(
                  context: context,
                  ref: ref,
                  targetPath: state.path,
                ),
                icon: Icon(Icons.cloud_download_outlined, size: iconSize),
              ),
            IconButton(
              tooltip: perms.canWrite
                  ? strings.uploadFile
                  : (strings.l10n.readOnlyAccount),
              visualDensity: density,
              onPressed: perms.canWrite
                  ? () => _promptUpload(context, ref, state.path)
                  : null,
              icon: Icon(Icons.upload_file_outlined, size: iconSize),
            ),
            if (!isLocal && !caps.isTouchPrimary)
              IconButton(
                tooltip: perms.canWrite
                    ? strings.l10n.uploadFolder
                    : (strings.l10n.readOnlyAccount),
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
                  : (strings.l10n.readOnlyAccount2),
              visualDensity: density,
              onPressed: perms.canWrite
                  ? () => _promptNewFolder(context, ref)
                  : null,
              icon: Icon(Icons.create_new_folder_outlined, size: iconSize),
            ),
          ],
        ],
      ),
    );
  }
}
