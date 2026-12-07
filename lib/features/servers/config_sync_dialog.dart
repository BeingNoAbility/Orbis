import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/scannable_qr_code.dart';
import 'package:orbis/features/servers/config_sync_service.dart';
import 'package:orbis/src/rust/models.dart';

/// Opens the cross-device site & preference sync modal dialog (Export / Import).
Future<void> showConfigSyncDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (_) => const ConfigSyncDialog(),
  );
}

/// Dual-tab configuration synchronization dialog (`orbis_sync_v1`):
/// - Export tab: password opt-in switch (OFF by default), live byte counter,
///   real ISO 18004 [ScannableQrCode] when `<= 1,800` bytes, Copy JSON, Save file.
/// - Import tab: JSON input box, Paste from Clipboard, Load `.json` file,
///   deduplicated Keychain import with localized result banner.
class ConfigSyncDialog extends ConsumerStatefulWidget {
  /// Creates the sync dialog.
  const ConfigSyncDialog({super.key});

  @override
  ConsumerState<ConfigSyncDialog> createState() => _ConfigSyncDialogState();
}

class _ConfigSyncDialogState extends ConsumerState<ConfigSyncDialog> {
  int _tabIndex = 0;

  // Export state
  bool _includePasswords = false;
  bool _includeSettings = true;
  String _exportJson = '';
  int _exportBytes = 0;
  bool _buildingExport = true;
  String? _exportNotice;

  // Import state
  final TextEditingController _importController = TextEditingController();
  bool _applySettings = true;
  bool _importing = false;
  String? _importFeedback;
  bool _importIsError = false;

  bool get _isDesktopFilePickerSupported =>
      !kIsWeb && (Platform.isLinux || Platform.isMacOS || Platform.isWindows);

  @override
  void initState() {
    super.initState();
    unawaited(_rebuildExport());
  }

  @override
  void dispose() {
    _importController.dispose();
    super.dispose();
  }

  Future<void> _rebuildExport() async {
    setState(() => _buildingExport = true);
    final servers =
        ref.read(serverListProvider).value ?? const <ServerConfig>[];
    final secretStore = ref.read(secretStoreProvider);
    final settings = ref.read(appSettingsProvider);
    final payload = await ConfigSyncService.exportBundle(
      servers: servers,
      secretStore: secretStore,
      settings: settings,
      includePasswords: _includePasswords,
      includeSettings: _includeSettings,
    );
    if (!mounted) return;
    setState(() {
      _exportJson = payload;
      _exportBytes = utf8.encode(payload).length;
      _buildingExport = false;
    });
  }

  Future<void> _copyExport() async {
    await Clipboard.setData(ClipboardData(text: _exportJson));
    if (!mounted) return;
    final zh = ref.read(appStringsProvider).isZh;
    setState(() {
      _exportNotice = zh ? '已复制到剪贴板' : 'Copied JSON bundle to clipboard';
    });
  }

  Future<void> _saveExportFile() async {
    final zh = ref.read(appStringsProvider).isZh;
    final path = await NativeFileBridge.pickSaveFilePath(
      suggestedName: 'orbis-config-sync.json',
      title: zh ? '导出 Orbis 配置文件' : 'Export Orbis Configuration',
    );
    if (path == null || !mounted) return;
    try {
      await File(path).writeAsString(_exportJson, flush: true);
      if (!mounted) return;
      setState(() {
        _exportNotice = zh ? '已导出至 $path' : 'Saved to $path';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _exportNotice = zh ? '保存失败：$error' : 'Save failed: $error';
      });
    }
  }

