import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/local_openlist_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/scannable_qr_code.dart';
import 'package:orbis/features/servers/config_sync_service.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:url_launcher/url_launcher.dart';

/// Desktop frosted management console for the on-demand Local OpenList Sidecar.
///
/// Strict boundary: handles binary download/import, start/stop/restart, port &
/// LAN sharing QR sync, admin password copy/reset, and live logs — while
/// delegating all 40+ storage mounts cleanly to OpenList's official WebUI.
class LocalOpenListDialog extends ConsumerStatefulWidget {
  /// Creates the management dialog.
  const LocalOpenListDialog({this.onOpenSite, super.key});

  /// Optional callback invoked when the user clicks "Browse Local OpenList".
  final VoidCallback? onOpenSite;

  /// Displays the console modal; resolves to `true` if connected/running.
  static Future<bool?> show(BuildContext context, {VoidCallback? onOpenSite}) {
    return showDialog<bool>(
      context: context,
      builder: (_) => LocalOpenListDialog(onOpenSite: onOpenSite),
    );
  }

  @override
  ConsumerState<LocalOpenListDialog> createState() =>
      _LocalOpenListDialogState();
}

class _LocalOpenListDialogState extends ConsumerState<LocalOpenListDialog> {
  final TextEditingController _portCtrl = TextEditingController();
  final TextEditingController _mirrorCtrl = TextEditingController();
  bool _controllersSeeded = false;
  bool _qrIncludePassword = false;
  bool _uninstallRemoveData = false;
  String? _cachedAdminPassword;
  String? _notice;

  @override
  void initState() {
    super.initState();
    unawaited(_bootstrap());
  }

  Future<void> _bootstrap() async {
    final notifier = ref.read(localOpenListProvider.notifier);
    final snap = await notifier.refresh();
    final pwd = await notifier.readManagedAdminPassword();
    if (!mounted) return;
    setState(() {
      _cachedAdminPassword = pwd;
      if (snap != null && !_controllersSeeded) {
        _portCtrl.text = '${snap.port}';
        _mirrorCtrl.text = snap.mirrorPrefix;
        _controllersSeeded = true;
      }
    });
  }

  @override
  void dispose() {
    _portCtrl.dispose();
    _mirrorCtrl.dispose();
    super.dispose();
  }

