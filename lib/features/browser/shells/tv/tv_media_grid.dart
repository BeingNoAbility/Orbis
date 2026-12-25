import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/tv/tv_focus_coordinator.dart';
import 'package:orbis/features/browser/shells/tv/tv_shell_widgets.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// 10-foot TV poster grid, error recovery view, and empty-state host with
/// deterministic 2D D-pad navigation (including held `KeyRepeatEvent` safety).
class TvMediaGrid extends ConsumerWidget {
  /// Creates the TV media grid viewport.
  const TvMediaGrid({
    required this.state,
    required this.strings,
    required this.activeServer,
    required this.library,
    required this.visibleEntries,
    required this.hiddenByMediaFilter,
    required this.showIndexStrip,
    required this.showHomeShelf,
    required this.siblingCoverPath,
    required this.coordinator,
    required this.onOpenPairing,
    required this.onOpenEntry,
    required this.onOpenCardAction,
    super.key,
  });

  final BrowserState state;
  final AppLocalizations strings;
  final ServerConfig? activeServer;
  final LibraryState library;
  final List<FileEntry> visibleEntries;
  final bool hiddenByMediaFilter;
  final bool showIndexStrip;
  final bool showHomeShelf;
  final String? siblingCoverPath;
  final TvFocusCoordinator coordinator;
  final VoidCallback onOpenPairing;
  final void Function(FileEntry entry) onOpenEntry;
  final void Function({
    required String serverId,
    required FileEntry entry,
    required FocusNode restoreNode,
    required VoidCallback onOpen,
  })
  onOpenCardAction;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (state.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (activeServer != null &&
        visibleEntries.isEmpty &&
        (state.errorMessage != null ||
            state.requiresPassword ||
            state.requires2fa)) {
      return _buildErrorState(context, ref, activeServer!);
    }
    if (visibleEntries.isEmpty) {
      return _buildEmptyState(ref);
    }
    return _buildPosterGrid(ref);
  }

  void _moveUpFromContent() {
    if (showIndexStrip) {
      coordinator.focusSelectedBucketChip();
    } else if (showHomeShelf && coordinator.homeShelfNodes.isNotEmpty) {
      TvLinearFocusHelper.focusAndReveal(coordinator.homeShelfNodes.first);
    } else {
      coordinator.sitePillNode.requestFocus();
    }
  }

