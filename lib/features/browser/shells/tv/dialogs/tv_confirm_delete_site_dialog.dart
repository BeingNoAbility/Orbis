import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/l10n/app_localizations.dart';

/// 10-foot confirmation dialog before deleting a TV site (autofocuses Cancel
/// so an accidental double-OK never deletes a site).
class TvConfirmDeleteSiteDialog extends StatefulWidget {
  /// Creates the delete-site confirmation dialog.
  const TvConfirmDeleteSiteDialog({
    required this.serverName,
    required this.strings,
    super.key,
  });

  final String serverName;
  final AppLocalizations strings;

  @override
  State<TvConfirmDeleteSiteDialog> createState() =>
      _TvConfirmDeleteSiteDialogState();
}

class _TvConfirmDeleteSiteDialogState extends State<TvConfirmDeleteSiteDialog> {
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
        backgroundColor: TvPalette.dialogSurface,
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
                      color: OrbisPalettes.dangerDark,
                      size: 24,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        strings.tvConfirmDeleteSiteTitle,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  strings.tvConfirmDeleteSiteBody(widget.serverName),
                  style: const TextStyle(
                    color: TvPalette.textSecondary,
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
                            color: focused
                                ? Colors.white
                                : TvPalette.textSecondary,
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
                      backgroundColor: OrbisPalettes.dangerDark.withValues(
                        alpha: 0.28,
                      ),
                      focusedBackgroundColor: OrbisPalettes.dangerDark,
                      borderColor: OrbisPalettes.dangerDark.withValues(
                        alpha: 0.6,
                      ),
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
                      builder: (_, focused) => Center(
                        child: Text(
                          strings.delete,
                          style: TextStyle(
                            color: focused ? TvPalette.canvas : Colors.white,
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
