part of '../desktop_shell.dart';

/// File actions, clipboard/split-pane transfers, share links, and dialogs.
extension _DesktopShellActions on _DesktopShellState {
  void _open(FileEntry entry) {
    BrowserEntryActions.openEntry(
      context,
      ref,
      entry,
      onOpenEntry: widget.onOpenEntry,
      onEnteredDir: () {
        if (!mounted) return;
        _clearFilterState(reloadIfSearching: false);
        _clearSelection();
      },
    );
  }

  Future<void> _handleAction(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
    String action,
  ) async {
    switch (action) {
      case 'preview':
        ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
        widget.onOpenEntry(entry);
      case 'remote_copy':
        _stageRemoteClipboard(entry, isCut: false);
      case 'remote_cut':
        _stageRemoteClipboard(entry, isCut: true);
      case 'remote_paste':
        await _pasteRemoteClipboard(context);
      case 'remote_move':
        await _promptMoveEntry(context, entry);
      case 'remote_copy_to':
        await _promptMoveEntry(context, entry, isCopy: true);
      case 'copy_to_other_pane':
        final state = ref.read(browserProvider);
        final sel = _selectedEntries(state);
        final targets = sel.any((e) => e.path == entry.path)
            ? sel
            : <FileEntry>[entry];
        await _transferToSplitPane(context, targets, isMove: false);
      case 'move_to_other_pane':
        final state = ref.read(browserProvider);
        final sel = _selectedEntries(state);
        final targets = sel.any((e) => e.path == entry.path)
            ? sel
            : <FileEntry>[entry];
        await _transferToSplitPane(context, targets, isMove: true);
      case 'open_external':
        await _openExternally(context, ref, entry);
      case 'share_link':
        await _openShareDialog(context, entry);
      case 'copy_link':
        await _copyStreamLink(context, ref, entry);
      case 'download':
        await _enqueueDownload(context, ref, entry);
      case 'rename':
        await _promptRename(context, ref, entry);
      case 'delete':
        await _confirmAndDelete(context, <FileEntry>[entry]);
    }
  }

  Future<void> _confirmAndDelete(
    BuildContext context,
    List<FileEntry> entries,
  ) async {
    if (entries.isEmpty) return;
    final serverId = ref.read(activeServerIdProvider);
    final undoNotifier = ref.read(desktopFileUndoProvider.notifier);
    final browserNotifier = ref.read(browserProvider.notifier);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final strings = ref.read(appStringsProvider);
    final confirmed = await confirmDeleteEntries(
      context: context,
      strings: strings,
      entries: entries,
      isLocal: ref.read(isLocalStorageActiveProvider),
    );
    if (!confirmed) return;
    final ok = await browserNotifier.delete(entries);
    if (ok) {
      if (serverId != null) {
        undoNotifier.invalidateDeletedPaths(
          serverId,
          entries.map((e) => e.path).toList(growable: false),
        );
      }
      if (messenger != null && messenger.mounted) {
        messenger.hideCurrentSnackBar();
      }
    }
    if (mounted) {
      _clearSelection();
    }
  }

  Future<void> _batchDownload(
    BuildContext context,
    WidgetRef ref,
    List<FileEntry> entries,
  ) => BrowserEntryActions.downloadEntries(
    context,
    ref,
    entries: entries,
    fallbackSrcDir: ref.read(browserProvider).path,
    openTransferDrawer: true,
  );

  Future<void> _enqueueDownload(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
  ) => BrowserEntryActions.downloadEntries(
    context,
    ref,
    entries: <FileEntry>[entry],
    fallbackSrcDir: ref.read(browserProvider).path,
    openTransferDrawer: true,
  );

  DesktopDropDecision _evaluatePrimaryDrop(
    DesktopDragPayload payload,
    String dstDir,
  ) {
    final dstSid = ref.read(activeServerIdProvider);
    if (dstSid == null) {
      return const DesktopDropDecision(
        accepted: false,
        isMove: false,
        reason: 'readonly',
      );
    }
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
              ref.read(activeDirectoryPermissionsProvider))
        : ref.read(activeDirectoryPermissionsProvider);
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

