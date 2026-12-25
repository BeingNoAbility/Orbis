import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/l10n/app_localizations.dart';

/// Modal dialog to edit advanced custom `mpv` options with live unsafe-key guard.
Future<void> editCustomMpvOptionsDialog(
  BuildContext context,
  WidgetRef ref,
  AppLocalizations strings,
  String initialValue,
) async {
  final saved = await showDialog<String>(
    context: context,
    builder: (_) =>
        _CustomMpvOptionsDialog(strings: strings, initialValue: initialValue),
  );
  if (!context.mounted || saved == null) return;
  ref.read(appSettingsProvider.notifier).setCustomMpvOptions(saved);
}

class _CustomMpvOptionsDialog extends StatefulWidget {
  const _CustomMpvOptionsDialog({
    required this.strings,
    required this.initialValue,
  });

  final AppLocalizations strings;
  final String initialValue;

  @override
  State<_CustomMpvOptionsDialog> createState() =>
      _CustomMpvOptionsDialogState();
}

class _CustomMpvOptionsDialogState extends State<_CustomMpvOptionsDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialValue,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final parsed = PlayerEngineConfig.sanitizeCustomMpvOptions(
      _controller.text,
    );
    return AlertDialog(
      title: Text(widget.strings.customMpvTitle),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.strings.customMpvSubtitle,
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _controller,
              maxLines: 5,
              decoration: const InputDecoration(
                hintText: 'sharpen=0.3\ndeband-iterations=2',
              ),
              onChanged: (_) => setState(() {}),
            ),
            if (parsed.blockedKeys.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                '${widget.strings.customMpvBlockedNotice}${parsed.blockedKeys.join(', ')}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(widget.strings.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
          child: Text(widget.strings.save),
        ),
      ],
    );
  }
}
