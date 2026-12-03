import 'package:material_ui/material_ui.dart';

/// Prompts for the password of a protected OpenList directory.
class FolderPasswordDialog extends StatefulWidget {
  /// Creates the dialog.
  const FolderPasswordDialog({required this.path, super.key});

  /// Path that answered `[PASSWORD_REQUIRED]`.
  final String path;

  /// Shows the dialog and resolves to the entered password (or `null`).
  static Future<String?> show(BuildContext context, {required String path}) {
    return showDialog<String>(
      context: context,
      builder: (context) => FolderPasswordDialog(path: path),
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
    return AlertDialog(
      title: const Text('Password required'),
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
              labelText: 'Directory password',
              suffixIcon: IconButton(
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
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Unlock')),
      ],
    );
  }
}
