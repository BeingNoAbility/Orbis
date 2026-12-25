import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/scannable_qr_code.dart';
import 'package:orbis/features/servers/config_sync_service.dart';
import 'package:orbis/features/servers/config_sync_tv_view.dart';
import 'package:orbis/l10n/app_localizations.dart';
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
  int _exportSeq = 0;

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
    final seq = ++_exportSeq;
    final includePasswords = _includePasswords;
    final includeSettings = _includeSettings;
    setState(() {
      _buildingExport = true;
      if (!includePasswords) {
        // Clear any previously rendered plaintext bundle immediately when the
        // password switch is turned off so secrets cannot linger or be copied.
        _exportJson = '';
        _exportBytes = 0;
      }
    });
    try {
      final servers =
          ref.read(serverListProvider).value ?? const <ServerConfig>[];
      final secretStore = ref.read(secretStoreProvider);
      final settings = ref.read(appSettingsProvider);
      final payload = await ConfigSyncService.exportBundle(
        servers: servers,
        secretStore: secretStore,
        settings: settings,
        includePasswords: includePasswords,
        includeSettings: includeSettings,
      );
      if (!mounted || seq != _exportSeq) return;
      setState(() {
        _exportJson = payload;
        _exportBytes = utf8.encode(payload).length;
        _buildingExport = false;
      });
    } on Object catch (error) {
      if (!mounted || seq != _exportSeq) return;
      final l10n = ref.read(appLocalizationsProvider);
      setState(() {
        _exportJson = '';
        _exportBytes = 0;
        _buildingExport = false;
        _exportNotice = formatCoreError(error, l10n);
      });
    }
  }

  Future<void> _copyExport() async {
    await Clipboard.setData(ClipboardData(text: _exportJson));
    if (!mounted) return;
    final l10n = ref.read(appLocalizationsProvider);
    setState(() {
      _exportNotice = l10n.copiedJsonBundleToClipboard;
    });
  }

  Future<void> _saveExportFile() async {
    final l10n = ref.read(appLocalizationsProvider);
    final path = await NativeFileBridge.pickSaveFilePath(
      suggestedName: 'orbis-config-sync.json',
      title: l10n.exportOrbisConfiguration,
    );
    if (path == null || !mounted) return;
    try {
      await File(path).writeAsString(_exportJson, flush: true);
      if (!mounted) return;
      setState(() {
        _exportNotice = l10n.savedTo(path);
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _exportNotice = l10n.saveFailed(formatCoreError(error, l10n));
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
    final l10n = ref.read(appLocalizationsProvider);
    final path = await NativeFileBridge.pickOpenFilePath(
      title: l10n.selectOrbisSyncConfigJson,
    );
    if (path == null || !mounted) return;
    try {
      final raw = await File(path).readAsString();
      if (!mounted) return;
      _importController.text = raw;
      setState(() {
        _importFeedback = l10n.loadedFileClickImportBelow;
        _importIsError = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _importFeedback = l10n.failedToReadFile(formatCoreError(error, l10n));
        _importIsError = true;
      });
    }
  }

  Future<void> _runImport() async {
    if (_importing) return;
    final l10n = ref.read(appLocalizationsProvider);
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
        l10n.added(result.added),
        l10n.updated(result.updated),
        if (result.skipped > 0) l10n.skipped(result.skipped),
      ];
      setState(() {
        _importing = false;
        _importIsError = false;
        final summary = parts.join(l10n.msgText);
        _importFeedback = result.settingsApplied
            ? l10n.importedPreferencesApplied(summary)
            : l10n.imported(summary);
      });
      unawaited(_rebuildExport());
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _importing = false;
        _importIsError = true;
        _importFeedback = l10n.importFailedInvalidBundle(
          formatCoreError(error, l10n),
        );
      });
    }
  }

  void _setIncludePasswords(bool value) {
    setState(() {
      _includePasswords = value;
      _exportNotice = null;
    });
    unawaited(_rebuildExport());
  }

  void _setIncludeSettings(bool value) {
    setState(() {
      _includeSettings = value;
      _exportNotice = null;
    });
    unawaited(_rebuildExport());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = ref.watch(appLocalizationsProvider);
    final isTv =
        const bool.fromEnvironment('ORBIS_FORCE_TV') ||
        ref.watch(nativeAndroidTvProvider);
    final scheme = Theme.of(context).colorScheme;

    if (isTv) {
      return ConfigSyncTvView(
        l10n: l10n,
        tabIndex: _tabIndex,
        includePasswords: _includePasswords,
        includeSettings: _includeSettings,
        exportJson: _exportJson,
        exportBytes: _exportBytes,
        buildingExport: _buildingExport,
        exportNotice: _exportNotice,
        importController: _importController,
        applySettings: _applySettings,
        importing: _importing,
        importFeedback: _importFeedback,
        importIsError: _importIsError,
        onTabChanged: (idx) => setState(() => _tabIndex = idx),
        onToggleIncludePasswords: () =>
            _setIncludePasswords(!_includePasswords),
        onToggleIncludeSettings: () => _setIncludeSettings(!_includeSettings),
        onCopyExport: () => unawaited(_copyExport()),
        onToggleApplySettings: () =>
            setState(() => _applySettings = !_applySettings),
        onPasteClipboard: () => unawaited(_pasteClipboard()),
        onRunImport: () => unawaited(_runImport()),
        onClose: () => Navigator.of(context).pop(),
      );
    }

    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.sync_alt_rounded, color: scheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              l10n.crossDeviceConfigSync,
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
                    label: Text(l10n.l10nExport),
                  ),
                  ButtonSegment<int>(
                    value: 1,
                    icon: const Icon(Icons.download_rounded, size: 18),
                    label: Text(l10n.l10nImport),
                  ),
                ],
                selected: <int>{_tabIndex},
                onSelectionChanged: (sel) =>
                    setState(() => _tabIndex = sel.first),
              ),
              const SizedBox(height: 16),
              if (_tabIndex == 0)
                _buildExportTab(context, l10n, scheme)
              else
                _buildImportTab(context, l10n, scheme),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.close),
        ),
      ],
    );
  }

  Widget _buildExportPasswordWarning(
    BuildContext context,
    AppLocalizations l10n,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final warningAccent = isDark
        ? OrbisPalettes.warningDark
        : OrbisPalettes.warningLight;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: warningAccent.withValues(alpha: isDark ? 0.14 : 0.10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: warningAccent.withValues(alpha: 0.55)),
      ),
      child: Row(
        children: [
          Icon(Icons.warning_amber_rounded, color: warningAccent, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              l10n.exportBundleCurrentlyContainsPlaintext,
              style: const TextStyle(fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildExportPayloadPreview(ColorScheme scheme, bool canQr) {
    if (_buildingExport) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 28),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (canQr) {
      return Center(
        child: Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: ScannableQrCode(data: _exportJson, size: 176),
        ),
      );
    }
    return Container(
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
    );
  }

  Widget _buildExportTab(
    BuildContext context,
    AppLocalizations l10n,
    ColorScheme scheme,
  ) {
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
            l10n.includeSitePasswordsOffBy,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
          ),
          subtitle: Text(
            l10n.enableOnlyBetweenYourOwn,
            style: const TextStyle(fontSize: 12),
          ),
          value: _includePasswords,
          onChanged: _setIncludePasswords,
        ),
        if (_includePasswords) _buildExportPasswordWarning(context, l10n),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(
            l10n.includeAppearancePlaybackSettings,
            style: const TextStyle(fontSize: 13),
          ),
          value: _includeSettings,
          onChanged: _setIncludeSettings,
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
                canQr
                    ? l10n.payloadSizeBytesQrScan(_exportBytes)
                    : l10n.payloadSizeBytesOverLimit(_exportBytes),
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _buildExportPayloadPreview(scheme, canQr),
        const SizedBox(height: 14),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              onPressed: _buildingExport || _exportJson.isEmpty
                  ? null
                  : () => unawaited(_copyExport()),
              icon: const Icon(Icons.copy_rounded, size: 16),
              label: Text(l10n.copyJson),
            ),
            if (_isDesktopFilePickerSupported)
              OutlinedButton.icon(
                onPressed: _buildingExport || _exportJson.isEmpty
                    ? null
                    : () => unawaited(_saveExportFile()),
                icon: const Icon(Icons.save_alt_rounded, size: 16),
                label: Text(l10n.saveJsonFile),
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

  Widget _buildImportTab(
    BuildContext context,
    AppLocalizations l10n,
    ColorScheme scheme,
  ) {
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
            labelText: l10n.pasteOrbisSyncV1Json,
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
            l10n.applyAppearancePlaybackSettings,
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
              label: Text(l10n.pasteClipboard),
            ),
            if (_isDesktopFilePickerSupported)
              OutlinedButton.icon(
                onPressed: () => unawaited(_loadImportFile()),
                icon: const Icon(Icons.folder_open_rounded, size: 16),
                label: Text(l10n.loadJsonFile),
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
              label: Text(l10n.parseImport),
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
