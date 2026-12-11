import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/offline_download_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';

/// Opens the OpenList Cloud Offline Download submission dialog.
///
/// Automatically inspects the OS clipboard for `http(s)://`, `magnet:?`, or
/// `ed2k://` links so users can submit remote downloads in two taps.
Future<void> showOfflineDownloadDialog({
  required BuildContext context,
  required WidgetRef ref,
  required String targetPath,
  String? serverId,
}) {
  return showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.42),
    builder: (_) =>
        _OfflineDownloadDialog(targetPath: targetPath, serverId: serverId),
  );
}

class _OfflineDownloadDialog extends ConsumerStatefulWidget {
  const _OfflineDownloadDialog({required this.targetPath, this.serverId});

  final String targetPath;
  final String? serverId;

  @override
  ConsumerState<_OfflineDownloadDialog> createState() =>
      _OfflineDownloadDialogState();
}

class _OfflineDownloadDialogState
    extends ConsumerState<_OfflineDownloadDialog> {
  final TextEditingController _urlsController = TextEditingController();
  late final TextEditingController _pathController;
  String? _selectedTool;
  String _deletePolicy = 'delete_on_upload_succeed';
  bool _submitting = false;
  String? _error;

  static final RegExp _supportedLinkPattern = RegExp(
    r'^(https?://|magnet:\?|ed2k://|ftp://)',
    caseSensitive: false,
  );

  @override
  void initState() {
    super.initState();
    _pathController = TextEditingController(text: widget.targetPath);
    _prefillFromClipboard();
  }

  Future<void> _prefillFromClipboard() async {
    try {
      final clip = await Clipboard.getData(Clipboard.kTextPlain);
      final text = clip?.text?.trim();
      if (text == null || text.isEmpty || !mounted) return;
      final matched = text
          .split(RegExp(r'[\r\n]+'))
          .map((l) => l.trim())
          .where((l) => _supportedLinkPattern.hasMatch(l))
          .toList(growable: false);
      if (matched.isNotEmpty && _urlsController.text.isEmpty) {
        _urlsController.text = matched.join('\n');
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _urlsController.dispose();
    _pathController.dispose();
    super.dispose();
  }

  Future<void> _submit(List<String> tools) async {
    final strings = ref.read(appStringsProvider);
    final urls = _urlsController.text
        .split(RegExp(r'[\r\n]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList(growable: false);
    if (urls.isEmpty) {
      setState(() {
        _error = strings.l10n.enterAtLeastOneDownload;
      });
      return;
    }
    final tool = _selectedTool ?? (tools.isNotEmpty ? tools.first : '');
    if (tool.isEmpty) {
      setState(() {
        _error = strings.l10n.noOfflineDownloadToolsAre;
      });
      return;
    }

    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final dst = _pathController.text.trim().isEmpty
          ? '/'
          : _pathController.text.trim();
      final created = await ref
          .read(offlineTasksProvider.notifier)
          .submit(
            path: dst,
            urls: urls,
            tool: tool,
            deletePolicy: _deletePolicy,
            serverId: widget.serverId,
          );
      if (!mounted) return;
      ref.read(transfersPanelTabProvider.notifier).select(1);
      ref.read(transferDrawerProvider.notifier).setOpen(true);
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.l10n.submittedCloudOfflineTaskS(created.length, tool),
          ),
        ),
      );
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = formatCoreError(err, strings);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appStringsProvider);
    final tools = widget.serverId != null
        ? (ref.watch(offlineDownloadToolsProvider(widget.serverId!)).value ??
              const <String>[])
        : ref.watch(effectiveOfflineToolsProvider);
    final activeTool = (_selectedTool != null && tools.contains(_selectedTool))
        ? _selectedTool!
        : (tools.isNotEmpty ? tools.first : '');

    return OrbisFrostedDialog(
      maxWidth: 488,
      maxHeight: 540,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  Icons.cloud_download_outlined,
                  size: 18,
                  color: scheme.primary,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  strings.l10n.addCloudOfflineDownload2,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                tooltip: strings.l10n.close,
                visualDensity: VisualDensity.compact,
                onPressed: _submitting
                    ? null
                    : () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: _urlsController,
                    minLines: 3,
                    maxLines: 6,
                    autofocus: true,
                    decoration: InputDecoration(
                      labelText: strings.l10n.downloadUrlsOnePerLine,
                      alignLabelWithHint: true,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _pathController,
                    decoration: InputDecoration(
                      labelText: strings.l10n.targetCloudDirectory,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              strings.l10n.tool,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 5),
                            OrbisFrostedDropdown<String>(
                              expand: true,
                              value: activeTool,
                              labelOverride: activeTool.isEmpty
                                  ? (strings.l10n.none)
                                  : activeTool,
                              items: [
                                for (final t in tools)
                                  OrbisDropdownItem<String>(
                                    value: t,
                                    label: t,
                                    icon: Icons.build_outlined,
                                  ),
                              ],
                              onChanged: (v) =>
                                  setState(() => _selectedTool = v),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              strings.l10n.deletePolicy,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 5),
                            OrbisFrostedDropdown<String>(
                              expand: true,
                              value: _deletePolicy,
                              items: [
                                OrbisDropdownItem<String>(
                                  value: 'delete_on_upload_succeed',
                                  label: strings.l10n.deleteOnSucceed,
                                ),
                                OrbisDropdownItem<String>(
                                  value: 'delete_on_upload_failed',
                                  label: strings.l10n.deleteOnFail,
                                ),
                                OrbisDropdownItem<String>(
                                  value: 'delete_never',
                                  label: strings.l10n.neverDelete,
                                ),
                                OrbisDropdownItem<String>(
                                  value: 'delete_always',
                                  label: strings.l10n.alwaysDelete,
                                ),
                              ],
                              onChanged: (v) =>
                                  setState(() => _deletePolicy = v),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      _error!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: _submitting
                    ? null
                    : () => Navigator.of(context).pop(),
                child: Text(strings.cancel),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: _submitting || tools.isEmpty
                    ? null
                    : () => _submit(tools),
                icon: _submitting
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.cloud_download_rounded, size: 16),
                label: Text(strings.l10n.submitTask),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
