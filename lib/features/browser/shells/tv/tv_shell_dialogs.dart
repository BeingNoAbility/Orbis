part of '../tv_shell.dart';

enum _TvSiteManagerResult { closed, switched, scanToPair }

/// TV search dialog, 10-foot Site Manager (with autofocus, Edit/Delete/Add),
/// Favorites modal, Card Action menu, and LAN QR pairing dialog.
extension _TvShellDialogs on _TvShellState {
  Future<void> _openSearchDialog(
    BuildContext context,
    AppStrings strings,
    BrowserState state,
  ) async {
    final keyword = await showDialog<String>(
      context: context,
      builder: (_) => _TvSearchDialog(
        strings: strings,
        initialKeyword: state.searchKeyword,
        isSearching: state.isSearching,
      ),
    );
    if (!mounted) return;
    if (keyword == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _searchPillNode.context != null) {
          _searchPillNode.requestFocus();
        }
      });
      return;
    }
    if (keyword.isEmpty) {
      _parkFocusForDirectoryTransition();
      await ref.read(browserProvider.notifier).clearSearch();
    } else {
      _updateState(() => _selectedBucket = 'ALL');
      _parkFocusForDirectoryTransition();
      await ref.read(browserProvider.notifier).search(keyword);
    }
  }

  Future<void> _openPairingDialog(
    BuildContext context,
    AppStrings strings,
  ) async {
    final repository = ref.read(coreRepositoryProvider);
    var pairingStarted = false;
    try {
      final session = await repository.startTvPairing();
      pairingStarted = true;
      if (!context.mounted) return;
      final pairingUrl = localizedTvPairingUrl(session.url, isZh: strings.isZh);
      var paired = await showDialog<ServerConfig>(
        context: context,
        builder: (_) => TvQrPairingDialog(
          pairingUrl: pairingUrl,
          pin: session.pin,
          isZh: strings.isZh,
          pollPairedServer: repository.takePairedTvServer,
        ),
      );
      paired ??= await repository.takePairedTvServer();
      if (!mounted) return;
      if (paired == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (_pairPillNode.context != null) {
            _pairPillNode.requestFocus();
          } else if (_emptyActionNode.context != null) {
            _emptyActionNode.requestFocus();
          }
        });
        return;
      }
      // Persist via ServerListNotifier so the password is stored in OS Keychain
      // instead of plaintext SQLite, and switch to the newly paired site.
      await ref.read(serverListProvider.notifier).save(paired);
      if (!mounted) return;
      _parkFocusForDirectoryTransition();
      await ref.read(browserProvider.notifier).load(path: '/');
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(strings.l10n.couldNotStartPairingServer(error))),
      );
    } finally {
      if (pairingStarted) {
        unawaited(repository.stopTvPairing().catchError((_) {}));
      }
    }
  }

  Future<void> _openSitePicker(
    BuildContext context,
    List<ServerConfig> servers,
    String? activeId,
    AppStrings strings,
  ) async {
    if (servers.isEmpty) {
      await _openPairingDialog(context, strings);
      return;
    }
    final result = await showDialog<_TvSiteManagerResult>(
      context: context,
      builder: (_) => _TvSiteManagerDialog(strings: strings),
    );
    if (!mounted) return;
    if (result == _TvSiteManagerResult.scanToPair) {
      if (context.mounted) {
        await _openPairingDialog(context, strings);
      }
      return;
    }
    if (result != _TvSiteManagerResult.switched) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _sitePillNode.context != null) {
          _sitePillNode.requestFocus();
        }
      });
    }
  }

  Future<void> _openFavoritesDialog(
    BuildContext context, {
    required AppStrings strings,
    required BrowserState state,
    required FileEntry? focusedEntry,
  }) async {
    final picked = await showDialog<FavoriteItem>(
      context: context,
      builder: (_) => _TvFavoritesDialog(
        strings: strings,
        currentPath: state.path,
        isAtRoot: state.isAtRoot,
        focusedEntry: focusedEntry,
      ),
    );
    if (!mounted) return;
    if (picked != null) {
      _openFavoriteItem(picked);
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _favoritesPillNode.context != null) {
        _favoritesPillNode.requestFocus();
      }
    });
  }

  Future<void> _openCardActionDialog(
    BuildContext context, {
    required AppStrings strings,
    required String serverId,
    required FileEntry entry,
    required FocusNode restoreNode,
    required VoidCallback onOpen,
  }) async {
    final isFavorite = ref
        .read(libraryProvider)
        .isFavorite(serverId, entry.path);
    final action = await showDialog<String>(
      context: context,
      builder: (_) => _TvCardActionDialog(
        strings: strings,
        entry: entry,
        isFavorite: isFavorite,
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'favorite':
        _toggleFavoriteEntry(serverId, entry, strings);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && restoreNode.context != null) {
            restoreNode.requestFocus();
          }
        });
      case 'open':
        onOpen();
      case 'refresh':
        _parkFocusForDirectoryTransition();
        unawaited(ref.read(browserProvider.notifier).refresh());
      default:
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && restoreNode.context != null) {
            restoreNode.requestFocus();
          }
        });
    }
  }
}

/// 10-foot Android TV Site Manager dialog with immediate autofocus on the active
/// site, deterministic row-level Switch / Edit / Delete D-pad controls, and
/// Scan QR / Manual Add actions.
class _TvSiteManagerDialog extends ConsumerStatefulWidget {
  const _TvSiteManagerDialog({required this.strings});

  final AppStrings strings;

  @override
  ConsumerState<_TvSiteManagerDialog> createState() =>
      _TvSiteManagerDialogState();
}

class _TvSiteManagerDialogState extends ConsumerState<_TvSiteManagerDialog> {
  final ScrollController _listScrollController = ScrollController();
  final List<List<FocusNode>> _rowNodes = <List<FocusNode>>[];
  final FocusNode _scanBtnNode = FocusNode(debugLabel: 'tv-site-scan');
  final FocusNode _addBtnNode = FocusNode(debugLabel: 'tv-site-add');
  final FocusNode _closeBtnNode = FocusNode(debugLabel: 'tv-site-close');
  bool _initialFocused = false;

  List<FocusNode> get _footerNodes => <FocusNode>[
    _scanBtnNode,
    _addBtnNode,
    _closeBtnNode,
  ];

  void _syncRowNodes(int count) {
    while (_rowNodes.length < count) {
      final idx = _rowNodes.length;
      _rowNodes.add(<FocusNode>[
        FocusNode(debugLabel: 'tv-site-select-$idx'),
        FocusNode(debugLabel: 'tv-site-edit-$idx'),
        FocusNode(debugLabel: 'tv-site-delete-$idx'),
      ]);
    }
    while (_rowNodes.length > count) {
      final removed = _rowNodes.removeLast();
      for (final node in removed) {
        node.dispose();
      }
    }
  }