  Future<void> _openWebUi(String baseUrl) async {
    final l10n = ref.read(appLocalizationsProvider);
    final uri = Uri.tryParse(
      '${baseUrl.replaceAll(RegExp(r'/+$'), '')}/@manage',
    );
    if (uri == null) return;
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!mounted) return;
    if (!ok) {
      setState(() {
        _notice = l10n.couldNotLaunchBrowserOpen(uri.toString());
      });
    }
  }

  Future<void> _copyAdminPassword() async {
    final l10n = ref.read(appLocalizationsProvider);
    final pwd =
        await ref
            .read(localOpenListProvider.notifier)
            .readManagedAdminPassword() ??
        _cachedAdminPassword;
    if (!mounted) return;
    if (pwd == null || pwd.isEmpty) {
      setState(() {
        _notice = l10n.noSavedAdminPasswordYet;
      });
      return;
    }
    await Clipboard.setData(ClipboardData(text: pwd));
    if (!mounted) return;
    setState(() {
      _cachedAdminPassword = pwd;
      _notice = l10n.copiedAdminPasswordUsernameAdmin;
    });
  }

  String _buildLanSyncQrPayload(LocalOpenListStatus status) {
    final l10n = ref.read(appLocalizationsProvider);
    final pwd = _qrIncludePassword ? (_cachedAdminPassword ?? '') : '';
    final payload = <String, Object?>{
      'format': kOrbisSyncFormat,
      'version': kOrbisSyncVersion,
      'exportedAt': DateTime.now().millisecondsSinceEpoch,
      'includePasswords': _qrIncludePassword && pwd.isNotEmpty,
      'servers': <Map<String, Object?>>[
        <String, Object?>{
          'name': l10n.localOpenlistLan,
          'serverType': ServerType.openList.name,
          'baseUrl': status.lanUrl,
          'username': 'admin',
          'password': pwd,
          'rootPath': '/',
          'allowInsecureTls': false,
          'maxConcurrency': 4,
        },
      ],
    };
    return jsonEncode(payload);
  }

  Future<void> _pickAndImportBinary() async {
    final l10n = ref.read(appLocalizationsProvider);
    final path = await NativeFileBridge.pickOpenFilePath(
      title: l10n.selectOpenlistBinaryOrRelease,
    );
    if (path == null || !mounted) return;
    final ok = await ref
        .read(localOpenListProvider.notifier)
        .importBinary(path);
    if (!mounted) return;
    if (ok) {
      setState(() {
        _notice = l10n.importedOpenlistBinaryClickStart;
      });
    }
  }

  Future<void> _connectExisting5244() async {
    final l10n = ref.read(appLocalizationsProvider);
    final now = DateTime.now().millisecondsSinceEpoch;
    final draft = ServerConfig(
      id: '',
      name: l10n.localOpenlist5244,
      serverType: ServerType.openList,
      baseUrl: 'http://127.0.0.1:5244',
      username: 'admin',
      password: '',
      rootPath: '/',
      allowInsecureTls: false,
      maxConcurrency: 4,
      createdAt: now,
      updatedAt: now,
    );
    final saved = await ServerFormDialog.show(context, existing: draft);
    if (mounted && saved != null) {
      Navigator.of(context).pop(true);
    }
  }

  Future<void> _installAndStart(
    LocalOpenListNotifier notifier,
    AppLocalizations l10n,
  ) async {
    final ok = await notifier.installAndStart(
      mirrorPrefix: _mirrorCtrl.text.trim(),
    );
    if (!mounted || !ok) return;
    final pwd = await notifier.readManagedAdminPassword();
    if (!mounted) return;
    setState(() {
      _cachedAdminPassword = pwd;
      _notice = l10n.localOpenlistStartedConnectedOpen;
    });
  }

  Future<void> _startEngine(LocalOpenListNotifier notifier) async {
    final ok = await notifier.start();
    if (!mounted || !ok) return;
    final pwd = await notifier.readManagedAdminPassword();
    if (mounted) {
      setState(() => _cachedAdminPassword = pwd);
    }
  }

  Future<void> _applyPort(
    LocalOpenListNotifier notifier,
    AppLocalizations l10n,
  ) async {
    final parsed = int.tryParse(_portCtrl.text.trim());
    if (parsed == null || parsed < 1024 || parsed > 65000) {
      setState(() {
        _notice = l10n.enterAValidPortBetween;
      });
      return;
    }
    await notifier.updateConfig(preferredPort: parsed);
    if (!mounted) return;
    final updated = ref.read(localOpenListProvider);
    setState(() {
      _portCtrl.text = '${updated.status.port}';
      if (updated.error == null) {
        _notice = null;
      }
    });
  }

  Future<void> _resetAdminPassword(
    LocalOpenListNotifier notifier,
    AppLocalizations l10n,
  ) async {
    final pwd = await notifier.resetAdminPassword();
    if (!mounted || pwd == null) return;
    await Clipboard.setData(ClipboardData(text: pwd));
    if (mounted) {
      setState(() {
        _cachedAdminPassword = pwd;
        _notice = l10n.adminPasswordResetSyncedTo;
      });
    }
  }

  Future<void> _copyTextWithNotice(String text, String noticeText) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      setState(() => _notice = noticeText);
    }
  }

  (String, Color, IconData) _phaseBadge(
    SidecarPhase phase,
    AppLocalizations l10n,
    ColorScheme scheme,
  ) {
    final isDark = scheme.brightness == Brightness.dark;
    return switch (phase) {
      SidecarPhase.running => (
        l10n.running,
        isDark ? OrbisPalettes.successDark : OrbisPalettes.successLight,
        Icons.check_circle_rounded,
      ),
      SidecarPhase.starting => (
        l10n.starting,
        isDark ? OrbisPalettes.warningDark : OrbisPalettes.warningLight,
        Icons.hourglass_top_rounded,
      ),
      SidecarPhase.downloading => (
        l10n.downloading,
        isDark ? OrbisPalettes.infoDark : OrbisPalettes.infoLight,
        Icons.downloading_rounded,
      ),
      SidecarPhase.extracting => (
        l10n.extracting,
        isDark ? OrbisPalettes.tealLight : OrbisPalettes.tealAccent,
        Icons.unarchive_outlined,
      ),
      SidecarPhase.stopped => (
        l10n.stopped,
        isDark ? TvPalette.textMuted : MicaPalette.lightOnSurfaceVariant,
        Icons.pause_circle_outline_rounded,
      ),
      SidecarPhase.error => (
        l10n.error,
        isDark ? OrbisPalettes.dangerDark : scheme.error,
        Icons.error_outline_rounded,
      ),
      SidecarPhase.notInstalled => (
        l10n.notInstalled,
        isDark ? TvPalette.textMuted : MicaPalette.lightOnSurfaceVariant,
        Icons.cloud_download_outlined,
      ),
    };
  }

  Future<void> _toggleQrIncludePassword(
    bool next,
    LocalOpenListNotifier notifier,
    AppLocalizations strings,
  ) async {
    if (next &&
        (_cachedAdminPassword == null || _cachedAdminPassword!.isEmpty)) {
      final fetched = await notifier.readManagedAdminPassword();
      if (!mounted) return;
      if (fetched == null || fetched.isEmpty) {
        setState(() {
          _qrIncludePassword = false;
          _notice = strings.noSavedAdminPasswordHint;
        });
        return;
      }
      setState(() {
        _cachedAdminPassword = fetched;
        _qrIncludePassword = true;
        _notice = null;
      });
      return;
    }
    setState(() => _qrIncludePassword = next);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = ref.watch(appLocalizationsProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final sidecar = ref.watch(localOpenListProvider);
    final notifier = ref.read(localOpenListProvider.notifier);
    final status = sidecar.status;

    if (!_controllersSeeded && sidecar.hydrated) {
      _portCtrl.text = '${status.port}';
      _mirrorCtrl.text = status.mirrorPrefix;
      _controllersSeeded = true;
    }

    final (phaseLabel, phaseColor, phaseIcon) = _phaseBadge(
      status.phase,
      l10n,
      scheme,
    );

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      title: _buildDialogTitle(theme, scheme, l10n, phaseColor),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildStatusCard(
                context,
                theme: theme,
                scheme: scheme,
                l10n: l10n,
                sidecar: sidecar,
                phaseLabel: phaseLabel,
                phaseColor: phaseColor,
                phaseIcon: phaseIcon,
              ),
              if (status.existing5244Detected && !sidecar.isRunning) ...[
                const SizedBox(height: 10),
                _buildExisting5244Banner(theme, l10n),
              ],
              const SizedBox(height: 14),
              _buildPrimaryActions(context, l10n, sidecar, notifier),
              if (sidecar.isRunning) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(11),
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                  ),
                  child: Text(
                    l10n.quickGuideSignInTo,
                    style: theme.textTheme.bodySmall?.copyWith(height: 1.45),
                  ),
                ),
              ],
              const SizedBox(height: 14),
              const Divider(height: 1),
              _buildPortAndTogglesSection(
                theme,
                scheme,
                l10n,
                sidecar,
                notifier,
              ),
              if (status.bindLan && status.lanUrl.isNotEmpty) ...[
                const SizedBox(height: 6),
                _buildLanQrCard(context, theme, scheme, l10n, status, notifier),
              ],
              const SizedBox(height: 10),
              _buildAdvancedExpansion(theme, scheme, l10n, sidecar, notifier),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(sidecar.isRunning),
          child: Text(l10n.close),
        ),
      ],
    );
  }

  Widget _buildDialogTitle(
    ThemeData theme,
    ColorScheme scheme,
    AppLocalizations l10n,
    Color phaseColor,
  ) {
    return Row(
      children: [
        Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: phaseColor.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(Icons.hub_rounded, color: phaseColor, size: 20),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.localCloudAggregationServiceOpenlist,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                ),
              ),
              Text(
                l10n.optionalServiceMount40Cloud,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildStatusCard(
    BuildContext context, {
    required ThemeData theme,
    required ColorScheme scheme,
    required AppLocalizations l10n,
    required LocalOpenListState sidecar,
    required String phaseLabel,
    required Color phaseColor,
    required IconData phaseIcon,
  }) {
    final status = sidecar.status;
    final downloadFrac =
        status.phase == SidecarPhase.downloading &&
            status.downloadTotalBytes > 0
        ? (status.downloadDoneBytes / status.downloadTotalBytes).clamp(0.0, 1.0)
        : null;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.panelSurface(context),
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        border: Border.all(color: phaseColor.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(phaseIcon, size: 18, color: phaseColor),
              const SizedBox(width: 8),
              Text(
                phaseLabel,
                style: theme.textTheme.titleSmall?.copyWith(
                  color: phaseColor,
                  fontWeight: FontWeight.w800,
                ),
              ),
              if (status.installedVersion.isNotEmpty) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    status.installedVersion,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
              const Spacer(),
              if (status.phase == SidecarPhase.running)
                SelectableText(
                  status.localUrl,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ),
          if (status.phase == SidecarPhase.downloading ||
              status.phase == SidecarPhase.extracting) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(value: downloadFrac, minHeight: 6),
            ),
            const SizedBox(height: 6),
            Text(
              status.phase == SidecarPhase.extracting
                  ? l10n.verifyingMd5AndExtractingOpenlist
                  : status.downloadTotalBytes > 0
                  ? '${formatFileSize(status.downloadDoneBytes)} / ${formatFileSize(status.downloadTotalBytes)} (${((downloadFrac ?? 0) * 100).round()}%)'
                  : l10n.connectingToGithubReleases,
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
          if (sidecar.error != null && sidecar.error!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              sidecar.error!,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
          ],
          if (_notice != null) ...[
            const SizedBox(height: 8),
            Text(
              _notice!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildExisting5244Banner(ThemeData theme, AppLocalizations l10n) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppTheme.accent.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        border: Border.all(color: AppTheme.accent.withValues(alpha: 0.30)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.info_outline_rounded,
            size: 18,
            color: AppTheme.accent,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              l10n.detectedAnExistingOpenlistOn,
              style: theme.textTheme.bodySmall,
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: () => unawaited(_connectExisting5244()),
            child: Text(l10n.connect5244),
          ),
        ],
      ),
    );
  }

  Widget _buildPrimaryActions(
    BuildContext context,
    AppLocalizations l10n,
    LocalOpenListState sidecar,
    LocalOpenListNotifier notifier,
  ) {
    final status = sidecar.status;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        if (!status.installed) ...[
          FilledButton.icon(
            onPressed: sidecar.busy
                ? null
                : () => unawaited(_installAndStart(notifier, l10n)),
            icon: const Icon(Icons.rocket_launch_rounded, size: 18),
            label: Text(l10n.downloadStart),
          ),
          OutlinedButton.icon(
            onPressed: sidecar.busy
                ? null
                : () => unawaited(_pickAndImportBinary()),
            icon: const Icon(Icons.folder_open_rounded, size: 18),
            label: Text(l10n.importBinary),
          ),
        ] else if (!sidecar.isRunning) ...[
          FilledButton.icon(
            onPressed: sidecar.busy
                ? null
                : () => unawaited(_startEngine(notifier)),
            icon: const Icon(Icons.play_arrow_rounded, size: 19),
            label: Text(l10n.startEngine),
          ),
          OutlinedButton.icon(
            onPressed: sidecar.busy
                ? null
                : () => unawaited(_pickAndImportBinary()),
            icon: const Icon(Icons.upload_file_rounded, size: 17),
            label: Text(l10n.replaceBinary),
          ),
        ] else ...[
          FilledButton.icon(
            onPressed: () => unawaited(_openWebUi(status.localUrl)),
            icon: const Icon(Icons.open_in_browser_rounded, size: 18),
            label: Text(l10n.openWebuiAdmin),
          ),
          FilledButton.tonalIcon(
            onPressed: () => unawaited(_copyAdminPassword()),
            icon: const Icon(Icons.key_rounded, size: 17),
            label: Text(l10n.copyAdminPassword),
          ),
          OutlinedButton.icon(
            onPressed: () {
              ref
                  .read(activeServerIdProvider.notifier)
                  .select(kLocalOpenListServerId);
              unawaited(
                ref
                    .read(browserProvider.notifier)
                    .load(path: '/', refresh: true),
              );
              widget.onOpenSite?.call();
              Navigator.of(context).pop(true);
            },
            icon: const Icon(Icons.folder_open_rounded, size: 17),
            label: Text(l10n.browseNow),
          ),
          OutlinedButton.icon(
            onPressed: sidecar.busy
                ? null
                : () => unawaited(notifier.restart()),
            icon: const Icon(Icons.refresh_rounded, size: 17),
            label: Text(l10n.restart),
          ),
          TextButton.icon(
            onPressed: sidecar.busy ? null : () => unawaited(notifier.stop()),
            icon: const Icon(Icons.stop_circle_outlined, size: 17),
            label: Text(l10n.stop),
          ),
        ],
      ],
    );
  }

  Widget _buildPortAndTogglesSection(
    ThemeData theme,
    ColorScheme scheme,
    AppLocalizations l10n,
    LocalOpenListState sidecar,
    LocalOpenListNotifier notifier,
  ) {
    final status = sidecar.status;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Row(
            children: [
              Icon(
                Icons.lan_outlined,
                size: 18,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  l10n.localListeningPort,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              SizedBox(
                width: 96,
                child: Semantics(
                  label: l10n.localListeningPort,
                  textField: true,
                  child: TextField(
                    controller: _portCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      isDense: true,
                      hintText: '5244',
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: sidecar.busy
                    ? null
                    : () => unawaited(_applyPort(notifier, l10n)),
                child: Text(l10n.apply),
              ),
            ],
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          secondary: const Icon(Icons.power_settings_new_rounded),
          title: Text(l10n.autoStartWithOrbis),
          subtitle: Text(l10n.startsSilentlyOnDesktopLaunch),
          value: status.autoStart,
          onChanged: sidecar.busy
              ? null
              : (v) => unawaited(notifier.updateConfig(autoStart: v)),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          secondary: const Icon(Icons.wifi_tethering_rounded),
          title: Text(l10n.allowLanAccessShareTo),
          subtitle: Text(l10n.binds0000),
          value: status.bindLan,
          onChanged: sidecar.busy
              ? null
              : (v) => unawaited(notifier.updateConfig(bindLan: v)),
        ),
      ],
    );
  }

  Widget _buildLanQrCard(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    AppLocalizations l10n,
    LocalOpenListStatus status,
    LocalOpenListNotifier notifier,
  ) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.panelSurface(context),
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        border: Border.all(color: AppTheme.accent.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ScannableQrCode(data: _buildLanSyncQrPayload(status), size: 132),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.lanQuickConnectQr,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                SelectableText(
                  status.lanUrl,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  l10n.scanViaConfigSyncImport,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 8),
                MergeSemantics(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: () => unawaited(
                      _toggleQrIncludePassword(
                        !_qrIncludePassword,
                        notifier,
                        l10n,
                      ),
                    ),
                    child: Row(
                      children: [
                        Checkbox(
                          visualDensity: VisualDensity.compact,
                          value: _qrIncludePassword,
                          onChanged: (v) => unawaited(
                            _toggleQrIncludePassword(
                              v ?? false,
                              notifier,
                              l10n,
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            l10n.includeAdminPasswordInQr,
                            style: theme.textTheme.labelSmall,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: () => unawaited(
                    _copyTextWithNotice(
                      status.lanUrl,
                      l10n.copiedLanUrl(status.lanUrl),
                    ),
                  ),
                  icon: const Icon(Icons.copy_rounded, size: 15),
                  label: Text(l10n.copyLanUrl),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAdvancedExpansion(
    ThemeData theme,
    ColorScheme scheme,
    AppLocalizations l10n,
    LocalOpenListState sidecar,
    LocalOpenListNotifier notifier,
  ) {
    final status = sidecar.status;
    return Theme(
      data: theme.copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        leading: const Icon(Icons.tune_rounded, size: 19),
        title: Text(
          l10n.advancedMirrorUpdateLogsUninstall,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _mirrorCtrl,
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: l10n.customGithubMirrorPrefixOptional,
                    hintText: 'https://your-mirror.example/',
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: sidecar.busy
                    ? null
                    : () => unawaited(
                        notifier.updateConfig(
                          mirrorPrefix: _mirrorCtrl.text.trim(),
                        ),
                      ),
                child: Text(l10n.save),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: sidecar.busy
                    ? null
                    : () => unawaited(
                        notifier.install(mirrorPrefix: _mirrorCtrl.text.trim()),
                      ),
                icon: const Icon(Icons.system_update_alt_rounded, size: 16),
                label: Text(l10n.downloadUpdateCore),
              ),
              OutlinedButton.icon(
                onPressed: sidecar.busy
                    ? null
                    : () => unawaited(_pickAndImportBinary()),
                icon: const Icon(Icons.folder_open_rounded, size: 16),
                label: Text(l10n.importLocalBinary),
              ),
              if (status.installed)
                OutlinedButton.icon(
                  onPressed: sidecar.busy
                      ? null
                      : () => unawaited(_resetAdminPassword(notifier, l10n)),
                  icon: const Icon(Icons.lock_reset_rounded, size: 16),
                  label: Text(l10n.resetAdminPassword),
                ),
            ],
          ),
          if (status.recentLogs.isNotEmpty) ...[
            const SizedBox(height: 12),
            _buildRecentLogsSection(theme, l10n, status.recentLogs),
          ],
          if (status.installed) ...[
            const SizedBox(height: 10),
            _buildUninstallRow(theme, scheme, l10n, sidecar, notifier),
          ],
        ],
      ),
    );
  }

  Widget _buildRecentLogsSection(
    ThemeData theme,
    AppLocalizations l10n,
    List<String> recentLogs,
  ) {
    final joined = recentLogs.join('\n');
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(
              l10n.recentLogs(recentLogs.length),
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const Spacer(),
            TextButton.icon(
              onPressed: () =>
                  unawaited(_copyTextWithNotice(joined, l10n.copiedLogs)),
              icon: const Icon(Icons.copy_rounded, size: 14),
              label: Text(l10n.copyLogs),
            ),
          ],
        ),
        Container(
          height: 120,
          width: double.infinity,
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(8),
          ),
          child: SingleChildScrollView(
            reverse: true,
            child: SelectableText(
              joined,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 11,
                color: CinemaPalette.textSecondary,
                height: 1.35,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildUninstallRow(
    ThemeData theme,
    ColorScheme scheme,
    AppLocalizations l10n,
    LocalOpenListState sidecar,
    LocalOpenListNotifier notifier,
  ) {
    return Row(
      children: [
        Expanded(
          child: MergeSemantics(
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: () =>
                  setState(() => _uninstallRemoveData = !_uninstallRemoveData),
              child: Row(
                children: [
                  Checkbox(
                    visualDensity: VisualDensity.compact,
                    value: _uninstallRemoveData,
                    onChanged: (v) =>
                        setState(() => _uninstallRemoveData = v ?? false),
                  ),
                  Expanded(
                    child: Text(
                      l10n.alsoDeleteOpenlistDataDirectory,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        TextButton.icon(
          onPressed: sidecar.busy
              ? null
              : () => unawaited(
                  notifier.uninstall(removeData: _uninstallRemoveData),
                ),
          style: TextButton.styleFrom(foregroundColor: scheme.error),
          icon: const Icon(Icons.delete_outline_rounded, size: 16),
          label: Text(l10n.uninstall),
        ),
      ],
    );
  }
}