  Widget _buildErrorState(
    BuildContext context,
    WidgetRef ref,
    ServerConfig server,
  ) {
    final hasSecondary =
        state.requires2fa || state.requiresPassword || !state.isAtRoot;
    final errorNodes = <FocusNode>[
      coordinator.emptyActionNode,
      if (hasSecondary) coordinator.errorSecondaryActionNode,
    ];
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
        ? strings.verifyTwoFactorAction
        : state.requiresPassword
        ? strings.unlock
        : strings.retry;
    final formattedError = (state.error != null || state.errorMessage != null)
        ? formatCoreError(state.error ?? state.errorMessage!, strings)
        : state.requires2fa
        ? strings.verifyTwoFactorAction
        : strings.unlock;

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(errorIcon, size: 54, color: OrbisPalettes.dangerDark),
            const SizedBox(height: 14),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Text(
                formattedError,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: TvPalette.textSecondary,
                  fontSize: 16.5,
                ),
              ),
            ),
            const SizedBox(height: 20),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TvHeaderPill(
                  focusNode: coordinator.emptyActionNode,
                  icon: primaryIcon,
                  label: primaryLabel,
                  maxLabelWidth: 280,
                  highlighted: true,
                  autofocus: true,
                  onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
                    e,
                    current: coordinator.emptyActionNode,
                    nodes: errorNodes,
                    onMoveUp: _moveUpFromContent,
                    clampHorizontal: true,
                    clampUp: true,
                    clampDown: true,
                  ),
                  onPressed: () =>
                      _handlePrimaryErrorAction(context, ref, server),
                ),
                if (hasSecondary) ...[
                  const SizedBox(width: 12),
                  TvHeaderPill(
                    focusNode: coordinator.errorSecondaryActionNode,
                    icon: (state.requires2fa || state.requiresPassword)
                        ? Icons.refresh_rounded
                        : Icons.arrow_upward_rounded,
                    label: (state.requires2fa || state.requiresPassword)
                        ? strings.retry
                        : strings.goUp,
                    maxLabelWidth: 240,
                    onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
                      e,
                      current: coordinator.errorSecondaryActionNode,
                      nodes: errorNodes,
                      onMoveUp: _moveUpFromContent,
                      clampHorizontal: true,
                      clampUp: true,
                      clampDown: true,
                    ),
                    onPressed: () => _handleSecondaryErrorAction(ref),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _handlePrimaryErrorAction(
    BuildContext context,
    WidgetRef ref,
    ServerConfig server,
  ) {
    if (state.requires2fa) {
      unawaited(
        BrowserEntryActions.promptOpenList2fa(
          context,
          ref,
          serverId: server.id,
          siteName: server.name,
          paneId: BrowserPaneId.primary,
          dismissOnCancel: true,
        ).then((_) => coordinator.scheduleTvFocusRestoreAfterModal()),
      );
    } else if (state.requiresPassword) {
      unawaited(
        BrowserEntryActions.promptFolderPassword(
          context,
          ref,
          path: state.effectiveErrorPath,
          paneId: BrowserPaneId.primary,
        ).then((_) => coordinator.scheduleTvFocusRestoreAfterModal()),
      );
    } else {
      coordinator.parkFocusForDirectoryTransition();
      unawaited(ref.read(browserProvider.notifier).retryLastFailedTarget());
    }
  }

  void _handleSecondaryErrorAction(WidgetRef ref) {
    if (state.requires2fa || state.requiresPassword) {
      coordinator.parkFocusForDirectoryTransition();
      unawaited(ref.read(browserProvider.notifier).retryLastFailedTarget());
    } else {
      coordinator.goUpDirectory(state);
    }
  }

  KeyEventResult _handleSingleActionKey(
    KeyEvent e, {
    required VoidCallback onMoveUp,
  }) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (e.logicalKey == LogicalKeyboardKey.arrowUp) {
      onMoveUp();
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.arrowDown ||
        e.logicalKey == LogicalKeyboardKey.arrowLeft ||
        e.logicalKey == LogicalKeyboardKey.arrowRight) {
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _buildEmptyState(WidgetRef ref) {
    final bucket = coordinator.selectedBucket;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (bucket != 'ALL' && state.isLoadingMore)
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
              color: TvPalette.textMuted,
            ),
          const SizedBox(height: 14),
          Text(
            activeServer == null
                ? strings.useScanToPairAbove
                : bucket != 'ALL' && state.isLoadingMore
                ? strings.loadingFullDirectoryIndex
                : hiddenByMediaFilter
                ? strings.noMediaFilesHereNon(state.entries.length)
                : bucket != 'ALL'
                ? strings.noItemsInThisFolder(bucket)
                : strings.thisFolderIsEmpty,
            style: const TextStyle(
              color: TvPalette.textSecondary,
              fontSize: 17,
            ),
          ),
          if (activeServer == null) ...[
            const SizedBox(height: 20),
            TvHeaderPill(
              focusNode: coordinator.emptyActionNode,
              icon: Icons.qr_code_2_rounded,
              label: strings.scanQrToAddSite,
              maxLabelWidth: 360,
              highlighted: true,
              autofocus: true,
              onDirectionalKey: (e) => _handleSingleActionKey(
                e,
                onMoveUp: () => coordinator.sitePillNode.requestFocus(),
              ),
              onPressed: onOpenPairing,
            ),
          ] else if (hiddenByMediaFilter) ...[
            const SizedBox(height: 18),
            TvHeaderPill(
              focusNode: coordinator.emptyActionNode,
              icon: Icons.folder_copy_outlined,
              label: strings.showAllFiles,
              maxLabelWidth: 360,
              highlighted: true,
              autofocus: true,
              onDirectionalKey: (e) =>
                  _handleSingleActionKey(e, onMoveUp: _moveUpFromContent),
              onPressed: () => ref
                  .read(appSettingsProvider.notifier)
                  .setTvMediaOnlyFilter(false),
            ),
          ] else if (!state.isAtRoot) ...[
            const SizedBox(height: 18),
            TvHeaderPill(
              focusNode: coordinator.emptyActionNode,
              icon: Icons.arrow_upward_rounded,
              label: strings.goUp,
              maxLabelWidth: 360,
              highlighted: true,
              autofocus: true,
              onDirectionalKey: (e) =>
                  _handleSingleActionKey(e, onMoveUp: _moveUpFromContent),
              onPressed: () => coordinator.goUpDirectory(state),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPosterGrid(WidgetRef ref) {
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
        coordinator.lastCrossAxisCount = crossAxisCount;
        coordinator.lastRowExtent = rowExtent;

        return NotificationListener<ScrollNotification>(
          onNotification: (notification) {
            if (coordinator.selectedBucket == 'ALL' &&
                state.hasMore &&
                !state.isLoadingMore &&
                notification.metrics.extentAfter < 1000) {
              unawaited(ref.read(browserProvider.notifier).loadMore());
            }
            return false;
          },
          child: GridView.builder(
            controller: coordinator.gridScrollController,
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
                (coordinator.selectedBucket == 'ALL' && state.isLoadingMore
                    ? 1
                    : 0),
            itemBuilder: (_, index) {
              if (index >= visibleEntries.length) {
                return const Center(child: CircularProgressIndicator());
              }
              return _buildGridCardItem(
                ref,
                index: index,
                crossAxisCount: crossAxisCount,
                rowExtent: rowExtent,
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildGridCardItem(
    WidgetRef ref, {
    required int index,
    required int crossAxisCount,
    required double rowExtent,
  }) {
    final entry = visibleEntries[index];
    final node = coordinator.nodeForIndex(index);
    if (coordinator.pendingFocusIndex == index) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        coordinator.fulfillPendingFocus(index);
      });
    }
    final isFav =
        activeServer != null &&
        library.isFavorite(activeServer!.id, entry.path);
    void activateEntry() {
      if (entry.isDir) {
        coordinator.enterDir(state, index, entry);
      } else {
        onOpenEntry(entry);
      }
    }

    return RepaintBoundary(
      child: TvCard(
        entry: entry,
        fallbackCoverPath: !entry.isDir && entry.fileType == FileType.video
            ? siblingCoverPath
            : null,
        l10n: strings,
        isFavorite: isFav,
        focusNode: node,
        onDirectionalKey: (event) => _handleGridCardKey(
          ref,
          event: event,
          index: index,
          crossAxisCount: crossAxisCount,
          rowExtent: rowExtent,
        ),
        onFocused: () => coordinator.recordCardFocused(
          index: index,
          serverId: activeServer?.id,
          state: state,
          visibleCount: visibleEntries.length,
          crossAxisCount: crossAxisCount,
        ),
        onSelect: activateEntry,
        onLongPress: activeServer == null
            ? null
            : () => onOpenCardAction(
                serverId: activeServer!.id,
                entry: entry,
                restoreNode: node,
                onOpen: activateEntry,
              ),
      ),
    );
  }

  KeyEventResult _handleGridCardKey(
    WidgetRef ref, {
    required KeyEvent event,
    required int index,
    required int crossAxisCount,
    required double rowExtent,
  }) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final isRepeat = event is KeyRepeatEvent;
    final key = event.logicalKey;
    final lastRow = (visibleEntries.length - 1) ~/ crossAxisCount;
    final myRow = index ~/ crossAxisCount;
    final myCol = index % crossAxisCount;

    if (key == LogicalKeyboardKey.arrowUp) {
      if (myRow == 0) {
        _moveUpFromContent();
      } else {
        coordinator.focusGridIndex(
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
        coordinator.focusGridIndex(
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
      if (myCol < crossAxisCount - 1 && index + 1 < visibleEntries.length) {
        coordinator.focusGridIndex(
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
        coordinator.focusGridIndex(
          nextRowIdx,
          visibleCount: visibleEntries.length,
          crossAxisCount: crossAxisCount,
          rowExtent: rowExtent,
          isRepeat: isRepeat,
        );
      } else if (myRow < lastRow) {
        coordinator.focusGridIndex(
          visibleEntries.length - 1,
          visibleCount: visibleEntries.length,
          crossAxisCount: crossAxisCount,
          rowExtent: rowExtent,
          isRepeat: isRepeat,
        );
      } else if (coordinator.selectedBucket == 'ALL' &&
          state.hasMore &&
          !state.isLoadingMore) {
        unawaited(ref.read(browserProvider.notifier).loadMore());
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }
}
