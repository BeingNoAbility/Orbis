import 'dart:async';

import 'package:orbis/core/l10n/app_strings.dart';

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
import 'package:orbis/core/tv/tv_focus_kit.dart';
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
  int _exportSeq = 0;

  // Import state
  final TextEditingController _importController = TextEditingController();
  bool _applySettings = true;
  bool _importing = false;
  String? _importFeedback;
  bool _importIsError = false;

  // 10-foot Android TV focus nodes + two-stage edit exit guard
  final FocusNode _tvTabExportNode = FocusNode(debugLabel: 'tv-sync-tab-exp');
  final FocusNode _tvTabImportNode = FocusNode(debugLabel: 'tv-sync-tab-imp');
  final FocusNode _tvIncPassNode = FocusNode(debugLabel: 'tv-sync-inc-pass');
  final FocusNode _tvIncSetNode = FocusNode(debugLabel: 'tv-sync-inc-set');
  final FocusNode _tvCopyNode = FocusNode(debugLabel: 'tv-sync-copy');
  final FocusNode _tvImportFieldNode = FocusNode(
    debugLabel: 'tv-sync-imp-field',
  );
  final FocusNode _tvApplySetNode = FocusNode(debugLabel: 'tv-sync-apply-set');
  final FocusNode _tvPasteNode = FocusNode(debugLabel: 'tv-sync-paste');
  final FocusNode _tvRunImportNode = FocusNode(debugLabel: 'tv-sync-run');
  final FocusNode _tvCloseNode = FocusNode(debugLabel: 'tv-sync-close');
  final ValueNotifier<int> _exitEditSignal = ValueNotifier<int>(0);
  bool _tvEditing = false;
  DateTime? _lastEditExitAt;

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
    _tvTabExportNode.dispose();
    _tvTabImportNode.dispose();
    _tvIncPassNode.dispose();
    _tvIncSetNode.dispose();
    _tvCopyNode.dispose();
    _tvImportFieldNode.dispose();
    _tvApplySetNode.dispose();
    _tvPasteNode.dispose();
    _tvRunImportNode.dispose();
    _tvCloseNode.dispose();
    _exitEditSignal.dispose();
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
    } catch (error) {
      if (!mounted || seq != _exportSeq) return;
      setState(() {
        _exportJson = '';
        _exportBytes = 0;
        _buildingExport = false;
        _exportNotice = error.toString();
      });
    }
  }

  Future<void> _copyExport() async {
    await Clipboard.setData(ClipboardData(text: _exportJson));
    if (!mounted) return;
    final zh = ref.read(appStringsProvider).isZh;
    setState(() {
      _exportNotice = AppStrings.l10nFor(zh).copiedJsonBundleToClipboard;
    });
  }

  Future<void> _saveExportFile() async {
    final zh = ref.read(appStringsProvider).isZh;
    final path = await NativeFileBridge.pickSaveFilePath(
      suggestedName: 'orbis-config-sync.json',
      title: AppStrings.l10nFor(zh).exportOrbisConfiguration,
    );
    if (path == null || !mounted) return;
    try {
      await File(path).writeAsString(_exportJson, flush: true);
      if (!mounted) return;
      setState(() {
        _exportNotice = AppStrings.l10nFor(zh).savedTo(path);
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _exportNotice = AppStrings.l10nFor(zh).saveFailed(error);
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
      title: AppStrings.l10nFor(zh).selectOrbisSyncConfigJson,
    );
    if (path == null || !mounted) return;
    try {
      final raw = await File(path).readAsString();
      if (!mounted) return;
      _importController.text = raw;
      setState(() {
        _importFeedback = AppStrings.l10nFor(zh).loadedFileClickImportBelow;
        _importIsError = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _importFeedback = AppStrings.l10nFor(zh).failedToReadFile(error);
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
        AppStrings.l10nFor(zh).added(result.added),
        AppStrings.l10nFor(zh).updated(result.updated),
        if (result.skipped > 0) AppStrings.l10nFor(zh).skipped(result.skipped),
      ];
      setState(() {
        _importing = false;
        _importIsError = false;
        final summary = parts.join(AppStrings.l10nFor(zh).msgText);
        _importFeedback = result.settingsApplied
            ? (AppStrings.l10nFor(zh).importedPreferencesApplied(summary))
            : (AppStrings.l10nFor(zh).imported(summary));
      });
      unawaited(_rebuildExport());
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _importing = false;
        _importIsError = true;
        _importFeedback = AppStrings.l10nFor(zh)
            .importFailedInvalidBundle(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    final isTv =
        const bool.fromEnvironment('ORBIS_FORCE_TV') ||
        ref.watch(nativeAndroidTvProvider);
    final zh = strings.isZh;
    final scheme = Theme.of(context).colorScheme;

    if (isTv) {
      return _buildTvDialog(context, strings, zh);
    }

    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.sync_alt_rounded, color: scheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              AppStrings.l10nFor(zh).crossDeviceConfigSync,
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
                    label: Text(AppStrings.l10nFor(zh).l10nExport),
                  ),
                  ButtonSegment<int>(
                    value: 1,
                    icon: const Icon(Icons.download_rounded, size: 18),
                    label: Text(AppStrings.l10nFor(zh).l10nImport),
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
          child: Text(AppStrings.l10nFor(zh).close),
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
            AppStrings.l10nFor(zh).includeSitePasswordsOffBy,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
          ),
          subtitle: Text(
            AppStrings.l10nFor(zh).enableOnlyBetweenYourOwn,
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
          Builder(
            builder: (context) {
              final isDark = Theme.of(context).brightness == Brightness.dark;
              final warningAccent = isDark
                  ? const Color(0xFFFBBF24)
                  : const Color(0xFFB45309);
              return Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: warningAccent.withValues(alpha: isDark ? 0.14 : 0.10),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: warningAccent.withValues(alpha: 0.55),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      color: warningAccent,
                      size: 18,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        AppStrings.l10nFor(zh)
                            .exportBundleCurrentlyContainsPlaintext,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(
            AppStrings.l10nFor(zh).includeAppearancePlaybackSettings,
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
                canQr
                    ? (AppStrings.l10nFor(zh)
                          .payloadSizeBytesQrScan(_exportBytes))
                    : (AppStrings.l10nFor(zh)
                          .payloadSizeBytesOver1(_exportBytes)),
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
              onPressed: _buildingExport || _exportJson.isEmpty
                  ? null
                  : () => unawaited(_copyExport()),
              icon: const Icon(Icons.copy_rounded, size: 16),
              label: Text(AppStrings.l10nFor(zh).copyJson),
            ),
            if (_isDesktopFilePickerSupported)
              OutlinedButton.icon(
                onPressed: _buildingExport || _exportJson.isEmpty
                    ? null
                    : () => unawaited(_saveExportFile()),
                icon: const Icon(Icons.save_alt_rounded, size: 16),
                label: Text(AppStrings.l10nFor(zh).saveJsonFile),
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
            labelText: AppStrings.l10nFor(zh).pasteOrbisSyncV1Json,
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
            AppStrings.l10nFor(zh).applyAppearancePlaybackSettings,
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
              label: Text(AppStrings.l10nFor(zh).pasteClipboard),
            ),
            if (_isDesktopFilePickerSupported)
              OutlinedButton.icon(
                onPressed: () => unawaited(_loadImportFile()),
                icon: const Icon(Icons.folder_open_rounded, size: 16),
                label: Text(AppStrings.l10nFor(zh).loadJsonFile),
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
              label: Text(AppStrings.l10nFor(zh).parseImport),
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

  Widget _buildTvDialog(BuildContext context, AppStrings strings, bool zh) {
    final l10n = AppStrings.l10nFor(zh);
    final tabNodes = <FocusNode>[_tvTabExportNode, _tvTabImportNode];
    final canQr =
        !_buildingExport &&
        _exportJson.isNotEmpty &&
        _exportBytes <= kOrbisSyncQrMaxBytes;
    final exportActions = <FocusNode>[
      if (!_buildingExport && _exportJson.isNotEmpty) _tvCopyNode,
      _tvCloseNode,
    ];
    final importActions = <FocusNode>[
      _tvPasteNode,
      if (!_importing) _tvRunImportNode,
      _tvCloseNode,
    ];

    Widget buildTvToggleRow({
      required FocusNode focusNode,
      required String title,
      String? subtitle,
      required bool value,
      required VoidCallback onToggle,
      required VoidCallback onMoveUp,
      required VoidCallback onMoveDown,
    }) {
      return TvFocusableSurface(
        focusNode: focusNode,
        toggled: value,
        borderRadius: 14,
        borderWidth: 2.2,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        backgroundColor: const Color(0xFF0B1220),
        focusedBackgroundColor: const Color(0xFF1A2B49),
        borderColor: Colors.white.withValues(alpha: 0.14),
        focusedBorderColor: Colors.white,
        clampLeft: true,
        clampRight: true,
        onMoveUp: onMoveUp,
        onMoveDown: onMoveDown,
        onPressed: onToggle,
        builder: (context, focused) => Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: focused
                            ? Colors.white70
                            : const Color(0xFF94A3B8),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 10),
            Icon(
              value ? Icons.toggle_on_rounded : Icons.toggle_off_outlined,
              size: 34,
              color: value ? AppTheme.focusRing : Colors.white38,
            ),
          ],
        ),
      );
    }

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
            constraints: const BoxConstraints(maxWidth: 640, maxHeight: 510),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 18, 24, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.sync_alt_rounded,
                        color: AppTheme.focusRing,
                        size: 22,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          l10n.crossDeviceConfigSync,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 19,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TvFocusableSurface(
                          focusNode: _tvTabExportNode,
                          autofocus: true,
                          selected: _tabIndex == 0,
                          height: 42,
                          borderRadius: 12,
                          borderWidth: 2.2,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          backgroundColor: _tabIndex == 0
                              ? AppTheme.seed.withValues(alpha: 0.28)
                              : const Color(0xFF0B1220),
                          focusedBackgroundColor: AppTheme.focusRing.withValues(
                            alpha: 0.28,
                          ),
                          borderColor: _tabIndex == 0
                              ? AppTheme.focusRing.withValues(alpha: 0.6)
                              : Colors.white.withValues(alpha: 0.16),
                          focusedBorderColor: Colors.white,
                          onDirectionalKey: (e) =>
                              TvLinearFocusHelper.handleRowKey(
                                e,
                                current: _tvTabExportNode,
                                nodes: tabNodes,
                                onMoveDown: () =>
                                    TvLinearFocusHelper.focusAndReveal(
                                      _tabIndex == 0
                                          ? _tvIncPassNode
                                          : _tvImportFieldNode,
                                    ),
                                clampHorizontal: true,
                                clampUp: true,
                                clampDown: true,
                              ),
                          onPressed: () => setState(() => _tabIndex = 0),
                          builder: (_, focused) => Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.qr_code_2_rounded,
                                size: 18,
                                color: focused || _tabIndex == 0
                                    ? AppTheme.focusRing
                                    : Colors.white70,
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  l10n.l10nExport,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TvFocusableSurface(
                          focusNode: _tvTabImportNode,
                          selected: _tabIndex == 1,
                          height: 42,
                          borderRadius: 12,
                          borderWidth: 2.2,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          backgroundColor: _tabIndex == 1
                              ? AppTheme.seed.withValues(alpha: 0.28)
                              : const Color(0xFF0B1220),
                          focusedBackgroundColor: AppTheme.focusRing.withValues(
                            alpha: 0.28,
                          ),
                          borderColor: _tabIndex == 1
                              ? AppTheme.focusRing.withValues(alpha: 0.6)
                              : Colors.white.withValues(alpha: 0.16),
                          focusedBorderColor: Colors.white,
                          onDirectionalKey: (e) =>
                              TvLinearFocusHelper.handleRowKey(
                                e,
                                current: _tvTabImportNode,
                                nodes: tabNodes,
                                onMoveDown: () =>
                                    TvLinearFocusHelper.focusAndReveal(
                                      _tabIndex == 0
                                          ? _tvIncPassNode
                                          : _tvImportFieldNode,
                                    ),
                                clampHorizontal: true,
                                clampUp: true,
                                clampDown: true,
                              ),
                          onPressed: () => setState(() => _tabIndex = 1),
                          builder: (_, focused) => Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.download_rounded,
                                size: 18,
                                color: focused || _tabIndex == 1
                                    ? AppTheme.focusRing
                                    : Colors.white70,
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  l10n.l10nImport,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Flexible(
                    child: SingleChildScrollView(
                      child: _tabIndex == 0
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                if (_buildingExport)
                                  const SizedBox(
                                    width: 176,
                                    height: 176,
                                    child: Center(
                                      child: CircularProgressIndicator(),
                                    ),
                                  )
                                else if (canQr)
                                  ScannableQrCode(data: _exportJson, size: 160)
                                else
                                  Container(
                                    width: 176,
                                    height: 176,
                                    padding: const EdgeInsets.all(10),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF0B1220),
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(
                                        color: Colors.white.withValues(
                                          alpha: 0.14,
                                        ),
                                      ),
                                    ),
                                    child: Center(
                                      child: Text(
                                        l10n.payloadSizeBytesOver1(
                                          _exportBytes,
                                        ),
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(
                                          color: Colors.white70,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                  ),
                                const SizedBox(width: 16),
                                Expanded(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      buildTvToggleRow(
                                        focusNode: _tvIncPassNode,
                                        title: l10n.includeSitePasswordsOffBy,
                                        subtitle: l10n.enableOnlyBetweenYourOwn,
                                        value: _includePasswords,
                                        onToggle: () {
                                          setState(() {
                                            _includePasswords =
                                                !_includePasswords;
                                            _exportNotice = null;
                                          });
                                          unawaited(_rebuildExport());
                                        },
                                        onMoveUp: () =>
                                            TvLinearFocusHelper.focusAndReveal(
                                              _tvTabExportNode,
                                            ),
                                        onMoveDown: () =>
                                            TvLinearFocusHelper.focusAndReveal(
                                              _tvIncSetNode,
                                            ),
                                      ),
                                      const SizedBox(height: 8),
                                      buildTvToggleRow(
                                        focusNode: _tvIncSetNode,
                                        title: l10n
                                            .includeAppearancePlaybackSettings,
                                        value: _includeSettings,
                                        onToggle: () {
                                          setState(() {
                                            _includeSettings =
                                                !_includeSettings;
                                            _exportNotice = null;
                                          });
                                          unawaited(_rebuildExport());
                                        },
                                        onMoveUp: () =>
                                            TvLinearFocusHelper.focusAndReveal(
                                              _tvIncPassNode,
                                            ),
                                        onMoveDown: () =>
                                            TvLinearFocusHelper.focusAndReveal(
                                              exportActions.first,
                                            ),
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        canQr
                                            ? l10n.payloadSizeBytesQrScan(
                                                _exportBytes,
                                              )
                                            : l10n.payloadSizeBytesOver1(
                                                _exportBytes,
                                              ),
                                        style: const TextStyle(
                                          color: Color(0xFF94A3B8),
                                          fontSize: 12,
                                        ),
                                      ),
                                      if (_exportNotice != null) ...[
                                        const SizedBox(height: 6),
                                        Text(
                                          _exportNotice!,
                                          style: const TextStyle(
                                            color: AppTheme.focusRing,
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                            )
                          : Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                TvEditableField(
                                  controller: _importController,
                                  focusNode: _tvImportFieldNode,
                                  label: l10n.pasteOrbisSyncV1Json,
                                  hintText: '{"format":"orbis_sync_v1","version":1,...}',
                                  icon: Icons.data_object_rounded,
                                  editHint: l10n.tvPressOkToEdit,
                                  editingHint: l10n.tvPressBackWhenDone,
                                  exitEditSignal: _exitEditSignal,
                                  onEditingChanged: (editing) {
                                    if (!editing) {
                                      _lastEditExitAt = DateTime.now();
                                    }
                                    if (mounted && _tvEditing != editing) {
                                      setState(() => _tvEditing = editing);
                                    }
                                  },
                                  clampLeft: true,
                                  clampRight: true,
                                  onMoveUp: () =>
                                      TvLinearFocusHelper.focusAndReveal(
                                        _tvTabImportNode,
                                      ),
                                  onMoveDown: () =>
                                      TvLinearFocusHelper.focusAndReveal(
                                        _tvApplySetNode,
                                      ),
                                ),
                                const SizedBox(height: 10),
                                buildTvToggleRow(
                                  focusNode: _tvApplySetNode,
                                  title: l10n.applyAppearancePlaybackSettings,
                                  value: _applySettings,
                                  onToggle: () => setState(
                                    () => _applySettings = !_applySettings,
                                  ),
                                  onMoveUp: () =>
                                      TvLinearFocusHelper.focusAndReveal(
                                        _tvImportFieldNode,
                                      ),
                                  onMoveDown: () =>
                                      TvLinearFocusHelper.focusAndReveal(
                                        importActions.first,
                                      ),
                                ),
                                if (_importFeedback != null) ...[
                                  const SizedBox(height: 10),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 8,
                                    ),
                                    decoration: BoxDecoration(
                                      color:
                                          (_importIsError
                                                  ? const Color(0xFF7F1D1D)
                                                  : const Color(0xFF14532D))
                                              .withValues(alpha: 0.45),
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                        color:
                                            (_importIsError
                                                    ? const Color(0xFFF87171)
                                                    : const Color(0xFF4ADE80))
                                                .withValues(alpha: 0.55),
                                      ),
                                    ),
                                    child: Text(
                                      _importFeedback!,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Divider(
                    height: 1,
                    color: Colors.white.withValues(alpha: 0.10),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: _tabIndex == 0
                        ? [
                            Flexible(
                              child: TvFocusableSurface(
                                focusNode: _tvCopyNode,
                                enabled: !_buildingExport,
                                height: 42,
                                borderRadius: 12,
                                borderWidth: 2.2,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                ),
                                backgroundColor: AppTheme.focusRing.withValues(
                                  alpha: 0.22,
                                ),
                                focusedBackgroundColor: AppTheme.focusRing,
                                borderColor: AppTheme.focusRing.withValues(
                                  alpha: 0.55,
                                ),
                                focusedBorderColor: Colors.white,
                                onDirectionalKey: (e) =>
                                    TvLinearFocusHelper.handleRowKey(
                                      e,
                                      current: _tvCopyNode,
                                      nodes: exportActions,
                                      onMoveUp: () =>
                                          TvLinearFocusHelper.focusAndReveal(
                                            _tvIncSetNode,
                                          ),
                                      clampHorizontal: true,
                                      clampUp: true,
                                      clampDown: true,
                                    ),
                                onPressed: _buildingExport
                                    ? null
                                    : () => unawaited(_copyExport()),
                                builder: (_, focused) => Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.copy_rounded,
                                      size: 16,
                                      color: focused
                                          ? const Color(0xFF07111F)
                                          : AppTheme.focusRing,
                                    ),
                                    const SizedBox(width: 6),
                                    Flexible(
                                      child: Text(
                                        l10n.copyJson,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: focused
                                              ? const Color(0xFF07111F)
                                              : Colors.white,
                                          fontSize: 14,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Flexible(
                              child: TvFocusableSurface(
                                focusNode: _tvCloseNode,
                                height: 42,
                                borderRadius: 12,
                                borderWidth: 2.2,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 18,
                                ),
                                backgroundColor: Colors.white.withValues(
                                  alpha: 0.08,
                                ),
                                focusedBackgroundColor: AppTheme.focusRing
                                    .withValues(alpha: 0.28),
                                borderColor: Colors.white.withValues(
                                  alpha: 0.16,
                                ),
                                focusedBorderColor: Colors.white,
                                onDirectionalKey: (e) =>
                                    TvLinearFocusHelper.handleRowKey(
                                      e,
                                      current: _tvCloseNode,
                                      nodes: exportActions,
                                      onMoveUp: () =>
                                          TvLinearFocusHelper.focusAndReveal(
                                            _tvIncSetNode,
                                          ),
                                      clampHorizontal: true,
                                      clampUp: true,
                                      clampDown: true,
                                    ),
                                onPressed: () => Navigator.of(context).pop(),
                                builder: (_, _) => Center(
                                  widthFactor: 1.0,
                                  child: Text(
                                    l10n.close,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ]
                        : [
                            Flexible(
                              child: TvFocusableSurface(
                                focusNode: _tvPasteNode,
                                height: 42,
                                borderRadius: 12,
                                borderWidth: 2.2,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                ),
                                backgroundColor: Colors.white.withValues(
                                  alpha: 0.08,
                                ),
                                focusedBackgroundColor: AppTheme.focusRing
                                    .withValues(alpha: 0.28),
                                borderColor: Colors.white.withValues(
                                  alpha: 0.16,
                                ),
                                focusedBorderColor: Colors.white,
                                onDirectionalKey: (e) =>
                                    TvLinearFocusHelper.handleRowKey(
                                      e,
                                      current: _tvPasteNode,
                                      nodes: importActions,
                                      onMoveUp: () =>
                                          TvLinearFocusHelper.focusAndReveal(
                                            _tvApplySetNode,
                                          ),
                                      clampHorizontal: true,
                                      clampUp: true,
                                      clampDown: true,
                                    ),
                                onPressed: () => unawaited(_pasteClipboard()),
                                builder: (_, _) => Center(
                                  widthFactor: 1.0,
                                  child: Text(
                                    l10n.pasteClipboard,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Flexible(
                              child: TvFocusableSurface(
                                focusNode: _tvRunImportNode,
                                enabled: !_importing,
                                height: 42,
                                borderRadius: 12,
                                borderWidth: 2.2,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                ),
                                backgroundColor: AppTheme.focusRing.withValues(
                                  alpha: 0.22,
                                ),
                                focusedBackgroundColor: AppTheme.focusRing,
                                borderColor: AppTheme.focusRing.withValues(
                                  alpha: 0.55,
                                ),
                                focusedBorderColor: Colors.white,
                                onDirectionalKey: (e) =>
                                    TvLinearFocusHelper.handleRowKey(
                                      e,
                                      current: _tvRunImportNode,
                                      nodes: importActions,
                                      onMoveUp: () =>
                                          TvLinearFocusHelper.focusAndReveal(
                                            _tvApplySetNode,
                                          ),
                                      clampHorizontal: true,
                                      clampUp: true,
                                      clampDown: true,
                                    ),
                                onPressed: _importing
                                    ? null
                                    : () => unawaited(_runImport()),
                                builder: (_, focused) => Center(
                                  widthFactor: 1.0,
                                  child: Text(
                                    l10n.parseImport,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: focused
                                          ? const Color(0xFF07111F)
                                          : Colors.white,
                                      fontSize: 14,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Flexible(
                              child: TvFocusableSurface(
                                focusNode: _tvCloseNode,
                                height: 42,
                                borderRadius: 12,
                                borderWidth: 2.2,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                ),
                                backgroundColor: Colors.white.withValues(
                                  alpha: 0.08,
                                ),
                                focusedBackgroundColor: AppTheme.focusRing
                                    .withValues(alpha: 0.28),
                                borderColor: Colors.white.withValues(
                                  alpha: 0.16,
                                ),
                                focusedBorderColor: Colors.white,
                                onDirectionalKey: (e) =>
                                    TvLinearFocusHelper.handleRowKey(
                                      e,
                                      current: _tvCloseNode,
                                      nodes: importActions,
                                      onMoveUp: () =>
                                          TvLinearFocusHelper.focusAndReveal(
                                            _tvApplySetNode,
                                          ),
                                      clampHorizontal: true,
                                      clampUp: true,
                                      clampDown: true,
                                    ),
                                onPressed: () => Navigator.of(context).pop(),
                                builder: (_, _) => Center(
                                  widthFactor: 1.0,
                                  child: Text(
                                    l10n.close,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                    ),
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
}
