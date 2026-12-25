import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/library_lists.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;

/// 10-foot TV Favorites manager dialog with top quick-pin shortcuts for minimal
/// 5-button remotes and cross-site favorite navigation.
class TvFavoritesDialog extends ConsumerStatefulWidget {
  /// Creates the TV favorites dialog.
  const TvFavoritesDialog({
    required this.strings,
    required this.currentPath,
    required this.isAtRoot,
    required this.focusedEntry,
    super.key,
  });

  final AppLocalizations strings;
  final String currentPath;
  final bool isAtRoot;
  final FileEntry? focusedEntry;

  @override
  ConsumerState<TvFavoritesDialog> createState() => _TvFavoritesDialogState();
}

class _TvFavoritesDialogState extends ConsumerState<TvFavoritesDialog> {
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

  void _moveVertical({
    required List<List<FocusNode>> allRows,
    required int favStartRowIdx,
    required int closeRowIdx,
    required int currentRowIndex,
    required int delta,
    required int col,
  }) {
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
      final desired = (favIdx * avgExtent - pos.viewportDimension * 0.35).clamp(
        0.0,
        pos.maxScrollExtent,
      );
      _favScrollController.jumpTo(desired);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || favIdx >= _favRowNodes.length) return;
        TvLinearFocusHelper.focusAndReveal(_favRowNodes[favIdx][safeCol]);
      });
    }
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

    void moveVertical(int currentRowIndex, int delta, int col) => _moveVertical(
      allRows: allRows,
      favStartRowIdx: favStartRowIdx,
      closeRowIdx: closeRowIdx,
      currentRowIndex: currentRowIndex,
      delta: delta,
      col: col,
    );

    final firstTarget = allRows.first.first;
    if (!_initialFocused) {
      _initialFocused = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) TvLinearFocusHelper.focusAndReveal(firstTarget);
      });
    }

    return Theme(
      data: AppTheme.dark(),
      child: Dialog(
        backgroundColor: TvPalette.dialogSurface,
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
                _buildHeader(strings, validFavorites.length),
                const SizedBox(height: 12),
                if (showPinFocused) ...[
                  _buildPinFocusedTile(
                    strings: strings,
                    activeId: activeId,
                    focusedEntry: focusedEntry,
                    focusedIsFav: library.isFavorite(
                      activeId,
                      focusedEntry.path,
                    ),
                    autofocus: identical(firstTarget, _pinFocusedNode),
                    rowIdx: pinFocusedRowIdx,
                    moveVertical: moveVertical,
                  ),
                  const SizedBox(height: 8),
                ],
                if (showPinFolder) ...[
                  _buildPinFolderTile(
                    strings: strings,
                    activeId: activeId,
                    currentDirName: currentDirName,
                    folderIsFav: library.isFavorite(
                      activeId,
                      widget.currentPath,
                    ),
                    autofocus: identical(firstTarget, _pinFolderNode),
                    rowIdx: pinFolderRowIdx,
                    moveVertical: moveVertical,
                  ),
                  const SizedBox(height: 10),
                ],
                if (validFavorites.isEmpty)
                  _buildEmptyState(strings)
                else
                  Flexible(
                    child: _buildFavoritesList(
                      context,
                      strings: strings,
                      servers: servers,
                      validFavorites: validFavorites,
                      firstTarget: firstTarget,
                      favStartRowIdx: favStartRowIdx,
                      moveVertical: moveVertical,
                    ),
                  ),
                const SizedBox(height: 14),
                _buildCloseButton(
                  context,
                  strings: strings,
                  autofocus: identical(firstTarget, _closeNode),
                  closeRowIdx: closeRowIdx,
                  moveVertical: moveVertical,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(AppLocalizations strings, int count) {
    return Row(
      children: [
        const Icon(
          Icons.star_rounded,
          color: OrbisPalettes.warningDark,
          size: 24,
        ),
        const SizedBox(width: 10),
        Text(
          count == 0
              ? strings.favoritesTitle
              : '${strings.favoritesTitle} ($count)',
          style: const TextStyle(
            color: Colors.white,
            fontSize: 20,
            fontWeight: FontWeight.w800,
          ),
        ),
      ],
    );
  }

  Widget _buildPinFocusedTile({
    required AppLocalizations strings,
    required String activeId,
    required FileEntry focusedEntry,
    required bool focusedIsFav,
    required bool autofocus,
    required int rowIdx,
    required void Function(int row, int delta, int col) moveVertical,
  }) {
    return TvFocusableSurface(
      focusNode: _pinFocusedNode,
      autofocus: autofocus,
      height: 46,
      borderRadius: 12,
      borderWidth: 2,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      backgroundColor: focusedIsFav
          ? OrbisPalettes.warningDark.withValues(alpha: 0.18)
          : AppTheme.seed.withValues(alpha: 0.22),
      focusedBackgroundColor: AppTheme.focusRing.withValues(alpha: 0.30),
      borderColor: focusedIsFav
          ? OrbisPalettes.warningDark.withValues(alpha: 0.55)
          : AppTheme.focusRing.withValues(alpha: 0.45),
      focusedBorderColor: Colors.white,
      onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
        e,
        current: _pinFocusedNode,
        nodes: <FocusNode>[_pinFocusedNode],
        onMoveUp: () => moveVertical(rowIdx, -1, 0),
        onMoveDown: () => moveVertical(rowIdx, 1, 0),
        clampHorizontal: true,
        clampUp: true,
        clampDown: true,
      ),
      onPressed: () {
        ref
            .read(libraryProvider.notifier)
            .toggleFavorite(serverId: activeId, entry: focusedEntry);
      },
      builder: (_, focused) => Row(
        children: [
          Icon(
            focusedIsFav ? Icons.star_rounded : Icons.star_outline_rounded,
            size: 19,
            color: focusedIsFav
                ? OrbisPalettes.warningDark
                : (focused ? Colors.white : AppTheme.focusRing),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              focusedIsFav
                  ? strings.tvUnpinFocusedItem(focusedEntry.name)
                  : strings.tvPinFocusedItem(focusedEntry.name),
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
    );
  }

  Widget _buildPinFolderTile({
    required AppLocalizations strings,
    required String activeId,
    required String currentDirName,
    required bool folderIsFav,
    required bool autofocus,
    required int rowIdx,
    required void Function(int row, int delta, int col) moveVertical,
  }) {
    return TvFocusableSurface(
      focusNode: _pinFolderNode,
      autofocus: autofocus,
      height: 46,
      borderRadius: 12,
      borderWidth: 2,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      backgroundColor: Colors.white.withValues(alpha: 0.06),
      focusedBackgroundColor: AppTheme.focusRing.withValues(alpha: 0.28),
      borderColor: Colors.white.withValues(alpha: 0.14),
      focusedBorderColor: Colors.white,
      onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
        e,
        current: _pinFolderNode,
        nodes: <FocusNode>[_pinFolderNode],
        onMoveUp: () => moveVertical(rowIdx, -1, 0),
        onMoveDown: () => moveVertical(rowIdx, 1, 0),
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
                modifiedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
                fileType: FileType.directory,
              ),
            );
      },
      builder: (_, focused) => Row(
        children: [
          Icon(
            folderIsFav ? Icons.star_rounded : Icons.create_new_folder_outlined,
            size: 19,
            color: folderIsFav
                ? OrbisPalettes.warningDark
                : (focused ? Colors.white : TvPalette.textSecondary),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              folderIsFav
                  ? strings.tvUnpinCurrentFolder(currentDirName)
                  : strings.tvPinCurrentFolder(currentDirName),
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
    );
  }

  Widget _buildEmptyState(AppLocalizations strings) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.star_outline_rounded,
            size: 40,
            color: TvPalette.textMuted.withValues(alpha: 0.65),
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
            strings.tvFavoritesEmptyHint,
            textAlign: TextAlign.center,
            style: const TextStyle(color: TvPalette.textMuted, fontSize: 13),
          ),
        ],
      ),
    );
  }

  Widget _buildFavoritesList(
    BuildContext context, {
    required AppLocalizations strings,
    required List<ServerConfig> servers,
    required List<FavoriteItem> validFavorites,
    required FocusNode firstTarget,
    required int favStartRowIdx,
    required void Function(int row, int delta, int col) moveVertical,
  }) {
    return SingleChildScrollView(
      controller: _favScrollController,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var index = 0; index < validFavorites.length; index++) ...[
            if (index > 0) const SizedBox(height: 8),
            _buildFavoriteRow(
              context,
              fav: validFavorites[index],
              index: index,
              absRowIdx: favStartRowIdx + index,
              servers: servers,
              strings: strings,
              firstTarget: firstTarget,
              moveVertical: moveVertical,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFavoriteRow(
    BuildContext context, {
    required FavoriteItem fav,
    required int index,
    required int absRowIdx,
    required List<ServerConfig> servers,
    required AppLocalizations strings,
    required FocusNode firstTarget,
    required void Function(int row, int delta, int col) moveVertical,
  }) {
    final row = _favRowNodes[index];
    final siteName = resolveLibrarySiteLabel(
      servers,
      fav.serverId,
      l10n: strings,
      compactLocal: true,
    );
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 60),
              child: TvFocusableSurface(
                focusNode: row[0],
                autofocus: identical(firstTarget, row[0]),
                borderRadius: 14,
                borderWidth: 2,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                backgroundColor: Colors.white.withValues(alpha: 0.05),
                focusedBackgroundColor: AppTheme.focusRing.withValues(
                  alpha: 0.28,
                ),
                borderColor: Colors.white.withValues(alpha: 0.10),
                focusedBorderColor: Colors.white,
                onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
                  e,
                  current: row[0],
                  nodes: row,
                  onMoveUp: () => moveVertical(absRowIdx, -1, 0),
                  onMoveDown: () => moveVertical(absRowIdx, 1, 0),
                  clampHorizontal: true,
                  clampUp: true,
                  clampDown: true,
                ),
                onPressed: () => Navigator.of(context).pop(fav),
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
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            fav.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                              fontSize: 14.5,
                            ),
                          ),
                          Text(
                            '$siteName · ${fav.path}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: TvPalette.textMuted,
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
          _buildFavoriteRemoveButton(
            fav: fav,
            index: index,
            absRowIdx: absRowIdx,
            row: row,
            strings: strings,
            moveVertical: moveVertical,
          ),
        ],
      ),
    );
  }

  Widget _buildFavoriteRemoveButton({
    required FavoriteItem fav,
    required int index,
    required int absRowIdx,
    required List<FocusNode> row,
    required AppLocalizations strings,
    required void Function(int row, int delta, int col) moveVertical,
  }) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 60),
      child: TvFocusableSurface(
        focusNode: row[1],
        tooltip: strings.removeFavorite,
        width: 64,
        borderRadius: 14,
        borderWidth: 2,
        backgroundColor: Colors.white.withValues(alpha: 0.05),
        focusedBackgroundColor: OrbisPalettes.dangerDark,
        borderColor: Colors.white.withValues(alpha: 0.10),
        focusedBorderColor: Colors.white,
        onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
          e,
          current: row[1],
          nodes: row,
          onMoveUp: () => moveVertical(absRowIdx, -1, 1),
          onMoveDown: () => moveVertical(absRowIdx, 1, 1),
          clampHorizontal: true,
          clampUp: true,
          clampDown: true,
        ),
        onPressed: () {
          ref
              .read(libraryProvider.notifier)
              .toggleFavorite(serverId: fav.serverId, entry: fav.toFileEntry());
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            final rem = _favRowNodes.length;
            if (rem > 0) {
              TvLinearFocusHelper.focusAndReveal(
                _favRowNodes[index.clamp(0, rem - 1)][0],
              );
            } else {
              TvLinearFocusHelper.focusAndReveal(_closeNode);
            }
          });
        },
        builder: (_, focused) => Center(
          child: Icon(
            focused ? Icons.delete_outline_rounded : Icons.star_rounded,
            size: 20,
            color: focused ? TvPalette.canvas : OrbisPalettes.warningDark,
          ),
        ),
      ),
    );
  }

  Widget _buildCloseButton(
    BuildContext context, {
    required AppLocalizations strings,
    required bool autofocus,
    required int closeRowIdx,
    required void Function(int row, int delta, int col) moveVertical,
  }) {
    return Align(
      alignment: Alignment.centerRight,
      child: TvFocusableSurface(
        focusNode: _closeNode,
        autofocus: autofocus,
        height: 40,
        borderRadius: 12,
        borderWidth: 2,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        backgroundColor: Colors.white.withValues(alpha: 0.07),
        focusedBackgroundColor: AppTheme.focusRing.withValues(alpha: 0.28),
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
            strings.close,
            style: TextStyle(
              color: focused ? Colors.white : TvPalette.textSecondary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }
}
