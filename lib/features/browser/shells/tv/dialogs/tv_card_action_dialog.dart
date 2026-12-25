import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// 10-foot card quick-action menu opened by holding OK (500ms) or pressing
/// the TV remote Menu/Info key on any poster card.
class TvCardActionDialog extends StatefulWidget {
  /// Creates the card action dialog.
  const TvCardActionDialog({
    required this.strings,
    required this.entry,
    required this.isFavorite,
    super.key,
  });

  final AppLocalizations strings;
  final FileEntry entry;
  final bool isFavorite;

  @override
  State<TvCardActionDialog> createState() => _TvCardActionDialogState();
}

class _TvCardActionDialogState extends State<TvCardActionDialog> {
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
        OrbisPalettes.warningDark,
        widget.isFavorite ? strings.removeFavorite : strings.pinToQuickAccess,
        'favorite',
      ),
      (
        _openNode,
        widget.entry.isDir
            ? Icons.folder_open_rounded
            : Icons.play_arrow_rounded,
        AppTheme.focusRing,
        widget.entry.isDir ? strings.openCardHint : strings.playView,
        'open',
      ),
      (
        _refreshNode,
        Icons.refresh_rounded,
        TvPalette.textSecondary,
        strings.tvRefreshFolderAndCovers,
        'refresh',
      ),
      (
        _cancelNode,
        Icons.close_rounded,
        TvPalette.textMuted,
        strings.cancel,
        null,
      ),
    ];

    return Theme(
      data: AppTheme.dark(),
      child: Dialog(
        backgroundColor: TvPalette.dialogSurface,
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