  void _showTransferOutcomeSnackBar(
    BuildContext context, {
    required String message,
    UndoableFileAction? undoAction,
  }) {
    if (!context.mounted) return;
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

  Future<void> _handleDropIntoPrimary(
    BuildContext context,
    DesktopDragPayload payload,
    String dstDir, {
    required bool isMove,
  }) async {
    final dstSid = ref.read(activeServerIdProvider);
    if (dstSid == null || payload.entries.isEmpty) return;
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
    if (actionableEntries.isEmpty || !context.mounted) return;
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
          payload.sourcePane == BrowserPaneId.primary &&
          mounted) {
        _clearSelection();
      }
      return;
    }
    if (payload.sourcePane == BrowserPaneId.primary && mounted) {
      _clearSelection();
    }
    if (!context.mounted) return;
    final strings = ref.read(appStringsProvider);
    if (outcome.executedCount == 0 && outcome.skippedCount > 0) {
      _showTransferOutcomeSnackBar(
        context,
        message: strings.l10n.conflictAllSkipped(outcome.skippedCount),
      );
      return;
    }
    if (outcome.executedCount > 0) {
      _showTransferOutcomeSnackBar(
        context,
        message: outcome.queuedTasks > 0
            ? strings.l10n.queuedFileSForTransfer(outcome.queuedTasks)
            : isMove
            ? strings.l10n.movedItemSHere(outcome.executedCount)
            : strings.l10n.copiedItemSHere(outcome.executedCount),
        undoAction: undoAction,
      );
    }
  }

  Future<void> _handleDropIntoSidebar(
    BuildContext context,
    DesktopDragPayload payload, {
    required String dstServerId,
    required String dstDir,
    required bool isMove,
  }) async {
    if (payload.entries.isEmpty) return;
    final grouped = BrowserEntryActions.groupEntriesByParentDir(
      payload.entries,
      fallbackDir: payload.fallbackSrcDir,
    );
    final actionableEntries = <String, List<String>>{
      for (final g in grouped.entries)
        if (!(payload.srcServerId == dstServerId &&
            isMove &&
            normalizeBoundaryPath(g.key) == normalizeBoundaryPath(dstDir)))
          g.key: g.value,
    };
    if (actionableEntries.isEmpty || !context.mounted) return;
    final undoNotifier = ref.read(desktopFileUndoProvider.notifier);
    final repo = ref.read(coreRepositoryProvider);
    final outcome =
        await BrowserEntryActions.transferGroupsWithConflictResolution(
          context,
          ref,
          srcServerId: payload.srcServerId,
          entriesByDir: actionableEntries,
          dstServerId: dstServerId,
          dstDir: dstDir,
          isMove: isMove,
          openTransferDrawer: true,
        );
    if (outcome.cancelled) return;
    final undoAction = await recordUndoableDesktopTransferWith(
      undoNotifier: undoNotifier,
      repo: repo,
      srcServerId: payload.srcServerId,
      dstServerId: dstServerId,
      dstDir: dstDir,
      isMove: isMove,
      outcome: outcome,
    );
    if (outcome.hasError) {
      if (outcome.executedCount > 0 &&
          payload.sourcePane == BrowserPaneId.primary &&
          mounted) {
        _clearSelection();
      }
      return;
    }
    if (payload.sourcePane == BrowserPaneId.primary && mounted) {
      _clearSelection();
    }
    if (!context.mounted) return;
    final strings = ref.read(appStringsProvider);
    if (outcome.executedCount == 0 && outcome.skippedCount > 0) {
      _showTransferOutcomeSnackBar(
        context,
        message: strings.l10n.conflictAllSkipped(outcome.skippedCount),
      );
      return;
    }
    if (outcome.executedCount > 0) {
      final servers =
          ref.read(serverListProvider).value ?? const <ServerConfig>[];
      final dstName = dstServerId == kLocalServerId
          ? strings.l10n.localStorage
          : servers
                    .where((s) => s.id == dstServerId)
                    .map((s) => s.name)
                    .firstOrNull ??
                dstServerId;
      _showTransferOutcomeSnackBar(
        context,
        message: outcome.queuedTasks > 0
            ? strings.l10n.queuedTransferS(outcome.queuedTasks, dstName)
            : isMove
            ? strings.l10n.movedItemSTo(outcome.executedCount, dstName, dstDir)
            : strings.l10n.copiedItemSTo(
                outcome.executedCount,
                dstName,
                dstDir,
              ),
        undoAction: undoAction,
      );
    }
  }

  void _stageEntriesToClipboard(
    List<FileEntry> targets, {
    required bool isCut,
  }) {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null || targets.isEmpty) return;
    final state = ref.read(browserProvider);
    ref
        .read(remoteClipboardProvider.notifier)
        .setEntries(
          serverId: serverId,
          fallbackDir: state.path,
          entries: targets,
          isCut: isCut,
        );
    final strings = ref.read(appStringsProvider);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isCut
                ? (strings.l10n.cutItemSPressCtrl(targets.length))
                : (strings.l10n.copiedItemSPressCtrl(targets.length)),
          ),
        ),
      );
    }
  }

  void _stageRemoteClipboard(FileEntry entry, {required bool isCut}) {
    final state = ref.read(browserProvider);
    final selected = _selectedEntries(state);
    final targets = selected.any((e) => e.path == entry.path)
        ? selected
        : <FileEntry>[entry];
    _stageEntriesToClipboard(targets, isCut: isCut);
  }

  Future<void> _pasteRemoteClipboard(BuildContext context) async {
    final undoNotifier = ref.read(desktopFileUndoProvider.notifier);
    final repo = ref.read(coreRepositoryProvider);
    await BrowserEntryActions.pasteClipboardWithConflictResolution(
      context,
      ref,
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
            if (outcome.hasError || !context.mounted) return;
            final strings = ref.read(appStringsProvider);
            final crossSite = srcServerId != dstServerId;
            _showTransferOutcomeSnackBar(
              context,
              message: crossSite || outcome.queuedTasks > 0
                  ? strings.l10n.queuedItemSForTransfer(outcome.executedCount)
                  : isMove
                  ? strings.l10n.movedItemSHere(outcome.executedCount)
                  : strings.l10n.copiedItemSHere(outcome.executedCount),
              undoAction: undoAction,
            );
          },
    );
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
    final state = ref.read(browserProvider);
    final strings = ref.read(appStringsProvider);
    final grouped = BrowserEntryActions.groupEntriesByParentDir(
      targets,
      fallbackDir: state.path,
    );
    final actionableEntries = <String, List<String>>{
      for (final g in grouped.entries)
        if (!(srcSid == splitServerId && isMove && g.key == splitPath))
          g.key: g.value,
    };
    if (actionableEntries.isEmpty) return;
    if (!context.mounted) return;
    final undoNotifier = ref.read(desktopFileUndoProvider.notifier);
    final repo = ref.read(coreRepositoryProvider);
    final outcome =
        await BrowserEntryActions.transferGroupsWithConflictResolution(
          context,
          ref,
          srcServerId: srcSid,
          entriesByDir: actionableEntries,
          dstServerId: splitServerId,
          dstDir: splitPath,
          isMove: isMove,
          openTransferDrawer: true,
        );
    if (outcome.cancelled) return;
    final undoAction = await recordUndoableDesktopTransferWith(
      undoNotifier: undoNotifier,
      repo: repo,
      srcServerId: srcSid,
      dstServerId: splitServerId,
      dstDir: splitPath,
      isMove: isMove,
      outcome: outcome,
    );
    if (outcome.hasError) {
      if (outcome.executedCount > 0 && mounted) {
        _clearSelection();
      }
      return;
    }
    final executedCount = outcome.executedCount;
    final skippedCount = outcome.skippedCount;
    final queuedTasks = outcome.queuedTasks;
    if (mounted) {
      _clearSelection();
    }
    if (!context.mounted) return;
    if (executedCount == 0 && skippedCount > 0) {
      _showTransferOutcomeSnackBar(
        context,
        message: strings.l10n.conflictAllSkipped(skippedCount),
      );
      return;
    }
    _showTransferOutcomeSnackBar(
      context,
      message: queuedTasks > 0
          ? strings.l10n.queuedFileSForTransfer(queuedTasks)
          : isMove
          ? strings.l10n.movedItemSToRight(executedCount)
          : strings.l10n.copiedItemSToRight(executedCount),
      undoAction: undoAction,
    );
  }

  Future<bool> _transferEntriesToPrimary(
    BuildContext context, {
    required String srcServerId,
    required Map<String, List<String>> entriesByDir,
    required bool isMove,
  }) async {
    final dstSid = ref.read(activeServerIdProvider);
    if (dstSid == null) return false;
    final dstDir = ref.read(browserProvider).path;
    final actionableEntries = <String, List<String>>{
      for (final g in entriesByDir.entries)
        if (!(srcServerId == dstSid && isMove && g.key == dstDir))
          g.key: g.value,
    };
    if (actionableEntries.isEmpty) return false;
    final undoNotifier = ref.read(desktopFileUndoProvider.notifier);
    final repo = ref.read(coreRepositoryProvider);
    final outcome =
        await BrowserEntryActions.transferGroupsWithConflictResolution(
          context,
          ref,
          srcServerId: srcServerId,
          entriesByDir: actionableEntries,
          dstServerId: dstSid,
          dstDir: dstDir,
          isMove: isMove,
          openTransferDrawer: true,
        );
    if (outcome.cancelled) {
      return false;
    }
    final undoAction = await recordUndoableDesktopTransferWith(
      undoNotifier: undoNotifier,
      repo: repo,
      srcServerId: srcServerId,
      dstServerId: dstSid,
      dstDir: dstDir,
      isMove: isMove,
      outcome: outcome,
    );
    if (outcome.hasError) {
      return false;
    }
    if (context.mounted) {
      final s = ref.read(appStringsProvider);
      if (outcome.executedCount == 0 && outcome.skippedCount > 0) {
        _showTransferOutcomeSnackBar(
          context,
          message: s.l10n.conflictAllSkipped(outcome.skippedCount),
        );
      } else if (outcome.executedCount > 0) {
        _showTransferOutcomeSnackBar(
          context,
          message: outcome.queuedTasks > 0
              ? s.l10n.queuedFileSForTransfer(outcome.queuedTasks)
              : isMove
              ? s.l10n.movedItemSHere(outcome.executedCount)
              : s.l10n.copiedItemSHere(outcome.executedCount),
          undoAction: undoAction,
        );
      }
    }
    return outcome.executedCount > 0;
  }

  Future<void> _promptMoveEntry(
    BuildContext context,
    FileEntry entry, {
    bool isCopy = false,
  }) {
    final state = ref.read(browserProvider);
    final selected = _selectedEntries(state);
    final targets = selected.any((e) => e.path == entry.path)
        ? selected
        : <FileEntry>[entry];
    final undoNotifier = ref.read(desktopFileUndoProvider.notifier);
    final repo = ref.read(coreRepositoryProvider);
    return BrowserEntryActions.promptMoveOrCopy(
      context,
      ref,
      targets: targets,
      isCopy: isCopy,
      openTransferDrawer: true,
      onCompleted: _clearSelection,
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
            final undoAction = await recordUndoableDesktopTransferWith(
              undoNotifier: undoNotifier,
              repo: repo,
              srcServerId: srcServerId,
              dstServerId: dstServerId,
              dstDir: dstDir,
              isMove: isMove,
              outcome: outcome,
            );
            if (outcome.hasError || !context.mounted) return;
            final strings = ref.read(appStringsProvider);
            _showTransferOutcomeSnackBar(
              context,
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

  Future<void> _promptCustomSpeedLimit(BuildContext context) async {
    final strings = ref.read(appStringsProvider);
    final currentMb = _speedLimitBps > 0
        ? (_speedLimitBps / (1024 * 1024)).toStringAsFixed(1)
        : '';
    final raw = await showOrbisTextDialog(
      context: context,
      strings: strings,
      title: strings.l10n.customTransferSpeedLimit,
      label: strings.l10n.limitInMbS0,
      initial: currentMb,
    );
    if (raw == null) return;
    final parsed = double.tryParse(raw.trim());
    if (parsed == null || parsed < 0) return;
    final bps = parsed <= 0 ? 0 : (parsed * 1024 * 1024).round();
    _updateState(() => _speedLimitBps = bps);
    await ref.read(transferListProvider.notifier).setSpeedLimit(bps);
  }

  Future<void> _openShareDialog(BuildContext context, FileEntry entry) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    await showOrbisShareDialog(
      context: context,
      ref: ref,
      serverId: serverId,
      entry: entry,
    );
  }

  Future<void> _copyStreamLink(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
  ) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    final strings = ref.read(appStringsProvider);
    final url = await ref
        .read(coreRepositoryProvider)
        .resolvePlaybackUrl(serverId: serverId, path: entry.path);
    await Clipboard.setData(ClipboardData(text: url));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(strings.l10n.copiedLocalProxyStreamUrl(entry.name)),
      ),
    );
  }

  Future<void> _openExternally(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
  ) => BrowserEntryActions.openExternally(
    context,
    ref,
    entry,
    openTransferDrawerOnDownload: true,
  );

  Future<void> _promptUpload(
    BuildContext context,
    WidgetRef ref,
    String currentDir,
  ) => BrowserEntryActions.promptUpload(
    context,
    ref,
    currentDir: currentDir,
    allowManualPathFallback: true,
    openTransferDrawer: true,
  );

  Future<void> _promptNewFolder(BuildContext context, WidgetRef ref) async {
    final undoNotifier = ref.read(desktopFileUndoProvider.notifier);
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
      if (context.mounted) {
        final strings = ref.read(appStringsProvider);
        _showTransferOutcomeSnackBar(
          context,
          message: strings.l10n.createdFolderToast(created.folderName),
          undoAction: action,
        );
      }
    } else {
      undoNotifier.notifyDirectoryMutation(
        serverId: created.serverId,
        affectedDirs: <String>[created.parentDir],
      );
    }
  }

  Future<void> _promptRename(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
  ) async {
    final undoNotifier = ref.read(desktopFileUndoProvider.notifier);
    final renamed = await BrowserEntryActions.promptRename(context, ref, entry);
    if (renamed == null) return;
    final action = undoNotifier.recordRename(
      serverId: renamed.serverId,
      parentDir: renamed.parentDir,
      oldName: renamed.oldName,
      newName: renamed.newName,
    );
    if (context.mounted) {
      final strings = ref.read(appStringsProvider);
      _showTransferOutcomeSnackBar(
        context,
        message: strings.l10n.renamedItemToast(renamed.newName),
        undoAction: action,
      );
    }
  }
}
