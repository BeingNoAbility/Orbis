import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/offline_download_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';

/// Opens the OpenList Cloud Offline Download submission dialog.
///
/// Automatically inspects the OS clipboard for `http(s)://`, `magnet:?`, or
/// `ed2k://` links so users can submit remote downloads in two taps.
Future<void> showOfflineDownloadDialog({
  required BuildContext context,
  required WidgetRef ref,
  required String targetPath,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _OfflineDownloadDialog(targetPath: targetPath),
  );
}

class _OfflineDownloadDialog extends ConsumerStatefulWidget {
  const _OfflineDownloadDialog({required this.targetPath});

  final String targetPath;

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
        _error = strings.isZh
            ? '请输入至少一条下载链接（每行一条）。'
            : 'Enter at least one download URL (one per line).';
      });
      return;
    }
    final tool = _selectedTool ?? (tools.isNotEmpty ? tools.first : '');
    if (tool.isEmpty) {
      setState(() {
        _error = strings.isZh
            ? '当前 OpenList 服务端未启用可用的离线下载工具。'
            : 'No offline download tools are enabled on this OpenList server.';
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
          );
      if (!mounted) return;
      ref.read(transfersPanelTabProvider.notifier).select(1);
      ref.read(transferDrawerProvider.notifier).setOpen(true);
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.isZh
                ? '已提交 ${created.length} 个云端离线下载任务（工具：$tool）'
                : 'Submitted ${created.length} cloud offline task(s) via $tool',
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
    final tools = ref.watch(activeOfflineToolsProvider);
    final activeTool = (_selectedTool != null && tools.contains(_selectedTool))
        ? _selectedTool
        : (tools.isNotEmpty ? tools.first : null);

    return AlertDialog(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusXl),
      ),
      title: Row(
        children: [
          Icon(Icons.cloud_download_outlined, color: scheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              strings.isZh
                  ? '添加 OpenList 云端离线下载'
                  : 'Add Cloud Offline Download',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 420,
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
                  labelText: strings.isZh
                      ? '下载链接（每行一条，支持 HTTP / Magnet / ED2K）'
                      : 'Download URLs (one per line: HTTP / Magnet / ED2K)',
                  alignLabelWithHint: true,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _pathController,
                decoration: InputDecoration(
                  labelText: strings.isZh ? '云端保存目录' : 'Target Cloud Directory',
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: activeTool,
                      decoration: InputDecoration(
                        labelText: strings.isZh ? '下载工具' : 'Tool',
                      ),
                      items: [
                        for (final t in tools)
                          DropdownMenuItem<String>(value: t, child: Text(t)),
                      ],
                      onChanged: (v) => setState(() => _selectedTool = v),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _deletePolicy,
                      decoration: InputDecoration(
                        labelText: strings.isZh ? '缓存清理策略' : 'Delete Policy',
                      ),
                      items: [
                        DropdownMenuItem(
                          value: 'delete_on_upload_succeed',
                          child: Text(
                            strings.isZh ? '上传成功后删除' : 'Delete on succeed',
                          ),
                        ),
                        DropdownMenuItem(
                          value: 'delete_on_upload_failed',
                          child: Text(
                            strings.isZh ? '上传失败时删除' : 'Delete on fail',
                          ),
                        ),
                        DropdownMenuItem(
                          value: 'delete_never',
                          child: Text(strings.isZh ? '永不删除' : 'Never delete'),
                        ),
                        DropdownMenuItem(
                          value: 'delete_always',
                          child: Text(strings.isZh ? '总是删除' : 'Always delete'),
                        ),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _deletePolicy = v);
                      },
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
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: Text(strings.cancel),
        ),
        FilledButton.icon(
          onPressed: _submitting || tools.isEmpty ? null : () => _submit(tools),
          icon: _submitting
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.cloud_download_rounded, size: 16),
          label: Text(strings.isZh ? '提交离线任务' : 'Submit Task'),
        ),
      ],
    );
  }
}
