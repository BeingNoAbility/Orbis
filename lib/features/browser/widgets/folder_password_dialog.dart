import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/theme/app_theme.dart';

/// Prompts for the password of a protected OpenList directory.
class FolderPasswordDialog extends StatefulWidget {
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
  State<FolderPasswordDialog> createState() => _FolderPasswordDialogState();
}

class _FolderPasswordDialogState extends State<FolderPasswordDialog> {
  final TextEditingController _controller = TextEditingController();
  bool _obscure = true;

  @override
  void dispose() {
    _controller.dispose();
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
          Expanded(
            child: Text(strings.l10n.passwordRequired),
          ),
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
        FilledButton(
          onPressed: _submit,
          child: Text(strings.l10n.unlock),
        ),
      ],
    );
  }
}