  @override
  void dispose() {
    _listScrollController.dispose();
    for (final row in _rowNodes) {
      for (final node in row) {
        node.dispose();
      }
    }
    _scanBtnNode.dispose();
    _addBtnNode.dispose();
    _closeBtnNode.dispose();
    super.dispose();
  }

  void _focusRowOrFooter(int rowIndex, int colIndex) {
    if (_rowNodes.isEmpty) {
      TvLinearFocusHelper.focusAndReveal(
        _footerNodes[colIndex.clamp(0, _footerNodes.length - 1)],
      );
      return;
    }
    if (rowIndex < 0) return;
    if (rowIndex >= _rowNodes.length) {
      TvLinearFocusHelper.focusAndReveal(
        _footerNodes[colIndex.clamp(0, _footerNodes.length - 1)],
      );
      return;
    }
    final safeCol = colIndex.clamp(0, _rowNodes[rowIndex].length - 1);
    final node = _rowNodes[rowIndex][safeCol];
    if (node.context != null) {
      TvLinearFocusHelper.focusAndReveal(node);
      return;
    }
    if (_listScrollController.hasClients) {
      final pos = _listScrollController.position;
      final avgExtent =
          (pos.maxScrollExtent + pos.viewportDimension) /
          math.max(1, _rowNodes.length);
      final desired = (rowIndex * avgExtent - pos.viewportDimension * 0.35)
          .clamp(0.0, pos.maxScrollExtent);
      _listScrollController.jumpTo(desired);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || rowIndex >= _rowNodes.length) return;
      TvLinearFocusHelper.focusAndReveal(_rowNodes[rowIndex][safeCol]);
    });
  }

  Future<void> _editSite(ServerConfig server, int rowIndex) async {
    final updated = await ServerFormDialog.show(context, existing: server);
    if (!mounted) return;
    if (updated != null &&
        updated.id == ref.read(activeServerIdProvider) &&
        (updated.baseUrl != server.baseUrl ||
            updated.rootPath != server.rootPath ||
            updated.username != server.username ||
            updated.serverType != server.serverType ||
            updated.allowInsecureTls != server.allowInsecureTls)) {
      unawaited(
        ref.read(browserProvider.notifier).load(path: '/', refresh: true),
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final servers =
          ref.read(serverListProvider).value ?? const <ServerConfig>[];
      if (servers.isEmpty) {
        _scanBtnNode.requestFocus();
      } else {
        final safeRow = rowIndex.clamp(0, servers.length - 1);
        _focusRowOrFooter(safeRow, 1);
      }
    });
  }

  Future<void> _deleteSite(ServerConfig server, int rowIndex) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => _TvConfirmDeleteSiteDialog(
        serverName: server.name,
        strings: widget.strings,
      ),
    );
    if (!mounted) return;
    if (confirmed == true) {
      await ref.read(serverListProvider.notifier).remove(server.id);
    }
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final servers =
          ref.read(serverListProvider).value ?? const <ServerConfig>[];
      if (servers.isEmpty) {
        _scanBtnNode.requestFocus();
      } else {
        final safeRow = rowIndex.clamp(0, servers.length - 1);
        _focusRowOrFooter(safeRow, 0);
      }
    });
  }

  Future<void> _addSiteManually() async {
    final created = await ServerFormDialog.show(context);
    if (!mounted) return;
    if (created != null) {
      Navigator.of(context).pop(_TvSiteManagerResult.switched);
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _addBtnNode.context != null) {
        _addBtnNode.requestFocus();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final strings = widget.strings;
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];
    final activeId = ref.watch(activeServerIdProvider);
    _syncRowNodes(servers.length);

    final activeIdx = servers.indexWhere((s) => s.id == activeId);
    final initialRow = servers.isEmpty ? -1 : (activeIdx >= 0 ? activeIdx : 0);

    if (!_initialFocused) {
      _initialFocused = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (initialRow >= 0 && initialRow < _rowNodes.length) {
          _focusRowOrFooter(initialRow, 0);
        } else {
          TvLinearFocusHelper.focusAndReveal(_scanBtnNode);
        }
      });
    }

    return Theme(
      data: AppTheme.dark(),
      child: Dialog(
        backgroundColor: const Color(0xFF121A29),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 660, maxHeight: 460),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.dns_outlined,
                      color: AppTheme.focusRing,
                      size: 22,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            strings.l10n.switchMediaServer,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 20,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            strings.l10n.tvManageSitesSubtitle,
                            style: const TextStyle(
                              color: Colors.white60,
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                if (servers.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 28),
                    child: Center(
                      child: Text(
                        strings.l10n.useScanToPairAbove,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 15,
                        ),
                      ),
                    ),
                  )
                else
                  Flexible(
                    child: SingleChildScrollView(
                      controller: _listScrollController,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (
                            var index = 0;
                            index < servers.length;
                            index++
                          ) ...[
                            if (index > 0) const SizedBox(height: 8),
                            Builder(
                              builder: (context) {
                                final server = servers[index];
                                final isActive = server.id == activeId;
                                final row = _rowNodes[index];
                                return IntrinsicHeight(
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Expanded(
                                        child: ConstrainedBox(
                                          constraints: const BoxConstraints(
                                            minHeight: 62,
                                          ),
                                          child: TvFocusableSurface(
                                            focusNode: row[0],
                                            autofocus: index == initialRow,
                                            borderRadius: 14,
                                            borderWidth: 2,
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 14,
                                              vertical: 8,
                                            ),
                                            backgroundColor: isActive
                                                ? AppTheme.focusRing.withValues(
                                                    alpha: 0.16,
                                                  )
                                                : Colors.white.withValues(
                                                    alpha: 0.05,
                                                  ),
                                            focusedBackgroundColor: AppTheme
                                                .focusRing
                                                .withValues(alpha: 0.28),
                                            borderColor: isActive
                                                ? AppTheme.focusRing.withValues(
                                                    alpha: 0.55,
                                                  )
                                                : Colors.white.withValues(
                                                    alpha: 0.10,
                                                  ),
                                            focusedBorderColor: Colors.white,
                                            onDirectionalKey: (e) =>
                                                TvLinearFocusHelper.handleRowKey(
                                                  e,
                                                  current: row[0],
                                                  nodes: row,
                                                  onMoveUp: index > 0
                                                      ? () => _focusRowOrFooter(
                                                          index - 1,
                                                          0,
                                                        )
                                                      : null,
                                                  onMoveDown: () =>
                                                      _focusRowOrFooter(
                                                        index + 1,
                                                        0,
                                                      ),
                                                  clampHorizontal: true,
                                                  clampUp: true,
                                                  clampDown: true,
                                                ),
                                            onPressed: () {
                                              ref
                                                  .read(
                                                    activeServerIdProvider
                                                        .notifier,
                                                  )
                                                  .select(server.id);
                                              Navigator.of(context).pop(
                                                _TvSiteManagerResult.switched,
                                              );
                                            },
                                            builder: (_, focused) => Row(
                                              children: [
                                                Icon(
                                                  server.serverType ==
                                                          ServerType.openList
                                                      ? Icons.cloud_outlined
                                                      : Icons.storage_rounded,
                                                  size: 20,
                                                  color: focused || isActive
                                                      ? AppTheme.focusRing
                                                      : Colors.white70,
                                                ),
                                                const SizedBox(width: 12),
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    mainAxisAlignment:
                                                        MainAxisAlignment
                                                            .center,
                                                    children: [
                                                      Text(
                                                        server.name,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: const TextStyle(
                                                          color: Colors.white,
                                                          fontWeight:
                                                              FontWeight.w700,
                                                          fontSize: 15,
                                                        ),
                                                      ),
                                                      Text(
                                                        server.baseUrl,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: const TextStyle(
                                                          color: Colors.white60,
                                                          fontSize: 12,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                                if (isActive) ...[
                                                  const SizedBox(width: 8),
                                                  const Icon(
                                                    Icons.check_circle_rounded,
                                                    size: 20,
                                                    color: AppTheme.focusRing,
                                                  ),
                                                ],
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      ConstrainedBox(
                                        constraints: const BoxConstraints(
                                          minHeight: 62,
                                        ),
                                        child: TvFocusableSurface(
                                          focusNode: row[1],
                                          tooltip: strings.editSite,
                                          width: 72,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 4,
                                            vertical: 6,
                                          ),
                                          borderRadius: 14,
                                          borderWidth: 2,
                                          backgroundColor: Colors.white
                                              .withValues(alpha: 0.06),
                                          focusedBackgroundColor: AppTheme
                                              .focusRing
                                              .withValues(alpha: 0.28),
                                          borderColor: Colors.white.withValues(
                                            alpha: 0.10,
                                          ),
                                          focusedBorderColor: Colors.white,
                                          onDirectionalKey: (e) =>
                                              TvLinearFocusHelper.handleRowKey(
                                                e,
                                                current: row[1],
                                                nodes: row,
                                                onMoveUp: index > 0
                                                    ? () => _focusRowOrFooter(
                                                        index - 1,
                                                        1,
                                                      )
                                                    : null,
                                                onMoveDown: () =>
                                                    _focusRowOrFooter(
                                                      index + 1,
                                                      1,
                                                    ),
                                                clampHorizontal: true,
                                                clampUp: true,
                                                clampDown: true,
                                              ),
                                          onPressed: () => unawaited(
                                            _editSite(server, index),
                                          ),
                                          builder: (_, focused) => Column(
                                            mainAxisAlignment:
                                                MainAxisAlignment.center,
                                            children: [
                                              Icon(
                                                Icons.edit_outlined,
                                                size: 18,
                                                color: focused
                                                    ? Colors.white
                                                    : Colors.white70,
                                              ),
                                              const SizedBox(height: 2),
                                              Text(
                                                strings.l10n.editAction,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  color: focused
                                                      ? Colors.white
                                                      : Colors.white70,
                                                  fontSize: 11.5,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      ConstrainedBox(
                                        constraints: const BoxConstraints(
                                          minHeight: 62,
                                        ),
                                        child: TvFocusableSurface(
                                          focusNode: row[2],
                                          tooltip: strings.delete,
                                          width: 72,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 4,
                                            vertical: 6,
                                          ),
                                          borderRadius: 14,
                                          borderWidth: 2,
                                          backgroundColor: const Color(
                                            0xFFEF4444,
                                          ).withValues(alpha: 0.14),
                                          focusedBackgroundColor: const Color(
                                            0xFFDC2626,
                                          ),
                                          borderColor: const Color(0xFFEF4444)
                                              .withValues(alpha: 0.34),
                                          focusedBorderColor: Colors.white,
                                          onDirectionalKey: (e) =>
                                              TvLinearFocusHelper.handleRowKey(
                                                e,
                                                current: row[2],
                                                nodes: row,
                                                onMoveUp: index > 0
                                                    ? () => _focusRowOrFooter(
                                                        index - 1,
                                                        2,
                                                      )
                                                    : null,
                                                onMoveDown: () =>
                                                    _focusRowOrFooter(
                                                      index + 1,
                                                      2,
                                                    ),
                                                clampHorizontal: true,
                                                clampUp: true,
                                                clampDown: true,
                                              ),
                                          onPressed: () => unawaited(
                                            _deleteSite(server, index),
                                          ),
                                          builder: (_, focused) => Column(
                                            mainAxisAlignment:
                                                MainAxisAlignment.center,
                                            children: [
                                              Icon(
                                                Icons.delete_outline_rounded,
                                                size: 18,
                                                color: focused
                                                    ? Colors.white
                                                    : const Color(0xFFFCA5A5),
                                              ),
                                              const SizedBox(height: 2),
                                              Text(
                                                strings.delete,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  color: focused
                                                      ? Colors.white
                                                      : const Color(0xFFFCA5A5),
                                                  fontSize: 11.5,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Flexible(
                      child: TvFocusableSurface(
                        focusNode: _scanBtnNode,
                        autofocus: servers.isEmpty,
                        height: 42,
                        borderRadius: 12,
                        borderWidth: 2,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        backgroundColor: AppTheme.seed.withValues(alpha: 0.24),
                        focusedBackgroundColor: AppTheme.focusRing.withValues(
                          alpha: 0.32,
                        ),
                        borderColor: AppTheme.focusRing.withValues(alpha: 0.45),
                        focusedBorderColor: Colors.white,
                        onDirectionalKey: (e) =>
                            TvLinearFocusHelper.handleRowKey(
                              e,
                              current: _scanBtnNode,
                              nodes: _footerNodes,
                              onMoveUp: servers.isNotEmpty
                                  ? () =>
                                        _focusRowOrFooter(servers.length - 1, 0)
                                  : null,
                              clampHorizontal: true,
                              clampUp: true,
                              clampDown: true,
                            ),
                        onPressed: () =>
                            Navigator.of(context)
                                .pop(_TvSiteManagerResult.scanToPair),
                        builder: (_, focused) => Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.qr_code_2_rounded,
                              size: 18,
                              color: focused
                                  ? Colors.white
                                  : AppTheme.focusRing,
                            ),
                            const SizedBox(width: 7),
                            Flexible(
                              child: Text(
                                strings.l10n.scanQrToAddSite,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: focused
                                      ? Colors.white
                                      : Colors.white70,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13.5,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: TvFocusableSurface(
                        focusNode: _addBtnNode,
                        height: 42,
                        borderRadius: 12,
                        borderWidth: 2,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        backgroundColor: Colors.white.withValues(alpha: 0.06),
                        focusedBackgroundColor: AppTheme.focusRing.withValues(
                          alpha: 0.28,
                        ),
                        borderColor: Colors.white.withValues(alpha: 0.14),
                        focusedBorderColor: Colors.white,
                        onDirectionalKey: (e) =>
                            TvLinearFocusHelper.handleRowKey(
                              e,
                              current: _addBtnNode,
                              nodes: _footerNodes,
                              onMoveUp: servers.isNotEmpty
                                  ? () =>
                                        _focusRowOrFooter(servers.length - 1, 1)
                                  : null,
                              clampHorizontal: true,
                              clampUp: true,
                              clampDown: true,
                            ),
                        onPressed: () => unawaited(_addSiteManually()),
                        builder: (_, focused) => Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.add_rounded,
                              size: 18,
                              color: focused ? Colors.white : Colors.white70,
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                strings.l10n.tvAddSiteManually,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: focused
                                      ? Colors.white
                                      : Colors.white70,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13.5,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    TvFocusableSurface(
                      focusNode: _closeBtnNode,
                      height: 42,
                      borderRadius: 12,
                      borderWidth: 2,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      backgroundColor: Colors.white.withValues(alpha: 0.06),
                      focusedBackgroundColor: AppTheme.focusRing.withValues(
                        alpha: 0.28,
                      ),
                      borderColor: Colors.white.withValues(alpha: 0.14),
                      focusedBorderColor: Colors.white,
                      onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
                        e,
                        current: _closeBtnNode,
                        nodes: _footerNodes,
                        onMoveUp: servers.isNotEmpty
                            ? () => _focusRowOrFooter(servers.length - 1, 2)
                            : null,
                        clampHorizontal: true,
                        clampUp: true,
                        clampDown: true,
                      ),
                      onPressed: () =>
                          Navigator.of(context)
                              .pop(_TvSiteManagerResult.closed),
                      builder: (_, focused) => Center(
                        child: Text(
                          strings.l10n.close,
                          style: TextStyle(
                            color: focused ? Colors.white : Colors.white70,
                            fontWeight: FontWeight.w700,
                            fontSize: 13.5,
                          ),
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
  }
}

/// 10-foot confirmation dialog before deleting a TV site (autofocuses Cancel
/// so an accidental double-OK never deletes a site).
class _TvConfirmDeleteSiteDialog extends StatefulWidget {
  const _TvConfirmDeleteSiteDialog({
    required this.serverName,
    required this.strings,
  });

  final String serverName;
  final AppStrings strings;

  @override
  State<_TvConfirmDeleteSiteDialog> createState() =>
      _TvConfirmDeleteSiteDialogState();
}

class _TvConfirmDeleteSiteDialogState
    extends State<_TvConfirmDeleteSiteDialog> {
  final FocusNode _cancelNode = FocusNode(debugLabel: 'tv-delete-cancel');
  final FocusNode _confirmNode = FocusNode(debugLabel: 'tv-delete-confirm');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _cancelNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _cancelNode.dispose();
    _confirmNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = widget.strings;
    final buttons = <FocusNode>[_cancelNode, _confirmNode];
    return Theme(
      data: AppTheme.dark(),
      child: Dialog(
        backgroundColor: const Color(0xFF141B29),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 22, 24, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.warning_amber_rounded,
                      color: Color(0xFFF87171),
                      size: 24,
                    ),
                    const SizedBox(width: 10),
                    Text(
                      strings.l10n.tvConfirmDeleteSiteTitle,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 19,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  strings.l10n.tvConfirmDeleteSiteBody(widget.serverName),
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 14.5,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TvFocusableSurface(
                      focusNode: _cancelNode,
                      autofocus: true,
                      height: 42,
                      borderRadius: 12,
                      borderWidth: 2,
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      backgroundColor: Colors.white.withValues(alpha: 0.08),
                      focusedBackgroundColor: AppTheme.focusRing.withValues(
                        alpha: 0.28,
                      ),
                      borderColor: Colors.white.withValues(alpha: 0.16),
                      focusedBorderColor: Colors.white,
                      onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
                        e,
                        current: _cancelNode,
                        nodes: buttons,
                        clampHorizontal: true,
                        clampUp: true,
                        clampDown: true,
                      ),
                      onPressed: () => Navigator.of(context).pop(false),
                      builder: (_, focused) => Center(
                        child: Text(
                          strings.cancel,
                          style: TextStyle(
                            color: focused ? Colors.white : Colors.white70,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    TvFocusableSurface(
                      focusNode: _confirmNode,
                      height: 42,
                      borderRadius: 12,
                      borderWidth: 2,
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      backgroundColor: const Color(0xFFDC2626)
                          .withValues(alpha: 0.72),
                      focusedBackgroundColor: const Color(0xFFDC2626),
                      borderColor: const Color(0xFFF87171)
                          .withValues(alpha: 0.5),
                      focusedBorderColor: Colors.white,
                      onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
                        e,
                        current: _confirmNode,
                        nodes: buttons,
                        clampHorizontal: true,
                        clampUp: true,
                        clampDown: true,
                      ),
                      onPressed: () => Navigator.of(context).pop(true),
                      builder: (_, _) => Center(
                        child: Text(
                          strings.delete,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                          ),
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
  }
}

/// 10-foot TV Favorites manager dialog with top quick-pin shortcuts for minimal
/// 5-button remotes and cross-site favorite navigation.
class _TvFavoritesDialog extends ConsumerStatefulWidget {
  const _TvFavoritesDialog({
    required this.strings,
    required this.currentPath,
    required this.isAtRoot,
    required this.focusedEntry,
  });

  final AppStrings strings;
  final String currentPath;
  final bool isAtRoot;
  final FileEntry? focusedEntry;

  @override
  ConsumerState<_TvFavoritesDialog> createState() => _TvFavoritesDialogState();
}

class _TvFavoritesDialogState extends ConsumerState<_TvFavoritesDialog> {
  final ScrollController _favScrollController = ScrollController();
  final FocusNode _pinFocusedNode = FocusNode(debugLabel: 'tv-fav-pin-focused');
  final FocusNode _pinFolderNode = FocusNode(debugLabel: 'tv-fav-pin-folder');
  final FocusNode _closeNode = FocusNode(debugLabel: 'tv-fav-close');
  final List<List<FocusNode>> _favRowNodes = <List<FocusNode>>[];
  bool _initialFocused = false;

  void _syncFavNodes(int count) {
    while (_favRowNodes.length < count) {
      final idx = _favRowNodes.length;
      _favRowNodes.add(<FocusNode>[
        FocusNode(debugLabel: 'tv-fav-open-$idx'),
        FocusNode(debugLabel: 'tv-fav-remove-$idx'),
      ]);
    }
    while (_favRowNodes.length > count) {
      final removed = _favRowNodes.removeLast();
      for (final node in removed) {
        node.dispose();
      }
    }
  }

  @override
  void dispose() {
    _favScrollController.dispose();
    _pinFocusedNode.dispose();
    _pinFolderNode.dispose();
    _closeNode.dispose();
    for (final row in _favRowNodes) {
      for (final node in row) {
        node.dispose();
      }
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = widget.strings;
    final library = ref.watch(libraryProvider);
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];
    final activeId = ref.watch(activeServerIdProvider);
    final validFavorites = library.favorites
        .where(
          (f) =>
              f.serverId != kLocalServerId &&
              servers.any((s) => s.id == f.serverId),
        )
        .toList(growable: false);
    _syncFavNodes(validFavorites.length);

    final focusedEntry = widget.focusedEntry;
    final showPinFocused = activeId != null && focusedEntry != null;
    final currentDirName = widget.isAtRoot
        ? ''
        : p.posix.basename(widget.currentPath);
    final showPinFolder =
        activeId != null &&
        !widget.isAtRoot &&
        currentDirName.isNotEmpty &&
        focusedEntry?.path != widget.currentPath;

    final allRows = <List<FocusNode>>[
      if (showPinFocused) <FocusNode>[_pinFocusedNode],
      if (showPinFolder) <FocusNode>[_pinFolderNode],
      ..._favRowNodes,
      <FocusNode>[_closeNode],
    ];

    var rowCursor = 0;
    final pinFocusedRowIdx = showPinFocused ? rowCursor++ : -1;
    final pinFolderRowIdx = showPinFolder ? rowCursor++ : -1;
    final favStartRowIdx = rowCursor;
    final closeRowIdx = favStartRowIdx + _favRowNodes.length;

    void moveVertical(int currentRowIndex, int delta, int col) {
      final nextRow = currentRowIndex + delta;
      if (nextRow < 0 || nextRow >= allRows.length) return;
      final row = allRows[nextRow];
      final safeCol = col.clamp(0, row.length - 1);
      final targetNode = row[safeCol];
      if (targetNode.context != null) {
        TvLinearFocusHelper.focusAndReveal(targetNode);
        return;
      }
      if (nextRow >= favStartRowIdx &&
          nextRow < closeRowIdx &&
          _favScrollController.hasClients) {
        final favIdx = nextRow - favStartRowIdx;
        final pos = _favScrollController.position;
        final avgExtent =
            (pos.maxScrollExtent + pos.viewportDimension) /
            math.max(1, _favRowNodes.length);
        final desired = (favIdx * avgExtent - pos.viewportDimension * 0.35)
            .clamp(0.0, pos.maxScrollExtent);
        _favScrollController.jumpTo(desired);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || favIdx >= _favRowNodes.length) return;
          TvLinearFocusHelper.focusAndReveal(_favRowNodes[favIdx][safeCol]);
        });
      }
    }

    final firstTarget = allRows.first.first;
    if (!_initialFocused) {
      _initialFocused = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) TvLinearFocusHelper.focusAndReveal(firstTarget);
      });
    }

    final focusedIsFav =
        showPinFocused && library.isFavorite(activeId, focusedEntry.path);
    final folderIsFav =
        showPinFolder && library.isFavorite(activeId, widget.currentPath);

    return Theme(
      data: AppTheme.dark(),
      child: Dialog(
        backgroundColor: const Color(0xFF121A29),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620, maxHeight: 470),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.star_rounded,
                      color: Color(0xFFF5B731),
                      size: 24,
                    ),
                    const SizedBox(width: 10),
                    Text(
                      validFavorites.isEmpty
                          ? strings.favoritesTitle
                          : '${strings.favoritesTitle} (${validFavorites.length})',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (showPinFocused) ...[
                  TvFocusableSurface(
                    focusNode: _pinFocusedNode,
                    autofocus: identical(firstTarget, _pinFocusedNode),
                    height: 46,
                    borderRadius: 12,
                    borderWidth: 2,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    backgroundColor: focusedIsFav
                        ? const Color(0xFFF5B731).withValues(alpha: 0.18)
                        : AppTheme.seed.withValues(alpha: 0.22),
                    focusedBackgroundColor: AppTheme.focusRing.withValues(
                      alpha: 0.30,
                    ),
                    borderColor: focusedIsFav
                        ? const Color(0xFFF5B731).withValues(alpha: 0.55)
                        : AppTheme.focusRing.withValues(alpha: 0.45),
                    focusedBorderColor: Colors.white,
                    onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
                      e,
                      current: _pinFocusedNode,
                      nodes: <FocusNode>[_pinFocusedNode],
                      onMoveUp: () => moveVertical(pinFocusedRowIdx, -1, 0),
                      onMoveDown: () => moveVertical(pinFocusedRowIdx, 1, 0),
                      clampHorizontal: true,
                      clampUp: true,
                      clampDown: true,
                    ),
                    onPressed: () {
                      ref
                          .read(libraryProvider.notifier)
                          .toggleFavorite(
                            serverId: activeId,
                            entry: focusedEntry,
                          );
                    },
                    builder: (_, focused) => Row(
                      children: [
                        Icon(
                          focusedIsFav
                              ? Icons.star_rounded
                              : Icons.star_outline_rounded,
                          size: 19,
                          color: focusedIsFav
                              ? const Color(0xFFF5B731)
                              : (focused ? Colors.white : AppTheme.focusRing),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            focusedIsFav
                                ? strings.l10n.tvUnpinFocusedItem(
                                    focusedEntry.name,
                                  )
                                : strings.l10n.tvPinFocusedItem(
                                    focusedEntry.name,
                                  ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                              fontSize: 14,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                if (showPinFolder) ...[
                  TvFocusableSurface(
                    focusNode: _pinFolderNode,
                    autofocus: identical(firstTarget, _pinFolderNode),
                    height: 46,
                    borderRadius: 12,
                    borderWidth: 2,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    backgroundColor: Colors.white.withValues(alpha: 0.06),
                    focusedBackgroundColor: AppTheme.focusRing.withValues(
                      alpha: 0.28,
                    ),
                    borderColor: Colors.white.withValues(alpha: 0.14),
                    focusedBorderColor: Colors.white,
                    onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
                      e,
                      current: _pinFolderNode,
                      nodes: <FocusNode>[_pinFolderNode],
                      onMoveUp: () => moveVertical(pinFolderRowIdx, -1, 0),
                      onMoveDown: () => moveVertical(pinFolderRowIdx, 1, 0),
                      clampHorizontal: true,
                      clampUp: true,
                      clampDown: true,
                    ),
                    onPressed: () {
                      ref
                          .read(libraryProvider.notifier)
                          .toggleFavorite(
                            serverId: activeId,
                            entry: FileEntry(
                              name: currentDirName,
                              path: widget.currentPath,
                              isDir: true,
                              size: 0,
                              modifiedAt:
                                  DateTime.now().millisecondsSinceEpoch ~/ 1000,
                              fileType: FileType.directory,
                            ),
                          );
                    },
                    builder: (_, focused) => Row(
                      children: [
                        Icon(
                          folderIsFav
                              ? Icons.star_rounded
                              : Icons.create_new_folder_outlined,
                          size: 19,
                          color: folderIsFav
                              ? const Color(0xFFF5B731)
                              : (focused ? Colors.white : Colors.white70),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            folderIsFav
                                ? strings.l10n.tvUnpinCurrentFolder(
                                    currentDirName,
                                  )
                                : strings.l10n.tvPinCurrentFolder(
                                    currentDirName,
                                  ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                              fontSize: 14,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                if (validFavorites.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.star_outline_rounded,
                          size: 40,
                          color: Colors.white38,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          strings.noFavoritesYet,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          strings.l10n.tvFavoritesEmptyHint,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white60,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  Flexible(
                    child: SingleChildScrollView(
                      controller: _favScrollController,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (
                            var index = 0;
                            index < validFavorites.length;
                            index++
                          ) ...[
                            if (index > 0) const SizedBox(height: 8),
                            Builder(
                              builder: (context) {
                                final fav = validFavorites[index];
                                final row = _favRowNodes[index];
                                final absRowIdx = favStartRowIdx + index;
                                final siteName = resolveLibrarySiteLabel(
                                  servers,
                                  fav.serverId,
                                  isZh: strings.isZh,
                                  compactLocal: true,
                                );
                                return IntrinsicHeight(
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Expanded(
                                        child: ConstrainedBox(
                                          constraints: const BoxConstraints(
                                            minHeight: 60,
                                          ),
                                          child: TvFocusableSurface(
                                            focusNode: row[0],
                                            autofocus: identical(
                                              firstTarget,
                                              row[0],
                                            ),
                                            borderRadius: 14,
                                            borderWidth: 2,
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 10,
                                              vertical: 8,
                                            ),
                                            backgroundColor: Colors.white
                                                .withValues(alpha: 0.05),
                                            focusedBackgroundColor: AppTheme
                                                .focusRing
                                                .withValues(alpha: 0.28),
                                            borderColor: Colors.white
                                                .withValues(alpha: 0.10),
                                            focusedBorderColor: Colors.white,
                                            onDirectionalKey: (e) =>
                                                TvLinearFocusHelper.handleRowKey(
                                                  e,
                                                  current: row[0],
                                                  nodes: row,
                                                  onMoveUp: () => moveVertical(
                                                    absRowIdx,
                                                    -1,
                                                    0,
                                                  ),
                                                  onMoveDown: () =>
                                                      moveVertical(
                                                        absRowIdx,
                                                        1,
                                                        0,
                                                      ),
                                                  clampHorizontal: true,
                                                  clampUp: true,
                                                  clampDown: true,
                                                ),
                                            onPressed: () =>
                                                Navigator.of(context).pop(fav),
                                            builder: (_, focused) => Row(
                                              children: [
                                                SizedBox(
                                                  width: 34,
                                                  height: 44,
                                                  child: EntryArtwork(
                                                    entry: fav.toFileEntry(),
                                                    serverId: fav.serverId,
                                                    borderRadius: 8,
                                                    iconSize: 20,
                                                    darkFallback: true,
                                                    focused: focused,
                                                  ),
                                                ),
                                                const SizedBox(width: 12),
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    mainAxisAlignment:
                                                        MainAxisAlignment
                                                            .center,
                                                    children: [
                                                      Text(
                                                        fav.name,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: const TextStyle(
                                                          color: Colors.white,
                                                          fontWeight:
                                                              FontWeight.w700,
                                                          fontSize: 14.5,
                                                        ),
                                                      ),
                                                      Text(
                                                        '$siteName · ${fav.path}',
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: const TextStyle(
                                                          color: Colors.white60,
                                                          fontSize: 11.5,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      ConstrainedBox(
                                        constraints: const BoxConstraints(
                                          minHeight: 60,
                                        ),
                                        child: TvFocusableSurface(
                                          focusNode: row[1],
                                          tooltip: strings.l10n.removeFavorite,
                                          width: 64,
                                          borderRadius: 14,
                                          borderWidth: 2,
                                          backgroundColor: Colors.white
                                              .withValues(alpha: 0.05),
                                          focusedBackgroundColor: const Color(
                                            0xFFDC2626,
                                          ),
                                          borderColor: Colors.white.withValues(
                                            alpha: 0.10,
                                          ),
                                          focusedBorderColor: Colors.white,
                                          onDirectionalKey: (e) =>
                                              TvLinearFocusHelper.handleRowKey(
                                                e,
                                                current: row[1],
                                                nodes: row,
                                                onMoveUp: () => moveVertical(
                                                  absRowIdx,
                                                  -1,
                                                  1,
                                                ),
                                                onMoveDown: () => moveVertical(
                                                  absRowIdx,
                                                  1,
                                                  1,
                                                ),
                                                clampHorizontal: true,
                                                clampUp: true,
                                                clampDown: true,
                                              ),
                                          onPressed: () {
                                            ref
                                                .read(libraryProvider.notifier)
                                                .toggleFavorite(
                                                  serverId: fav.serverId,
                                                  entry: fav.toFileEntry(),
                                                );
                                            WidgetsBinding.instance
                                                .addPostFrameCallback((_) {
                                                  if (!mounted) return;
                                                  final rem =
                                                      _favRowNodes.length;
                                                  if (rem > 0) {
                                                    final safe = index.clamp(
                                                      0,
                                                      rem - 1,
                                                    );
                                                    TvLinearFocusHelper.focusAndReveal(
                                                      _favRowNodes[safe][0],
                                                    );
                                                  } else {
                                                    TvLinearFocusHelper.focusAndReveal(
                                                      _closeNode,
                                                    );
                                                  }
                                                });
                                          },
                                          builder: (_, focused) => Center(
                                            child: Icon(
                                              focused
                                                  ? Icons.delete_outline_rounded
                                                  : Icons.star_rounded,
                                              size: 20,
                                              color: focused
                                                  ? Colors.white
                                                  : const Color(0xFFF5B731),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                const SizedBox(height: 14),
                Align(
                  alignment: Alignment.centerRight,
                  child: TvFocusableSurface(
                    focusNode: _closeNode,
                    autofocus: identical(firstTarget, _closeNode),
                    height: 40,
                    borderRadius: 12,
                    borderWidth: 2,
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    backgroundColor: Colors.white.withValues(alpha: 0.07),
                    focusedBackgroundColor: AppTheme.focusRing.withValues(
                      alpha: 0.28,
                    ),
                    borderColor: Colors.white.withValues(alpha: 0.14),
                    focusedBorderColor: Colors.white,
                    onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
                      e,
                      current: _closeNode,
                      nodes: <FocusNode>[_closeNode],
                      onMoveUp: () => moveVertical(closeRowIdx, -1, 0),
                      clampHorizontal: true,
                      clampUp: true,
                      clampDown: true,
                    ),
                    onPressed: () => Navigator.of(context).pop(),
                    builder: (_, focused) => Center(
                      child: Text(
                        strings.l10n.close,
                        style: TextStyle(
                          color: focused ? Colors.white : Colors.white70,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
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

/// 10-foot card quick-action menu opened by holding OK (500ms) or pressing
/// the TV remote Menu/Info key on any poster card.
class _TvCardActionDialog extends StatefulWidget {
  const _TvCardActionDialog({
    required this.strings,
    required this.entry,
    required this.isFavorite,
  });

  final AppStrings strings;
  final FileEntry entry;
  final bool isFavorite;

  @override
  State<_TvCardActionDialog> createState() => _TvCardActionDialogState();
}

class _TvCardActionDialogState extends State<_TvCardActionDialog> {
  final FocusNode _favNode = FocusNode(debugLabel: 'tv-card-act-fav');
  final FocusNode _openNode = FocusNode(debugLabel: 'tv-card-act-open');
  final FocusNode _refreshNode = FocusNode(debugLabel: 'tv-card-act-refresh');
  final FocusNode _cancelNode = FocusNode(debugLabel: 'tv-card-act-cancel');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _favNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _favNode.dispose();
    _openNode.dispose();
    _refreshNode.dispose();
    _cancelNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = widget.strings;
    final nodes = <FocusNode>[_favNode, _openNode, _refreshNode, _cancelNode];
    final items = <(FocusNode, IconData, Color, String, String?)>[
      (
        _favNode,
        widget.isFavorite ? Icons.star_rounded : Icons.star_outline_rounded,
        const Color(0xFFF5B731),
        widget.isFavorite
            ? strings.l10n.removeFavorite
            : strings.l10n.pinToQuickAccess,
        'favorite',
      ),
      (
        _openNode,
        widget.entry.isDir
            ? Icons.folder_open_rounded
            : Icons.play_arrow_rounded,
        AppTheme.focusRing,
        widget.entry.isDir ? strings.l10n.open2 : strings.l10n.playView,
        'open',
      ),
      (
        _refreshNode,
        Icons.refresh_rounded,
        Colors.white70,
        strings.l10n.tvRefreshFolderAndCovers,
        'refresh',
      ),
      (_cancelNode, Icons.close_rounded, Colors.white60, strings.cancel, null),
    ];

    return Theme(
      data: AppTheme.dark(),
      child: Dialog(
        backgroundColor: const Color(0xFF141B29),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  widget.entry.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 14),
                for (var i = 0; i < items.length; i++) ...[
                  if (i > 0) const SizedBox(height: 8),
                  TvFocusableSurface(
                    focusNode: items[i].$1,
                    autofocus: i == 0,
                    height: 48,
                    borderRadius: 12,
                    borderWidth: 2,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    backgroundColor: Colors.white.withValues(alpha: 0.06),
                    focusedBackgroundColor: AppTheme.focusRing.withValues(
                      alpha: 0.28,
                    ),
                    borderColor: Colors.white.withValues(alpha: 0.10),
                    focusedBorderColor: Colors.white,
                    onDirectionalKey: (e) => TvLinearFocusHelper.handleRailKey(
                      e,
                      current: items[i].$1,
                      nodes: nodes,
                      clampVertical: true,
                      clampLeft: true,
                      clampRight: true,
                    ),
                    onPressed: () => Navigator.of(context).pop(items[i].$5),
                    builder: (_, focused) => Row(
                      children: [
                        Icon(
                          items[i].$2,
                          size: 20,
                          color: focused ? Colors.white : items[i].$3,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            items[i].$4,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 10-foot Android TV Search dialog using a two-stage [TvEditableField] and
/// single-level `PopScope` back guard so remote arrows never get trapped.
class _TvSearchDialog extends StatefulWidget {
  const _TvSearchDialog({
    required this.strings,
    required this.initialKeyword,
    required this.isSearching,
  });

  final AppStrings strings;
  final String initialKeyword;
  final bool isSearching;

  @override
  State<_TvSearchDialog> createState() => _TvSearchDialogState();
}

class _TvSearchDialogState extends State<_TvSearchDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialKeyword,
  );
  final FocusNode _fieldNode = FocusNode(debugLabel: 'tv-search-input');
  final FocusNode _clearNode = FocusNode(debugLabel: 'tv-search-clear');
  final FocusNode _cancelNode = FocusNode(debugLabel: 'tv-search-cancel');
  final FocusNode _submitNode = FocusNode(debugLabel: 'tv-search-submit');
  final ValueNotifier<int> _exitEditSignal = ValueNotifier<int>(0);
  bool _editing = false;
  DateTime? _lastEditExitAt;

  @override
  void dispose() {
    _controller.dispose();
    _fieldNode.dispose();
    _clearNode.dispose();
    _cancelNode.dispose();
    _submitNode.dispose();
    _exitEditSignal.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = widget.strings;
    final l10n = strings.l10n;
    final buttons = <FocusNode>[
      if (widget.isSearching) _clearNode,
      _cancelNode,
      _submitNode,
    ];
    return Theme(
      data: AppTheme.dark(),
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          final now = DateTime.now();
          if (_editing) {
            _lastEditExitAt = now;
            _exitEditSignal.value++;
            return;
          }
          if (_lastEditExitAt != null &&
              now.difference(_lastEditExitAt!) <
                  const Duration(milliseconds: 300)) {
            return;
          }
          Navigator.of(context).pop();
        },
        child: Dialog(
          backgroundColor: const Color(0xFF141B29),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
            side: BorderSide(color: Colors.white.withValues(alpha: 0.16)),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.search_rounded,
                        color: AppTheme.focusRing,
                        size: 22,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l10n.searchMediaLibrary,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 19,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              l10n.tvFormHintLegend,
                              style: const TextStyle(
                                color: Color(0xFFCBD5E1),
                                fontSize: 12.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  TvEditableField(
                    controller: _controller,
                    focusNode: _fieldNode,
                    autofocus: true,
                    label: l10n.search2,
                    hintText: l10n.typeMovieOrAnimeTitle,
                    icon: Icons.search_rounded,
                    editHint: l10n.tvPressOkToEdit,
                    editingHint: l10n.tvPressBackWhenDone,
                    exitEditSignal: _exitEditSignal,
                    onEditingChanged: (editing) {
                      if (!editing && _editing) {
                        _lastEditExitAt = DateTime.now();
                      }
                      if (mounted && _editing != editing) {
                        setState(() => _editing = editing);
                      }
                    },
                    clampUp: true,
                    clampLeft: true,
                    clampRight: true,
                    onMoveDown: () =>
                        TvLinearFocusHelper.focusAndReveal(_submitNode),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      if (widget.isSearching) ...[
                        TvFocusableSurface(
                          focusNode: _clearNode,
                          height: 42,
                          borderRadius: 12,
                          borderWidth: 2,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          backgroundColor: Colors.white.withValues(alpha: 0.06),
                          focusedBackgroundColor: Colors.white.withValues(
                            alpha: 0.16,
                          ),
                          borderColor: Colors.white.withValues(alpha: 0.14),
                          focusedBorderColor: Colors.white,
                          onDirectionalKey: (e) =>
                              TvLinearFocusHelper.handleRowKey(
                                e,
                                current: _clearNode,
                                nodes: buttons,
                                onMoveUp: () =>
                                    TvLinearFocusHelper.focusAndReveal(
                                      _fieldNode,
                                    ),
                                clampHorizontal: true,
                                clampDown: true,
                              ),
                          onPressed: () => Navigator.of(context).pop(''),
                          builder: (_, focused) => Center(
                            child: Text(
                              l10n.clear2,
                              style: TextStyle(
                                color: focused
                                    ? Colors.white
                                    : const Color(0xFFCBD5E1),
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                      ],
                      TvFocusableSurface(
                        focusNode: _cancelNode,
                        height: 42,
                        borderRadius: 12,
                        borderWidth: 2,
                        padding: const EdgeInsets.symmetric(horizontal: 18),
                        backgroundColor: Colors.white.withValues(alpha: 0.06),
                        focusedBackgroundColor: Colors.white.withValues(
                          alpha: 0.16,
                        ),
                        borderColor: Colors.white.withValues(alpha: 0.14),
                        focusedBorderColor: Colors.white,
                        onDirectionalKey: (e) =>
                            TvLinearFocusHelper.handleRowKey(
                              e,
                              current: _cancelNode,
                              nodes: buttons,
                              onMoveUp: () =>
                                  TvLinearFocusHelper.focusAndReveal(
                                    _fieldNode,
                                  ),
                              clampHorizontal: true,
                              clampDown: true,
                            ),
                        onPressed: () => Navigator.of(context).pop(),
                        builder: (_, focused) => Center(
                          child: Text(
                            strings.cancel,
                            style: TextStyle(
                              color: focused
                                  ? Colors.white
                                  : const Color(0xFFCBD5E1),
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      TvFocusableSurface(
                        focusNode: _submitNode,
                        height: 42,
                        borderRadius: 12,
                        borderWidth: 2,
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        backgroundColor: AppTheme.focusRing.withValues(
                          alpha: 0.28,
                        ),
                        focusedBackgroundColor: AppTheme.focusRing,
                        borderColor: AppTheme.focusRing.withValues(alpha: 0.72),
                        focusedBorderColor: Colors.white,
                        focusedGlow: true,
                        onDirectionalKey: (e) =>
                            TvLinearFocusHelper.handleRowKey(
                              e,
                              current: _submitNode,
                              nodes: buttons,
                              onMoveUp: () =>
                                  TvLinearFocusHelper.focusAndReveal(
                                    _fieldNode,
                                  ),
                              clampHorizontal: true,
                              clampDown: true,
                            ),
                        onPressed: () =>
                            Navigator.of(context).pop(_controller.text.trim()),
                        builder: (_, focused) => Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.search_rounded,
                              size: 18,
                              color: focused
                                  ? const Color(0xFF07111F)
                                  : Colors.white,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              l10n.search2,
                              style: TextStyle(
                                color: focused
                                    ? const Color(0xFF07111F)
                                    : Colors.white,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Interactive LAN QR Pairing dialog displayed on Android TV.
class TvQrPairingDialog extends StatefulWidget {
  /// Creates the pairing dialog.
  const TvQrPairingDialog({
    required this.pairingUrl,
    required this.pin,
    this.isZh = false,
    this.pollPairedServer,
    super.key,
  });

  /// Ephemeral LAN URL hosted by Rust `PairingServer`.
  final String pairingUrl;

  /// One-time 6-digit PIN verified by `PairingServer`.
  final String pin;

  /// Whether to render Simplified Chinese copy.
  final bool isZh;

  /// Optional poller returning the newly pushed site so the dialog closes
  /// automatically once pairing completes on the phone.
  final Future<ServerConfig?> Function()? pollPairedServer;

  @override
  State<TvQrPairingDialog> createState() => _TvQrPairingDialogState();
}

class _TvQrPairingDialogState extends State<TvQrPairingDialog> {
  final FocusNode _closeNode = FocusNode(debugLabel: 'tv-qr-close');
  Timer? _pollTimer;
  bool _polling = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _closeNode.context != null) {
        _closeNode.requestFocus();
      }
    });
    final poller = widget.pollPairedServer;
    if (poller != null) {
      _pollTimer = Timer.periodic(const Duration(milliseconds: 800), (_) async {
        if (!mounted || _polling) return;
        _polling = true;
        try {
          final paired = await poller();
          if (mounted && paired != null) {
            _pollTimer?.cancel();
            Navigator.of(context).pop(paired);
          }
        } catch (_) {
          // Ignore transient poll errors until dialog closes.
        } finally {
          _polling = false;
        }
      });
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _closeNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isZh = widget.isZh;
    final pin = widget.pin;
    final pairingUrl = widget.pairingUrl;
    final theme = AppTheme.dark();
    final formattedPin = pin.length == 6
        ? '${pin.substring(0, 3)} ${pin.substring(3)}'
        : pin;
    return Theme(
      data: theme,
      child: AlertDialog(
        backgroundColor: const Color(0xFF141B29),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
        ),
        title: Row(
          children: [
            const Icon(
              Icons.qr_code_scanner_rounded,
              color: AppTheme.focusRing,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                AppStrings.l10nFor(isZh).scanToPairWithPhone,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 480,
          child: Row(
            children: [
              ScannableQrCode(data: pairingUrl, size: 164),
              const SizedBox(width: 22),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      AppStrings.l10nFor(isZh).msg1ConnectPhoneToThe,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: const Color(0xFFCBD5E1),
                        height: 1.55,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      AppStrings.l10nFor(isZh).oneTimePin,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: const Color(0xFFCBD5E1),
                        letterSpacing: 1.2,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      formattedPin,
                      style: theme.textTheme.headlineMedium?.copyWith(
                        color: AppTheme.focusRing,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 4,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      pairingUrl,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: Colors.white60,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          TvFocusableSurface(
            focusNode: _closeNode,
            autofocus: true,
            height: 42,
            borderRadius: 12,
            borderWidth: 2,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            backgroundColor: AppTheme.focusRing.withValues(alpha: 0.24),
            focusedBackgroundColor: AppTheme.focusRing,
            borderColor: AppTheme.focusRing.withValues(alpha: 0.65),
            focusedBorderColor: Colors.white,
            clampUp: true,
            clampDown: true,
            clampLeft: true,
            clampRight: true,
            onPressed: () => Navigator.of(context).pop(),
            builder: (_, focused) => Center(
              child: Text(
                AppStrings.l10nFor(isZh).close,
                style: TextStyle(
                  color: focused ? const Color(0xFF07111F) : Colors.white,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
