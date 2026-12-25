import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/l10n/app_localizations.dart';

/// 10-foot Android TV Search dialog using a two-stage [TvEditableField] and
/// single-level `PopScope` back guard so remote arrows never get trapped.
class TvSearchDialog extends StatefulWidget {
  /// Creates the TV search dialog.
  const TvSearchDialog({
    required this.strings,
    required this.initialKeyword,
    required this.isSearching,
    super.key,
  });

  final AppLocalizations strings;
  final String initialKeyword;
  final bool isSearching;

  @override
  State<TvSearchDialog> createState() => _TvSearchDialogState();
}

class _TvSearchDialogState extends State<TvSearchDialog> {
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
    final l10n = widget.strings;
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
          backgroundColor: TvPalette.dialogSurface,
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
                  _buildHeader(l10n),
                  const SizedBox(height: 16),
                  _buildField(l10n),
                  const SizedBox(height: 18),
                  _buildActions(context, l10n),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(AppLocalizations l10n) {
    return Row(
      children: [
        const Icon(Icons.search_rounded, color: AppTheme.focusRing, size: 22),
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
                  color: CinemaPalette.textSecondary,
                  fontSize: 12.5,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildField(AppLocalizations l10n) {
    return TvEditableField(
      controller: _controller,
      focusNode: _fieldNode,
      autofocus: true,
      label: l10n.searchAction,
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
      onMoveDown: () => TvLinearFocusHelper.focusAndReveal(_submitNode),
    );
  }

  Widget _buildActions(BuildContext context, AppLocalizations l10n) {
    final buttons = <FocusNode>[
      if (widget.isSearching) _clearNode,
      _cancelNode,
      _submitNode,
    ];
    return Row(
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
            focusedBackgroundColor: Colors.white.withValues(alpha: 0.16),
            borderColor: Colors.white.withValues(alpha: 0.14),
            focusedBorderColor: Colors.white,
            onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
              e,
              current: _clearNode,
              nodes: buttons,
              onMoveUp: () => TvLinearFocusHelper.focusAndReveal(_fieldNode),
              clampHorizontal: true,
              clampDown: true,
            ),
            onPressed: () => Navigator.of(context).pop(''),
            builder: (_, focused) => Center(
              child: Text(
                l10n.clearSearchButton,
                style: TextStyle(
                  color: focused ? Colors.white : CinemaPalette.textSecondary,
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
          focusedBackgroundColor: Colors.white.withValues(alpha: 0.16),
          borderColor: Colors.white.withValues(alpha: 0.14),
          focusedBorderColor: Colors.white,
          onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
            e,
            current: _cancelNode,
            nodes: buttons,
            onMoveUp: () => TvLinearFocusHelper.focusAndReveal(_fieldNode),
            clampHorizontal: true,
            clampDown: true,
          ),
          onPressed: () => Navigator.of(context).pop(),
          builder: (_, focused) => Center(
            child: Text(
              l10n.cancel,
              style: TextStyle(
                color: focused ? Colors.white : CinemaPalette.textSecondary,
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
          backgroundColor: AppTheme.focusRing.withValues(alpha: 0.28),
          focusedBackgroundColor: AppTheme.focusRing,
          borderColor: AppTheme.focusRing.withValues(alpha: 0.72),
          focusedBorderColor: Colors.white,
          focusedGlow: true,
          onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
            e,
            current: _submitNode,
            nodes: buttons,
            onMoveUp: () => TvLinearFocusHelper.focusAndReveal(_fieldNode),
            clampHorizontal: true,
            clampDown: true,
          ),
          onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
          builder: (_, focused) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.search_rounded,
                size: 18,
                color: focused ? TvPalette.canvas : Colors.white,
              ),
              const SizedBox(width: 6),
              Text(
                l10n.searchAction,
                style: TextStyle(
                  color: focused ? TvPalette.canvas : Colors.white,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
