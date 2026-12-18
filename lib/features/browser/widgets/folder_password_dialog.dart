import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';

/// Prompts for the password of a protected OpenList directory.
class FolderPasswordDialog extends ConsumerStatefulWidget {
  /// Creates the dialog.
  const FolderPasswordDialog({required this.path, this.strings, super.key});

  /// Path that answered `[PASSWORD_REQUIRED]`.
  final String path;

  /// Optional localized strings bundle (falls back to English when omitted).
  final AppStrings? strings;

  /// Shows the dialog and resolves to the entered password (or `null`).
  static Future<String?> show(
    BuildContext context, {
    required String path,
    AppStrings? strings,
  }) {
    return showDialog<String>(
      context: context,
      builder: (context) => FolderPasswordDialog(path: path, strings: strings),
    );
  }

  @override
  ConsumerState<FolderPasswordDialog> createState() =>
      _FolderPasswordDialogState();
}

class _FolderPasswordDialogState extends ConsumerState<FolderPasswordDialog> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _tvFieldNode = FocusNode(debugLabel: 'tv-folder-pwd-input');
  final FocusNode _tvVisNode = FocusNode(debugLabel: 'tv-folder-pwd-vis');
  final FocusNode _tvCancelNode = FocusNode(debugLabel: 'tv-folder-pwd-cancel');
  final FocusNode _tvUnlockNode = FocusNode(debugLabel: 'tv-folder-pwd-unlock');
  final ValueNotifier<int> _exitEditSignal = ValueNotifier<int>(0);
  bool _obscure = true;
  bool _tvEditing = false;
  DateTime? _lastEditExitAt;

  @override
  void dispose() {
    _controller.dispose();
    _tvFieldNode.dispose();
    _tvVisNode.dispose();
    _tvCancelNode.dispose();
    _tvUnlockNode.dispose();
    _exitEditSignal.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _controller.text;
    if (value.isEmpty) return;
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    final strings = widget.strings ?? const AppStrings(AppLanguage.en);
    final isTv =
        const bool.fromEnvironment('ORBIS_FORCE_TV') ||
        ref.watch(nativeAndroidTvProvider);

    if (isTv) {
      final l10n = strings.l10n;
      final actions = <FocusNode>[_tvCancelNode, _tvUnlockNode];
      return Theme(
        data: AppTheme.dark(),
        child: PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            final now = DateTime.now();
            if (_tvEditing) {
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
              constraints: const BoxConstraints(maxWidth: 500),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 18),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.lock_outline_rounded,
                          color: AppTheme.focusRing,
                          size: 22,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                l10n.passwordRequired,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 19,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                widget.path,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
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
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: TvEditableField(
                            controller: _controller,
                            focusNode: _tvFieldNode,
                            autofocus: true,
                            label: l10n.directoryPassword,
                            hintText: l10n.directoryPassword,
                            icon: Icons.key_outlined,
                            obscureText: _obscure,
                            editHint: l10n.tvPressOkToEdit,
                            editingHint: l10n.tvPressBackWhenDone,
                            exitEditSignal: _exitEditSignal,
                            onEditingChanged: (editing) {
                              if (!editing && _tvEditing) {
                                _lastEditExitAt = DateTime.now();
                              }
                              if (mounted && _tvEditing != editing) {
                                setState(() => _tvEditing = editing);
                              }
                            },
                            clampUp: true,
                            clampLeft: true,
                            onMoveRight: () =>
                                TvLinearFocusHelper.focusAndReveal(_tvVisNode),
                            onMoveDown: () =>
                                TvLinearFocusHelper.focusAndReveal(
                                  _tvUnlockNode,
                                ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        TvFocusableSurface(
                          focusNode: _tvVisNode,
                          width: 52,
                          height: 58,
                          borderRadius: 14,
                          borderWidth: 2.2,
                          tooltip: _obscure
                              ? l10n.showPassword
                              : l10n.hidePassword,
                          backgroundColor: const Color(0xFF0B1220),
                          focusedBackgroundColor: const Color(0xFF1A2B49),
                          borderColor: Colors.white.withValues(alpha: 0.16),
                          focusedBorderColor: AppTheme.focusRing,
                          clampUp: true,
                          clampRight: true,
                          onMoveLeft: () =>
                              TvLinearFocusHelper.focusAndReveal(_tvFieldNode),
                          onMoveDown: () =>
                              TvLinearFocusHelper.focusAndReveal(_tvUnlockNode),
                          onPressed: () => setState(() => _obscure = !_obscure),
                          builder: (_, focused) => Center(
                            child: Icon(
                              _obscure
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                              size: 20,
                              color: focused
                                  ? AppTheme.focusRing
                                  : Colors.white70,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TvFocusableSurface(
                          focusNode: _tvCancelNode,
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
                                current: _tvCancelNode,
                                nodes: actions,
                                onMoveUp: () =>
                                    TvLinearFocusHelper.focusAndReveal(
                                      _tvFieldNode,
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
                          focusNode: _tvUnlockNode,
                          height: 42,
                          borderRadius: 12,
                          borderWidth: 2,
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          backgroundColor: AppTheme.focusRing.withValues(
                            alpha: 0.28,
                          ),
                          focusedBackgroundColor: AppTheme.focusRing,
                          borderColor: AppTheme.focusRing.withValues(
                            alpha: 0.72,
                          ),
                          focusedBorderColor: Colors.white,
                          focusedGlow: true,
                          onDirectionalKey: (e) =>
                              TvLinearFocusHelper.handleRowKey(
                                e,
                                current: _tvUnlockNode,
                                nodes: actions,
                                onMoveUp: () =>
                                    TvLinearFocusHelper.focusAndReveal(
                                      _tvFieldNode,
                                    ),
                                clampHorizontal: true,
                                clampDown: true,
                              ),
                          onPressed: _submit,
                          builder: (_, focused) => Center(
                            child: Text(
                              l10n.unlock,
                              style: TextStyle(
                                color: focused
                                    ? const Color(0xFF07111F)
                                    : Colors.white,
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
        ),
      );
    }

    return AlertDialog(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusXl),
      ),
      title: Row(
        children: [
          Icon(
            Icons.lock_outline_rounded,
            color: Theme.of(context).colorScheme.primary,
          ),
          const SizedBox(width: 10),
          Expanded(child: Text(strings.l10n.passwordRequired)),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.path, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 12),
          TextField(
            controller: _controller,
            autofocus: true,
            obscureText: _obscure,
            decoration: InputDecoration(
              labelText: strings.l10n.directoryPassword,
              suffixIcon: IconButton(
                tooltip: _obscure
                    ? strings.l10n.showPassword
                    : strings.l10n.hidePassword,
                onPressed: () => setState(() => _obscure = !_obscure),
                icon: Icon(
                  _obscure
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 18,
                ),
              ),
            ),
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(strings.cancel),
        ),
        FilledButton(onPressed: _submit, child: Text(strings.l10n.unlock)),
      ],
    );
  }
}