  Future<void> _pasteClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text != null && text.isNotEmpty && mounted) {
      _importController.text = text;
      setState(() {
        _importFeedback = null;
        _importIsError = false;
      });
    }
  }

  Future<void> _loadImportFile() async {
    final zh = ref.read(appStringsProvider).isZh;
    final path = await NativeFileBridge.pickOpenFilePath(
      title: zh
          ? '选择 Orbis 同步配置文件 (.json)'
          : 'Select Orbis Sync Config (.json)',
    );
    if (path == null || !mounted) return;
    try {
      final raw = await File(path).readAsString();
      if (!mounted) return;
      _importController.text = raw;
      setState(() {
        _importFeedback = zh
            ? '已载入文件，请点击下方「解析并导入」'
            : 'Loaded file — click Import below';
        _importIsError = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _importFeedback = zh ? '读取文件失败：$error' : 'Failed to read file: $error';
        _importIsError = true;
      });
    }
  }

  Future<void> _runImport() async {
    if (_importing) return;
    final zh = ref.read(appStringsProvider).isZh;
    setState(() {
      _importing = true;
      _importFeedback = null;
      _importIsError = false;
    });
    try {
      final existing =
          ref.read(serverListProvider).value ?? const <ServerConfig>[];
      final result = await ConfigSyncService.importBundle(
        _importController.text,
        existingServers: existing,
        secretStore: ref.read(secretStoreProvider),
        serverListNotifier: ref.read(serverListProvider.notifier),
        settingsNotifier: ref.read(appSettingsProvider.notifier),
        applySettings: _applySettings,
      );
      if (!mounted) return;
      final parts = <String>[
        zh ? '新增 ${result.added} 个' : '${result.added} added',
        zh ? '更新 ${result.updated} 个' : '${result.updated} updated',
        if (result.skipped > 0)
          zh ? '跳过 ${result.skipped} 个无效项' : '${result.skipped} skipped',
      ];
      setState(() {
        _importing = false;
        _importIsError = false;
        _importFeedback = zh
            ? '导入成功：${parts.join('，')}${result.settingsApplied ? '，已同步外观与播放偏好' : ''}'
            : 'Imported: ${parts.join(', ')}${result.settingsApplied ? ' · preferences applied' : ''}';
      });
      unawaited(_rebuildExport());
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _importing = false;
        _importIsError = true;
        _importFeedback = zh
            ? '导入失败：配置格式无效（$error）'
            : 'Import failed: invalid bundle ($error)';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    final zh = strings.isZh;
    final scheme = Theme.of(context).colorScheme;

    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.sync_alt_rounded, color: scheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              zh ? '跨设备配置同步' : 'Cross-Device Config Sync',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SegmentedButton<int>(
                segments: <ButtonSegment<int>>[
                  ButtonSegment<int>(
                    value: 0,
                    icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                    label: Text(zh ? '导出配置' : 'Export'),
                  ),
                  ButtonSegment<int>(
                    value: 1,
                    icon: const Icon(Icons.download_rounded, size: 18),
                    label: Text(zh ? '导入配置' : 'Import'),
                  ),
                ],
                selected: <int>{_tabIndex},
                onSelectionChanged: (sel) =>
                    setState(() => _tabIndex = sel.first),
              ),
              const SizedBox(height: 16),
              if (_tabIndex == 0)
                _buildExportTab(context, zh, scheme)
              else
                _buildImportTab(context, zh, scheme),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(zh ? '关闭' : 'Close'),
        ),
      ],
    );
  }

  Widget _buildExportTab(BuildContext context, bool zh, ColorScheme scheme) {
    final canQr =
        !_buildingExport &&
        _exportJson.isNotEmpty &&
        _exportBytes <= kOrbisSyncQrMaxBytes;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(
            zh ? '包含站点密码（默认关闭）' : 'Include site passwords (OFF by default)',
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
          ),
          subtitle: Text(
            zh ? '仅在自己完全信任的设备之间导出时开启，切勿截图分享给他人' : 'Enable only between your own trusted devices; never share screenshots',
            style: const TextStyle(fontSize: 12),
          ),
          value: _includePasswords,
          onChanged: (v) {
            setState(() {
              _includePasswords = v;
              _exportNotice = null;
            });
            unawaited(_rebuildExport());
          },
        ),
        if (_includePasswords)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.amber.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.amber.withValues(alpha: 0.45)),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.warning_amber_rounded,
                  color: Colors.amber,
                  size: 18,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    zh ? '当前导出内容包含明文站点凭据，请用后及时清空剪贴板。' : 'Export bundle currently contains plaintext site passwords.',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(
            zh ? '同时导出外观与播放偏好' : 'Include appearance & playback settings',
            style: const TextStyle(fontSize: 13),
          ),
          value: _includeSettings,
          onChanged: (v) {
            setState(() {
              _includeSettings = v;
              _exportNotice = null;
            });
            unawaited(_rebuildExport());
          },
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Icon(
              canQr ? Icons.qr_code_rounded : Icons.data_object_rounded,
              size: 16,
              color: scheme.primary,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                zh
                    ? '配置体积：$_exportBytes 字节 · ${canQr ? '可扫码快速导入' : '超出 1,800 字节，请复制或保存 JSON'}'
                    : 'Payload size: $_exportBytes bytes · ${canQr ? 'QR scan ready' : 'Over 1,800 B — use Copy or Save JSON'}',
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_buildingExport)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (canQr)
          Center(
            child: Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: ScannableQrCode(data: _exportJson, size: 176),
            ),
          )
        else
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            ),
            child: SelectableText(
              _exportJson,
              maxLines: 6,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
            ),
          ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              onPressed: _buildingExport
                  ? null
                  : () => unawaited(_copyExport()),
              icon: const Icon(Icons.copy_rounded, size: 16),
              label: Text(zh ? '复制 JSON' : 'Copy JSON'),
            ),
            if (_isDesktopFilePickerSupported)
              OutlinedButton.icon(
                onPressed: _buildingExport
                    ? null
                    : () => unawaited(_saveExportFile()),
                icon: const Icon(Icons.save_alt_rounded, size: 16),
                label: Text(zh ? '导出到文件' : 'Save .json File'),
              ),
          ],
        ),
        if (_exportNotice != null) ...[
          const SizedBox(height: 10),
          Text(
            _exportNotice!,
            style: TextStyle(color: scheme.primary, fontSize: 12),
          ),
        ],
      ],
    );
  }

  Widget _buildImportTab(BuildContext context, bool zh, ColorScheme scheme) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _importController,
          minLines: 4,
          maxLines: 7,
          style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          decoration: InputDecoration(
            labelText: zh
                ? '粘贴 orbis_sync_v1 JSON 配置'
                : 'Paste orbis_sync_v1 JSON',
            hintText: '{"format":"orbis_sync_v1","version":1,"servers":[...]}',
            border: const OutlineInputBorder(),
            alignLabelWithHint: true,
          ),
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(
            zh ? '同时应用外观与播放偏好' : 'Apply appearance & playback settings',
            style: const TextStyle(fontSize: 13),
          ),
          value: _applySettings,
          onChanged: (v) => setState(() => _applySettings = v),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: () => unawaited(_pasteClipboard()),
              icon: const Icon(Icons.content_paste_rounded, size: 16),
              label: Text(zh ? '从剪贴板粘贴' : 'Paste Clipboard'),
            ),
            if (_isDesktopFilePickerSupported)
              OutlinedButton.icon(
                onPressed: () => unawaited(_loadImportFile()),
                icon: const Icon(Icons.folder_open_rounded, size: 16),
                label: Text(zh ? '载入 .json 文件' : 'Load .json File'),
              ),
            FilledButton.icon(
              onPressed: _importing ? null : () => unawaited(_runImport()),
              icon: _importing
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.check_circle_outline_rounded, size: 16),
              label: Text(zh ? '解析并导入' : 'Parse & Import'),
            ),
          ],
        ),
        if (_importFeedback != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: (_importIsError ? scheme.error : scheme.primary)
                  .withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              _importFeedback!,
              style: TextStyle(
                color: _importIsError ? scheme.error : scheme.primary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ],
    );
  }
}
