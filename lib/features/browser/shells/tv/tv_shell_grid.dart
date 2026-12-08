part of '../tv_shell.dart';

/// 10-foot TV poster grid and empty-state content host.
extension _TvShellGrid on _TvShellState {
  Widget _buildTvContentArea({
    required BuildContext context,
    required BrowserState state,
    required AppStrings strings,
    required ServerConfig? activeServer,
    required List<FileEntry> visibleEntries,
    required bool hiddenByMediaFilter,
    required bool showIndexStrip,
    required bool showContinueShelf,
    required String? siblingCoverPath,
  }) {
    if (state.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (visibleEntries.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_selectedBucket != 'ALL' && state.isLoadingMore)
              const SizedBox(
                width: 36,
                height: 36,
                child: CircularProgressIndicator(strokeWidth: 3),
              )
            else
              Icon(
                activeServer == null
                    ? Icons.qr_code_scanner_rounded
                    : hiddenByMediaFilter
                    ? Icons.movie_filter_outlined
                    : Icons.folder_open_rounded,
                size: 56,
                color: Colors.white60,
              ),
            const SizedBox(height: 14),
            Text(
              activeServer == null
                  ? (strings.l10n.useScanToPairAbove)
                  : _selectedBucket != 'ALL' && state.isLoadingMore
                  ? (strings.l10n.loadingFullDirectoryIndex)
                  : hiddenByMediaFilter
                  ? (strings.l10n.noMediaFilesHereNon(state.entries.length))
                  : _selectedBucket != 'ALL'
                  ? (strings.l10n.noItemsInThisFolder(_selectedBucket))
                  : (strings.l10n.thisFolderIsEmpty),
              style: const TextStyle(color: Colors.white70, fontSize: 17),
            ),
            if (activeServer == null) ...[
              const SizedBox(height: 20),
              _TvHeaderPill(
                icon: Icons.qr_code_2_rounded,
                label: strings.l10n.scanQrToAddSite,
                highlighted: true,
                autofocus: true,
                onDirectionalKey: (e) {
                  if (e is KeyDownEvent &&
                      e.logicalKey == LogicalKeyboardKey.arrowUp) {
                    _sitePillNode.requestFocus();
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                onPressed: () =>
                    unawaited(_openPairingDialog(context, strings)),
              ),
            ] else if (hiddenByMediaFilter) ...[
              const SizedBox(height: 18),
              _TvHeaderPill(
                icon: Icons.folder_copy_outlined,
                label: strings.l10n.showAllFiles,
                highlighted: true,
                autofocus: true,
                onDirectionalKey: (e) {
                  if (e is KeyDownEvent &&
                      e.logicalKey == LogicalKeyboardKey.arrowUp) {
                    _sitePillNode.requestFocus();
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                onPressed: () => ref
                    .read(appSettingsProvider.notifier)
                    .setTvMediaOnlyFilter(false),
              ),
            ] else if (!state.isAtRoot) ...[
              const SizedBox(height: 18),
              _TvHeaderPill(
                icon: Icons.arrow_upward_rounded,
                label: strings.l10n.goUp,
                highlighted: true,
                autofocus: true,
                onDirectionalKey: (e) {
                  if (e is KeyDownEvent &&
                      e.logicalKey == LogicalKeyboardKey.arrowUp) {
                    _sitePillNode.requestFocus();
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                onPressed: () =>
                    unawaited(ref.read(browserProvider.notifier).goUp()),
              ),
            ],
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final gridWidth = (constraints.maxWidth - 12).clamp(240.0, 4000.0);
        final crossAxisCount = ((gridWidth + 16) / (206 + 16)).ceil().clamp(
          2,
          8,
        );
        return NotificationListener<ScrollNotification>(
          onNotification: (notification) {
            if (_selectedBucket == 'ALL' &&
                state.hasMore &&
                !state.isLoadingMore &&
                notification.metrics.extentAfter < 600) {
              unawaited(ref.read(browserProvider.notifier).loadMore());
            }
            return false;
          },
          child: GridView.builder(
            controller: _gridScrollController,
            padding: const EdgeInsets.fromLTRB(6, 6, 6, 14),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: crossAxisCount,
              mainAxisSpacing: 16,
              crossAxisSpacing: 16,
              childAspectRatio: 0.70,
            ),
            itemCount:
                visibleEntries.length +
                (_selectedBucket == 'ALL' && state.hasMore ? 1 : 0),
            itemBuilder: (context, index) {
              if (index >= visibleEntries.length) {
                return const Center(child: CircularProgressIndicator());
              }
              final entry = visibleEntries[index];
              final lastRow = (visibleEntries.length - 1) ~/ crossAxisCount;
              final myRow = index ~/ crossAxisCount;
              final myCol = index % crossAxisCount;
              return RepaintBoundary(
                child: _TvCard(
                  entry: entry,
                  fallbackCoverPath:
                      !entry.isDir && entry.fileType == FileType.video
                      ? siblingCoverPath
                      : null,
                  isZh: strings.isZh,
                  focusNode: _nodeForIndex(index),
                  onDirectionalKey: (event) {
                    if (event is! KeyDownEvent) {
                      return KeyEventResult.ignored;
                    }
                    final key = event.logicalKey;
                    if (key == LogicalKeyboardKey.arrowUp && myRow == 0) {
                      if (showIndexStrip) {
                        _focusSelectedBucketChip();
                      } else if (showContinueShelf &&
                          _continueNodes.isNotEmpty) {
                        TvLinearFocusHelper.focusAndReveal(
                          _continueNodes.first,
                        );
                      } else {
                        _sitePillNode.requestFocus();
                      }
                      return KeyEventResult.handled;
                    }
                    if (key == LogicalKeyboardKey.arrowLeft && myCol == 0) {
                      return KeyEventResult.handled;
                    }
                    if (key == LogicalKeyboardKey.arrowRight &&
                        (myCol == crossAxisCount - 1 ||
                            index == visibleEntries.length - 1)) {
                      return KeyEventResult.handled;
                    }
                    if (key == LogicalKeyboardKey.arrowDown &&
                        index + crossAxisCount >= visibleEntries.length) {
                      if (myRow < lastRow) {
                        _nodeForIndex(visibleEntries.length - 1).requestFocus();
                      }
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  onFocused: () {
                    if (_selectedBucket == 'ALL') {
                      _focusMemory[state.path] = index;
                    }
                    if (_focusedIndexNotifier.value != index) {
                      _focusedIndexNotifier.value = index;
                    }
                    if (_cardFocusNodes.length > 160) {
                      _pruneFocusNodes(
                        visibleEntries.length,
                        keepAround: index,
                      );
                    }
                    if (_selectedBucket == 'ALL' &&
                        state.hasMore &&
                        !state.isLoadingMore &&
                        index >= visibleEntries.length - 10) {
                      unawaited(ref.read(browserProvider.notifier).loadMore());
                    }
                  },
                  onSelect: () {
                    if (entry.isDir) {
                      _enterDir(state, index, entry);
                    } else {
                      widget.onOpenEntry(entry);
                    }
                  },
                ),
              );
            },
          ),
        );
      },
    );
  }
}
