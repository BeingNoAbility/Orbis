import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:orbis/l10n/app_localizations.dart';

/// Lifecycle-safe bilingual single-line text prompt shared across Desktop & Mobile.
///
/// Owns its [TextEditingController] inside a dedicated [State] so closing route
/// animations can NEVER trigger "TextEditingController was used after being disposed".
Future<String?> showOrbisTextDialog({
  required BuildContext context,
  required AppLocalizations strings,
  required String title,
  required String label,
  String initial = '',
  String? hintText,
  String? confirmLabel,
  TextInputType? keyboardType,
  bool trimResult = true,
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _OrbisTextDialog(
      strings: strings,
      title: title,
      label: label,
      initial: initial,
      hintText: hintText,
      confirmLabel: confirmLabel,
      keyboardType: keyboardType,
      trimResult: trimResult,
    ),
  );
}

class _OrbisTextDialog extends StatefulWidget {
  const _OrbisTextDialog({
    required this.strings,
    required this.title,
    required this.label,
    required this.initial,
    required this.trimResult,
    this.hintText,
    this.confirmLabel,
    this.keyboardType,
  });

  final AppLocalizations strings;
  final String title;
  final String label;
  final String initial;
  final String? hintText;
  final String? confirmLabel;
  final TextInputType? keyboardType;
  final bool trimResult;

  @override
  State<_OrbisTextDialog> createState() => _OrbisTextDialogState();
}

class _OrbisTextDialogState extends State<_OrbisTextDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initial);
    if (widget.initial.isNotEmpty) {
      _controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: widget.initial.length,
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final text = widget.trimResult ? _controller.text.trim() : _controller.text;
    Navigator.of(context).pop(text);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusXl),
      ),
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        keyboardType: widget.keyboardType,
        decoration: InputDecoration(
          labelText: widget.label,
          hintText: widget.hintText,
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(widget.strings.cancel),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(widget.confirmLabel ?? widget.strings.ok),
        ),
      ],
    );
  }
}

/// Unified destructive-action confirmation dialog used across ALL Desktop &
/// Mobile delete triggers (context menu, batch bar, inspector, keyboard Delete).
Future<bool> confirmDeleteEntries({
  required BuildContext context,
  required AppLocalizations strings,
  required List<FileEntry> entries,
  bool isLocal = false,
}) async {
  if (entries.isEmpty) return false;
  final dirCount = entries.where((e) => e.isDir).length;
  final title = strings.confirmPermanentDelete;
  final String body;
  if (entries.length == 1) {
    final target = entries.first;
    final kind = target.isDir ? (strings.folderAndAllOfIts) : (strings.file);
    body = isLocal
        ? (strings.permanentlyDeleteLocalThisCannot(kind, target.name))
        : (strings.permanentlyDeleteThisCannotBe(kind, target.name));
  } else {
    final dirNote = dirCount > 0 ? (strings.includingFolderS(dirCount)) : '';
    body = strings.permanentlyDeleteSelectedItemsThis(entries.length, dirNote);
  }

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) {
      final scheme = Theme.of(ctx).colorScheme;
      return AlertDialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusXl),
        ),
        icon: Icon(Icons.warning_amber_rounded, color: scheme.error, size: 32),
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(strings.cancel),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: scheme.error,
              foregroundColor: scheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            icon: const Icon(Icons.delete_outline_rounded, size: 18),
            label: Text(strings.delete),
          ),
        ],
      );
    },
  );
  return confirmed == true;
}

/// Fail-closed fallback confirmation displayed when Desktop OS Trash / Recycle
/// Bin is unavailable for the target volume (e.g. removable FAT32 or mount
/// without Trash support). Never silently permanently deletes.
Future<bool> confirmPermanentDeleteAfterTrashUnavailable({
  required BuildContext context,
  required AppLocalizations strings,
  required int count,
}) async {
  if (count <= 0) return false;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) {
      final scheme = Theme.of(ctx).colorScheme;
      return AlertDialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusXl),
        ),
        icon: Icon(Icons.warning_amber_rounded, color: scheme.error, size: 32),
        title: Text(strings.trashUnavailableTitle),
        content: Text(strings.trashUnavailableBody(count)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(strings.cancel),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: scheme.error,
              foregroundColor: scheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            icon: const Icon(Icons.delete_forever_rounded, size: 18),
            label: Text(strings.deletePermanently),
          ),
        ],
      );
    },
  );
  return confirmed == true;
}
