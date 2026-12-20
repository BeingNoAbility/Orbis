part of '../tv_shell.dart';

/// 10-foot TV poster grid and empty-state content host with deterministic
/// 2D D-pad navigation (including held `KeyRepeatEvent` protection).
extension _TvShellGrid on _TvShellState {
  Widget _buildTvContentArea({
    required BuildContext context,
    required BrowserState state,
    required AppStrings strings,
    required ServerConfig? activeServer,
    required LibraryState library,
    required List<FileEntry> visibleEntries,
    required bool hiddenByMediaFilter,
    required bool showIndexStrip,
    required bool showHomeShelf,
    required String? siblingCoverPath,
  }) {
    if (state.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (activeServer != null &&
        visibleEntries.isEmpty &&
        (state.errorMessage != null ||
            state.requiresPassword ||
            state.requires2fa)) {
      final hasSecondary =
          state.requires2fa || state.requiresPassword || !state.isAtRoot;
      final errorNodes = <FocusNode>[
        _emptyActionNode,
        if (hasSecondary) _errorSecondaryActionNode,
      ];
      void moveUpFromError() {
        if (showIndexStrip) {
          _focusSelectedBucketChip();
        } else if (showHomeShelf && _homeShelfNodes.isNotEmpty) {
          TvLinearFocusHelper.focusAndReveal(_homeShelfNodes.first);
        } else {
          _sitePillNode.requestFocus();
        }
      }

      final errorIcon = state.requires2fa
          ? Icons.verified_user_outlined
          : state.requiresPassword
          ? Icons.lock_outline_rounded
          : Icons.error_outline_rounded;
      final primaryIcon = state.requires2fa
          ? Icons.verified_user_outlined
          : state.requiresPassword
          ? Icons.lock_open_rounded
          : Icons.refresh_rounded;
      final primaryLabel = state.requires2fa
          ? strings.l10n.verifyTwoFactorAction
          : state.requiresPassword
          ? strings.l10n.unlock
          : strings.l10n.retry;
      final formattedError = state.errorMessage != null
          ? formatCoreError(state.errorMessage!, strings)
          : state.requires2fa
          ? strings.l10n.verifyTwoFactorAction
          : strings.l10n.unlock;

      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(errorIcon, size: 54, color: const Color(0xFFFCA5A5)),
              const SizedBox(height: 14),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: Text(
                  formattedError,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white70, fontSize: 16.5),
                ),
              ),
              const SizedBox(height: 20),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _TvHeaderPill(
                    focusNode: _emptyActionNode,
                    icon: primaryIcon,
                    label: primaryLabel,
                    maxLabelWidth: 280,
                    highlighted: true,
                    autofocus: true,
                    onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
                      e,
                      current: _emptyActionNode,
                      nodes: errorNodes,
                      onMoveUp: moveUpFromError,
                      clampHorizontal: true,
                      clampUp: true,
                      clampDown: true,
                    ),
                    onPressed: () {
                      if (state.requires2fa) {
                        unawaited(
                          BrowserEntryActions.promptOpenList2fa(
                            context,
                            ref,
                            serverId: activeServer.id,
                            siteName: activeServer.name,
                            paneId: BrowserPaneId.primary,
                            dismissOnCancel: true,
                          ).then((_) => _scheduleTvFocusRestoreAfterModal()),
                        );
                      } else if (state.requiresPassword) {
                        unawaited(
                          BrowserEntryActions.promptFolderPassword(
                            context,
                            ref,
                            path: state.effectiveErrorPath,
                            paneId: BrowserPaneId.primary,
                          ).then((_) => _scheduleTvFocusRestoreAfterModal()),
                        );
                      } else {
                        _parkFocusForDirectoryTransition();
                        unawaited(
                          ref
                              .read(browserProvider.notifier)
                              .retryLastFailedTarget(),
                        );
                      }
                    },
                  ),
                  if (hasSecondary) ...[
                    const SizedBox(width: 12),
                    _TvHeaderPill(
                      focusNode: _errorSecondaryActionNode,
                      icon: (state.requires2fa || state.requiresPassword)
                          ? Icons.refresh_rounded
                          : Icons.arrow_upward_rounded,
                      label: (state.requires2fa || state.requiresPassword)
                          ? strings.l10n.retry
                          : strings.l10n.goUp,
                      maxLabelWidth: 240,
                      onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
                        e,
                        current: _errorSecondaryActionNode,
                        nodes: errorNodes,
                        onMoveUp: moveUpFromError,
                        clampHorizontal: true,
                        clampUp: true,
                        clampDown: true,
                      ),
                      onPressed: () {
                        if (state.requires2fa || state.requiresPassword) {
                          _parkFocusForDirectoryTransition();
                          unawaited(
                            ref
                                .read(browserProvider.notifier)
                                .retryLastFailedTarget(),
                          );
                        } else {
                          _goUpDirectory(state);
                        }
                      },
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      );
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
                focusNode: _emptyActionNode,
                icon: Icons.qr_code_2_rounded,
                label: strings.l10n.scanQrToAddSite,
                maxLabelWidth: 360,
                highlighted: true,
                autofocus: true,
                onDirectionalKey: (e) {
                  if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
                    return KeyEventResult.ignored;
                  }
                  if (e.logicalKey == LogicalKeyboardKey.arrowUp) {
                    _sitePillNode.requestFocus();
                    return KeyEventResult.handled;
                  }
                  if (e.logicalKey == LogicalKeyboardKey.arrowDown ||
                      e.logicalKey == LogicalKeyboardKey.arrowLeft ||
                      e.logicalKey == LogicalKeyboardKey.arrowRight) {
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
                focusNode: _emptyActionNode,
                icon: Icons.folder_copy_outlined,
                label: strings.l10n.showAllFiles,
                maxLabelWidth: 360,
                highlighted: true,
                autofocus: true,
                onDirectionalKey: (e) {
                  if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
                    return KeyEventResult.ignored;
                  }
                  if (e.logicalKey == LogicalKeyboardKey.arrowUp) {
                    if (showIndexStrip) {
                      _focusSelectedBucketChip();
                    } else if (showHomeShelf && _homeShelfNodes.isNotEmpty) {
                      TvLinearFocusHelper.focusAndReveal(_homeShelfNodes.first);
                    } else {
                      _sitePillNode.requestFocus();
                    }
                    return KeyEventResult.handled;
                  }
                  if (e.logicalKey == LogicalKeyboardKey.arrowDown ||
                      e.logicalKey == LogicalKeyboardKey.arrowLeft ||
                      e.logicalKey == LogicalKeyboardKey.arrowRight) {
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
                focusNode: _emptyActionNode,
                icon: Icons.arrow_upward_rounded,
                label: strings.l10n.goUp,
                maxLabelWidth: 360,
                highlighted: true,
                autofocus: true,
                onDirectionalKey: (e) {
                  if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
                    return KeyEventResult.ignored;
                  }
                  if (e.logicalKey == LogicalKeyboardKey.arrowUp) {
                    if (showIndexStrip) {
                      _focusSelectedBucketChip();
                    } else if (showHomeShelf && _homeShelfNodes.isNotEmpty) {
                      TvLinearFocusHelper.focusAndReveal(_homeShelfNodes.first);
                    } else {
                      _sitePillNode.requestFocus();
                    }
                    return KeyEventResult.handled;
                  }
                  if (e.logicalKey == LogicalKeyboardKey.arrowDown ||
                      e.logicalKey == LogicalKeyboardKey.arrowLeft ||
                      e.logicalKey == LogicalKeyboardKey.arrowRight) {
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                onPressed: () => _goUpDirectory(state),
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
        final cardWidth =
            (gridWidth - (crossAxisCount - 1) * 16) / crossAxisCount;
        final cardHeight = cardWidth / 0.70;
        final rowExtent = cardHeight + 16.0;
        _lastCrossAxisCount = crossAxisCount;
        _lastRowExtent = rowExtent;

        return NotificationListener<ScrollNotification>(
          onNotification: (notification) {
            if (_selectedBucket == 'ALL' &&
                state.hasMore &&
                !state.isLoadingMore &&
                notification.metrics.extentAfter < 1000) {
              unawaited(ref.read(browserProvider.notifier).loadMore());
            }
            return false;
          },
          child: GridView.builder(
            controller: _gridScrollController,
            scrollCacheExtent: const ScrollCacheExtent.pixels(900.0),
            padding: const EdgeInsets.fromLTRB(6, 6, 6, 14),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: crossAxisCount,
              mainAxisSpacing: 16,
              crossAxisSpacing: 16,
              childAspectRatio: 0.70,
            ),
            itemCount:
                visibleEntries.length +
                (_selectedBucket == 'ALL' && state.isLoadingMore ? 1 : 0),
            itemBuilder: (context, index) {
              if (index >= visibleEntries.length) {
                return const Center(child: CircularProgressIndicator());
              }
              final entry = visibleEntries[index];
              final lastRow = (visibleEntries.length - 1) ~/ crossAxisCount;
              final myRow = index ~/ crossAxisCount;
              final myCol = index % crossAxisCount;
              final node = _nodeForIndex(index);
              if (_pendingFocusIndex == index) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  _fulfillPendingFocus(index);
                });
              }
              final isFav =
                  activeServer != null &&
                  library.isFavorite(activeServer.id, entry.path);
              return RepaintBoundary(
                child: _TvCard(
                  entry: entry,
                  fallbackCoverPath:
                      !entry.isDir && entry.fileType == FileType.video
                      ? siblingCoverPath
                      : null,
                  isZh: strings.isZh,
                  isFavorite: isFav,
                  focusNode: node,
                  onDirectionalKey: (event) {
                    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
                      return KeyEventResult.ignored;
                    }
                    final isRepeat = event is KeyRepeatEvent;
                    final key = event.logicalKey;
                    if (key == LogicalKeyboardKey.arrowUp) {
                      if (myRow == 0) {
                        if (showIndexStrip) {
                          _focusSelectedBucketChip();
                        } else if (showHomeShelf &&
                            _homeShelfNodes.isNotEmpty) {
                          TvLinearFocusHelper.focusAndReveal(
                            _homeShelfNodes.first,
                          );
                        } else {
                          _sitePillNode.requestFocus();
                        }
                      } else {
                        _focusGridIndex(
                          index - crossAxisCount,
                          visibleCount: visibleEntries.length,
                          crossAxisCount: crossAxisCount,
                          rowExtent: rowExtent,
                          isRepeat: isRepeat,
                        );
                      }
                      return KeyEventResult.handled;
                    }
                    if (key == LogicalKeyboardKey.arrowLeft) {
                      if (myCol > 0) {
                        _focusGridIndex(
                          index - 1,
                          visibleCount: visibleEntries.length,
                          crossAxisCount: crossAxisCount,
                          rowExtent: rowExtent,
                          isRepeat: isRepeat,
                        );
                      }
                      return KeyEventResult.handled;
                    }
                    if (key == LogicalKeyboardKey.arrowRight) {
                      if (myCol < crossAxisCount - 1 &&
                          index + 1 < visibleEntries.length) {
                        _focusGridIndex(
                          index + 1,
                          visibleCount: visibleEntries.length,
                          crossAxisCount: crossAxisCount,
                          rowExtent: rowExtent,
                          isRepeat: isRepeat,
                        );
                      }
                      return KeyEventResult.handled;
                    }
                    if (key == LogicalKeyboardKey.arrowDown) {
                      final nextRowIdx = index + crossAxisCount;
                      if (nextRowIdx < visibleEntries.length) {
                        _focusGridIndex(
                          nextRowIdx,
                          visibleCount: visibleEntries.length,
                          crossAxisCount: crossAxisCount,
                          rowExtent: rowExtent,
                          isRepeat: isRepeat,
                        );
                      } else if (myRow < lastRow) {
                        _focusGridIndex(
                          visibleEntries.length - 1,
                          visibleCount: visibleEntries.length,
                          crossAxisCount: crossAxisCount,
                          rowExtent: rowExtent,
                          isRepeat: isRepeat,
                        );
                      } else if (_selectedBucket == 'ALL' &&
                          state.hasMore &&
                          !state.isLoadingMore) {
                        unawaited(
                          ref.read(browserProvider.notifier).loadMore(),
                        );
                      }
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  onFocused: () {
                    if (_pendingFocusIndex == index) {
                      _pendingFocusIndex = null;
                    }
                    if (_selectedBucket == 'ALL' && !state.isSearching) {
                      _focusMemory[_focusMemoryKey(
                            activeServer?.id,
                            state.path,
                          )] =
                          index;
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
                    final prefetchLookahead = math.min(
                      crossAxisCount * 3,
                      math.max(crossAxisCount, visibleEntries.length ~/ 2),
                    );
                    if (_selectedBucket == 'ALL' &&
                        state.hasMore &&
                        !state.isLoadingMore &&
                        index >= visibleEntries.length - prefetchLookahead) {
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
                  onLongPress: activeServer == null
                      ? null
                      : () => unawaited(
                          _openCardActionDialog(
                            context,
                            strings: strings,
                            serverId: activeServer.id,
                            entry: entry,
                            restoreNode: node,
                            onOpen: () {
                              if (entry.isDir) {
                                _enterDir(state, index, entry);
                              } else {
                                widget.onOpenEntry(entry);
                              }
                            },
                          ),
                        ),
                ),
              );
            },
          ),
        );
      },
    );
  }
}
