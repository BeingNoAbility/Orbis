part of '../desktop_shell.dart';

/// File actions, clipboard/split-pane transfers, share links, and dialogs.
extension _DesktopShellActions on _DesktopShellState {
  void _open(FileEntry entry) {
    BrowserEntryActions.openEntry(
      context,
      ref,
      entry,
      onOpenEntry: widget.onOpenEntry,
      beforeEnterDir: () {
        _clearFilterState();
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
    final strings = ref.read(appStringsProvider);
    final confirmed = await confirmDeleteEntries(
      context: context,
      strings: strings,
      entries: entries,
      isLocal: ref.read(isLocalStorageActiveProvider),
    );
    if (!confirmed) return;
    await ref.read(browserProvider.notifier).delete(entries);
    _clearSelection();
  }

  Future<void> _batchDownload(
    BuildContext context,
    WidgetRef ref,
    List<FileEntry> entries,
  ) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null || serverId == kLocalServerId || entries.isEmpty) {
      return;
    }
    final dirs = entries.where((e) => e.isDir).toList(growable: false);
    final files = entries.where((e) => !e.isDir).toList(growable: false);
    if (dirs.isEmpty && files.length == 1) {
      await _enqueueDownload(context, ref, files.first);
      return;
    }
    final strings = ref.read(appStringsProvider);
    final fallbackDir = ref.read(browserProvider).path;
    final dirPath = await NativeFileBridge.pickDirectoryPath(
      title: strings.l10n.chooseDownloadFolder,
    );
    if (dirPath == null || dirPath.trim().isEmpty || !context.mounted) return;
    final grouped = BrowserEntryActions.groupEntriesByParentDir(
      entries,
      fallbackDir: fallbackDir,
    );
    final outcome =
        await BrowserEntryActions.transferGroupsWithConflictResolution(
          context,
          ref,
          srcServerId: serverId,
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
    if (!context.mounted) return;
    if (executedCount == 0 && skippedCount > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(strings.l10n.conflictAllSkipped(skippedCount))),
      );
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          queuedTasks > 0
              ? strings.l10n.queuedFileSForDownload(queuedTasks)
              : strings.emptyFolder,
        ),
      ),
    );
  }

  Future<void> _enqueueDownload(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
  ) async {
    if (entry.isDir) {
      await _batchDownload(context, ref, <FileEntry>[entry]);
      return;
    }
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    final strings = ref.read(appStringsProvider);
    final defaultPath =
        '${Directory.systemTemp.path}${Platform.pathSeparator}${entry.name}';
    final outcome = await NativeFileBridge.pickSaveFileOutcome(
      suggestedName: entry.name,
      title: strings.l10n.saveFileAs,
    );
    if (outcome.status == NativePickerStatus.cancelled) return;
    var target = outcome.singlePath;
    if (outcome.status == NativePickerStatus.unavailable && context.mounted) {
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
          serverId: serverId,
          remotePath: entry.path,
          localPath: target,
        );
    ref.read(transferDrawerProvider.notifier).setOpen(true);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(strings.l10n.queuedDownload(entry.name, target))),
    );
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
    await BrowserEntryActions.pasteClipboardWithConflictResolution(
      context,
      ref,
      openTransferDrawer: true,
    );
  }

  Future<void> _transferToSplitPane(
    BuildContext context,
    List<FileEntry> targets, {
    required bool isMove,
  }) async {
    final srcSid = ref.read(activeServerIdProvider);
    if (srcSid == null || targets.isEmpty) return;
    final state = ref.read(browserProvider);
    final strings = ref.read(appStringsProvider);
    final grouped = BrowserEntryActions.groupEntriesByParentDir(
      targets,
      fallbackDir: state.path,
    );
    final actionableEntries = <String, List<String>>{
      for (final g in grouped.entries)
        if (!(srcSid == _splitServerId && isMove && g.key == _splitPath))
          g.key: g.value,
    };
    if (actionableEntries.isEmpty) return;
    if (!context.mounted) return;
    final outcome =
        await BrowserEntryActions.transferGroupsWithConflictResolution(
          context,
          ref,
          srcServerId: srcSid,
          entriesByDir: actionableEntries,
          dstServerId: _splitServerId,
          dstDir: _splitPath,
          isMove: isMove,
          openTransferDrawer: true,
        );
    if (outcome.cancelled) return;
    if (outcome.hasError) {
      if (outcome.executedCount > 0) {
        _clearSelection();
        _splitRefreshTick.value += 1;
      }
      return;
    }
    final executedCount = outcome.executedCount;
    final skippedCount = outcome.skippedCount;
    final queuedTasks = outcome.queuedTasks;
    _clearSelection();
    if (executedCount > 0) {
      _splitRefreshTick.value += 1;
    }
    if (!context.mounted) return;
    if (executedCount == 0 && skippedCount > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(strings.l10n.conflictAllSkipped(skippedCount))),
      );
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          queuedTasks > 0
              ? (strings.l10n.queuedFileSForTransfer(queuedTasks))
              : isMove
              ? (strings.l10n.movedItemSToRight(executedCount))
              : (strings.l10n.copiedItemSToRight(executedCount)),
        ),
      ),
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
    if (outcome.cancelled || outcome.hasError) {
      return false;
    }
    if (context.mounted) {
      final s = ref.read(appStringsProvider);
      if (outcome.executedCount == 0 && outcome.skippedCount > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(s.l10n.conflictAllSkipped(outcome.skippedCount)),
          ),
        );
      } else if (outcome.executedCount > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              outcome.queuedTasks > 0
                  ? s.l10n.queuedFileSForTransfer(outcome.queuedTasks)
                  : isMove
                  ? s.l10n.movedItemSHere(outcome.executedCount)
                  : s.l10n.copiedItemSHere(outcome.executedCount),
            ),
          ),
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
    return BrowserEntryActions.promptMoveOrCopy(
      context,
      ref,
      targets: targets,
      isCopy: isCopy,
      openTransferDrawer: true,
      onCompleted: _clearSelection,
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

  Future<void> _promptNewFolder(BuildContext context, WidgetRef ref) =>
      BrowserEntryActions.promptNewFolder(context, ref);

  Future<void> _promptRename(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
  ) => BrowserEntryActions.promptRename(context, ref, entry);
}
