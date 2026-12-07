import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/local_openlist_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/scannable_qr_code.dart';
import 'package:orbis/features/servers/config_sync_service.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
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
    final zh = ref.read(appStringsProvider).isZh;
    final uri = Uri.tryParse(
      '${baseUrl.replaceAll(RegExp(r'/+$'), '')}/@manage',
    );
    if (uri == null) return;
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!mounted) return;
    if (!ok) {
      setState(() {
        _notice = zh
            ? '无法自动打开浏览器，请手动访问 $uri'
            : 'Could not launch browser — open $uri manually';
      });
    }
  }

  Future<void> _copyAdminPassword() async {
    final zh = ref.read(appStringsProvider).isZh;
    final pwd =
        await ref
            .read(localOpenListProvider.notifier)
            .readManagedAdminPassword() ??
        _cachedAdminPassword;
    if (!mounted) return;
    if (pwd == null || pwd.isEmpty) {
      setState(() {
        _notice = zh
            ? '尚未记录管理员密码，可在下方高级选项中点击「重置管理员密码」。'
            : 'No saved admin password yet — reset it under Advanced below.';
      });
      return;
    }
    await Clipboard.setData(ClipboardData(text: pwd));
    if (!mounted) return;
    setState(() {
      _cachedAdminPassword = pwd;
      _notice = zh
          ? '已复制管理员密码（用户名：admin）'
          : 'Copied admin password (username: admin)';
    });
  }

  String _buildLanSyncQrPayload(LocalOpenListStatus status) {
    final zh = ref.read(appStringsProvider).isZh;
    final pwd = _qrIncludePassword ? (_cachedAdminPassword ?? '') : '';
    final payload = <String, Object?>{
      'format': kOrbisSyncFormat,
      'version': kOrbisSyncVersion,
      'exportedAt': DateTime.now().millisecondsSinceEpoch,
      'includePasswords': _qrIncludePassword && pwd.isNotEmpty,
      'servers': <Map<String, Object?>>[
        <String, Object?>{
          'name': zh ? '本机 OpenList (局域网)' : 'Local OpenList (LAN)',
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
    final zh = ref.read(appStringsProvider).isZh;
    final path = await NativeFileBridge.pickOpenFilePath(
      title: zh
          ? '选择 OpenList 可执行文件或官方压缩包 (.tar.gz / .zip)'
          : 'Select OpenList Binary or Release Archive (.tar.gz / .zip)',
    );
    if (path == null || !mounted) return;
    final ok = await ref
        .read(localOpenListProvider.notifier)
        .importBinary(path);
    if (!mounted) return;
    if (ok) {
      setState(() {
        _notice = zh
            ? '已导入 OpenList 内核，点击「启动本机引擎」即可使用。'
            : 'Imported OpenList binary — click Start Engine to launch.';
      });
    }
  }

  Future<void> _connectExisting5244() async {
    final zh = ref.read(appStringsProvider).isZh;
    final now = DateTime.now().millisecondsSinceEpoch;
    final draft = ServerConfig(
      id: '',
      name: zh ? '本机 OpenList (5244)' : 'Local OpenList (5244)',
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

  (String, Color, IconData) _phaseBadge(SidecarPhase phase, bool zh) {
    return switch (phase) {
      SidecarPhase.running => (
        zh ? '运行中' : 'Running',
        const Color(0xFF10B981),
        Icons.check_circle_rounded,
      ),
      SidecarPhase.starting => (
        zh ? '启动中…' : 'Starting…',
        const Color(0xFFF59E0B),
        Icons.hourglass_top_rounded,
      ),
      SidecarPhase.downloading => (
        zh ? '下载内核中…' : 'Downloading…',
        AppTheme.seed,
        Icons.downloading_rounded,
      ),
      SidecarPhase.extracting => (
        zh ? '解压校验中…' : 'Extracting…',
        AppTheme.accent,
        Icons.unarchive_outlined,
      ),
      SidecarPhase.stopped => (
        zh ? '已停止' : 'Stopped',
        Colors.blueGrey,
        Icons.pause_circle_outline_rounded,
      ),
      SidecarPhase.error => (
        zh ? '异常' : 'Error',
        Colors.redAccent,
        Icons.error_outline_rounded,
      ),
      SidecarPhase.notInstalled => (
        zh ? '未安装' : 'Not Installed',
        Colors.blueGrey,
        Icons.cloud_download_outlined,
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    final zh = strings.isZh;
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

    final (phaseLabel, phaseColor, phaseIcon) = _phaseBadge(status.phase, zh);
    final downloadFrac =
        status.phase == SidecarPhase.downloading &&
            status.downloadTotalBytes > 0
        ? (status.downloadDoneBytes / status.downloadTotalBytes).clamp(0.0, 1.0)
        : null;

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      title: Row(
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
                  zh
                      ? '本机聚合引擎（OpenList）'
                      : 'Local Aggregation Engine (OpenList)',
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Text(
                  zh ? '按需独立运行，通过官方 WebUI 挂载 40+ 网盘与存储协议' : 'On-demand sidecar — mount 40+ cloud drives & protocols via WebUI',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 1. Status summary card
              Container(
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
                        child: LinearProgressIndicator(
                          value: downloadFrac,
                          minHeight: 6,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        status.phase == SidecarPhase.extracting
                            ? (zh
                                  ? '正在校验 MD5 并解压安装 OpenList…'
                                  : 'Verifying MD5 and extracting OpenList…')
                            : status.downloadTotalBytes > 0
                            ? '${formatFileSize(status.downloadDoneBytes)} / ${formatFileSize(status.downloadTotalBytes)} (${((downloadFrac ?? 0) * 100).round()}%)'
                            : (zh
                                  ? '正在连接 GitHub Releases…'
                                  : 'Connecting to GitHub Releases…'),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (sidecar.error != null && sidecar.error!.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        sidecar.error!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.error,
                        ),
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
              ),

              // Existing port-5244 gentle banner
              if (status.existing5244Detected && !sidecar.isRunning) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.accent.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                    border: Border.all(
                      color: AppTheme.accent.withValues(alpha: 0.30),
                    ),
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
                          zh
                              ? '检测到本机 5244 端口已有运行中的 OpenList，可直接连接它，或继续启动独立托管实例（15244 端口，互不冲突）。'
                              : 'Detected an existing OpenList on port 5244. Connect to it directly, or run an isolated instance on port 15244.',
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                      const SizedBox(width: 8),
                      TextButton(
                        onPressed: _connectExisting5244,
                        child: Text(zh ? '连接 5244' : 'Connect 5244'),
                      ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 14),

              // 2. Primary action buttons
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (!status.installed) ...[
                    FilledButton.icon(
                      onPressed: sidecar.busy
                          ? null
                          : () async {
                              final ok = await notifier.installAndStart(
                                mirrorPrefix: _mirrorCtrl.text.trim(),
                              );
                              if (!mounted) return;
                              if (ok) {
                                final pwd = await notifier
                                    .readManagedAdminPassword();
                                if (mounted) {
                                  setState(() {
                                    _cachedAdminPassword = pwd;
                                    _notice = zh
                                        ? '本机 OpenList 已启动并自动连接！请点击「打开 WebUI 管理存储」挂载网盘。'
                                        : 'Local OpenList started & connected! Open WebUI to mount drives.';
                                  });
                                }
                              }
                            },
                      icon: const Icon(Icons.rocket_launch_rounded, size: 18),
                      label: Text(zh ? '一键下载并启动' : 'Download & Start'),
                    ),
                    OutlinedButton.icon(
                      onPressed: sidecar.busy ? null : _pickAndImportBinary,
                      icon: const Icon(Icons.folder_open_rounded, size: 18),
                      label: Text(zh ? '导入本地二进制' : 'Import Binary'),
                    ),
                  ] else if (!sidecar.isRunning) ...[
                    FilledButton.icon(
                      onPressed: sidecar.busy
                          ? null
                          : () async {
                              final ok = await notifier.start();
                              if (!mounted) return;
                              if (ok) {
                                final pwd = await notifier
                                    .readManagedAdminPassword();
                                if (mounted) {
                                  setState(() => _cachedAdminPassword = pwd);
                                }
                              }
                            },
                      icon: const Icon(Icons.play_arrow_rounded, size: 19),
                      label: Text(zh ? '启动本机引擎' : 'Start Engine'),
                    ),
                    OutlinedButton.icon(
                      onPressed: sidecar.busy ? null : _pickAndImportBinary,
                      icon: const Icon(Icons.upload_file_rounded, size: 17),
                      label: Text(zh ? '替换本地二进制' : 'Replace Binary'),
                    ),
                  ] else ...[
                    FilledButton.icon(
                      onPressed: () => _openWebUi(status.localUrl),
                      icon: const Icon(Icons.open_in_browser_rounded, size: 18),
                      label: Text(zh ? '打开 WebUI 管理存储' : 'Open WebUI Admin'),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: _copyAdminPassword,
                      icon: const Icon(Icons.key_rounded, size: 17),
                      label: Text(zh ? '复制管理员密码' : 'Copy Admin Password'),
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
                      label: Text(zh ? '立即浏览' : 'Browse Now'),
                    ),
                    OutlinedButton.icon(
                      onPressed: sidecar.busy ? null : notifier.restart,
                      icon: const Icon(Icons.refresh_rounded, size: 17),
                      label: Text(zh ? '重启' : 'Restart'),
                    ),
                    TextButton.icon(
                      onPressed: sidecar.busy ? null : notifier.stop,
                      icon: const Icon(Icons.stop_circle_outlined, size: 17),
                      label: Text(zh ? '停止' : 'Stop'),
                    ),
                  ],
                ],
              ),

              if (sidecar.isRunning) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(11),
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                  ),
                  child: Text(
                    zh
                        ? '使用指引：打开 WebUI 后用账号 admin 登录（密码可点上方按钮一键复制）→ 在「存储」中添加阿里云盘、夸克、115、OneDrive、S3、SMB 等 → 回到 Orbis 刷新目录即可直接浏览与播放。'
                        : 'Quick guide: Sign in to WebUI as "admin" (copy password above) → add Alibaba, Quark, OneDrive, S3, SMB, etc. under Storages → return to Orbis and refresh.',
                    style: theme.textTheme.bodySmall?.copyWith(height: 1.45),
                  ),
                ),
              ],

              const SizedBox(height: 14),
              const Divider(height: 1),

              // 3. Common toggles: Port, Auto-Start, LAN Sharing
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
                        zh ? '本地监听端口' : 'Local Listening Port',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 96,
                      child: TextField(
                        controller: _portCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      onPressed: sidecar.busy
                          ? null
                          : () {
                              final parsed = int.tryParse(
                                _portCtrl.text.trim(),
                              );
                              if (parsed == null ||
                                  parsed < 1024 ||
                                  parsed > 65000) {
                                setState(() {
                                  _notice = zh ? '请输入 1024 ~ 65000 之间的端口号' : 'Enter a valid port between 1024 and 65000';
                                });
                                return;
                              }
                              unawaited(
                                notifier.updateConfig(preferredPort: parsed),
                              );
                            },
                      child: Text(zh ? '应用' : 'Apply'),
                    ),
                  ],
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.power_settings_new_rounded),
                title: Text(zh ? '随 Orbis 启动自动运行' : 'Auto-start with Orbis'),
                subtitle: Text(
                  zh ? '打开桌面端时在后台静默启动，退出 Orbis 时自动清理进程（开托盘保活则持续在线）' : 'Starts silently on desktop launch and exits cleanly when Orbis quits',
                ),
                value: status.autoStart,
                onChanged: sidecar.busy
                    ? null
                    : (v) => unawaited(notifier.updateConfig(autoStart: v)),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.wifi_tethering_rounded),
                title: Text(
                  zh
                      ? '允许局域网访问（共享给手机 / 电视）'
                      : 'Allow LAN Access (Share to Mobile / TV)',
                ),
                subtitle: Text(
                  zh ? '开启后监听 0.0.0.0（系统防火墙可能弹窗询问），同一 Wi-Fi 下手机/电视可扫码直连' : 'Binds 0.0.0.0 so Mobile & TV Orbis on the same Wi-Fi can scan & connect',
                ),
                value: status.bindLan,
                onChanged: sidecar.busy
                    ? null
                    : (v) => unawaited(notifier.updateConfig(bindLan: v)),
              ),

              // LAN Sharing QR card
              if (status.bindLan && status.lanUrl.isNotEmpty) ...[
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppTheme.panelSurface(context),
                    borderRadius: BorderRadius.circular(AppTheme.radiusLg),
                    border: Border.all(
                      color: AppTheme.accent.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ScannableQrCode(
                        data: _buildLanSyncQrPayload(status),
                        size: 132,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              zh ? '局域网扫码连入本机聚合库' : 'LAN Quick Connect QR',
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
                              zh
                                  ? '手机 / 电视在「跨设备配置同步 → 导入」中扫描此码，或手动输入上方地址即可共享你在电脑上挂载的所有网盘。'
                                  : 'Scan via Config Sync → Import on Mobile/TV, or enter the LAN URL above.',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                                fontSize: 12,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Checkbox(
                                  visualDensity: VisualDensity.compact,
                                  value: _qrIncludePassword,
                                  onChanged: (v) => setState(
                                    () => _qrIncludePassword = v ?? false,
                                  ),
                                ),
                                Expanded(
                                  child: Text(
                                    zh
                                        ? '二维码包含管理员密码（建议在 WebUI 为家人建只读号）'
                                        : 'Include admin password in QR',
                                    style: theme.textTheme.labelSmall,
                                  ),
                                ),
                              ],
                            ),
                            OutlinedButton.icon(
                              onPressed: () async {
                                await Clipboard.setData(
                                  ClipboardData(text: status.lanUrl),
                                );
                                if (mounted) {
                                  setState(() {
                                    _notice = zh
                                        ? '已复制局域网地址：${status.lanUrl}'
                                        : 'Copied LAN URL: ${status.lanUrl}';
                                  });
                                }
                              },
                              icon: const Icon(Icons.copy_rounded, size: 15),
                              label: Text(zh ? '复制局域网地址' : 'Copy LAN URL'),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 10),

              // 4. Advanced collapsible controls
              Theme(
                data: theme.copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  leading: const Icon(Icons.tune_rounded, size: 19),
                  title: Text(
                    zh
                        ? '高级选项（下载镜像 / 更新内核 / 日志 / 卸载）'
                        : 'Advanced (Mirror / Update / Logs / Uninstall)',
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
                              labelText: zh
                                  ? '自定义 GitHub 下载镜像前缀（可选）'
                                  : 'Custom GitHub Mirror Prefix (optional)',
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
                          child: Text(zh ? '保存' : 'Save'),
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
                                  notifier.install(
                                    mirrorPrefix: _mirrorCtrl.text.trim(),
                                  ),
                                ),
                          icon: const Icon(
                            Icons.system_update_alt_rounded,
                            size: 16,
                          ),
                          label: Text(
                            zh ? '检查并更新 OpenList 内核' : 'Download / Update Core',
                          ),
                        ),
                        OutlinedButton.icon(
                          onPressed: sidecar.busy ? null : _pickAndImportBinary,
                          icon: const Icon(Icons.folder_open_rounded, size: 16),
                          label: Text(zh ? '从本地导入文件' : 'Import Local Binary'),
                        ),
                        if (status.installed)
                          OutlinedButton.icon(
                            onPressed: sidecar.busy
                                ? null
                                : () async {
                                    final pwd = await notifier
                                        .resetAdminPassword();
                                    if (!mounted || pwd == null) return;
                                    await Clipboard.setData(
                                      ClipboardData(text: pwd),
                                    );
                                    if (mounted) {
                                      setState(() {
                                        _cachedAdminPassword = pwd;
                                        _notice = zh
                                            ? '已重置管理员密码并同步到钥匙串（新密码已复制到剪贴板）'
                                            : 'Admin password reset, synced to Keychain, and copied.';
                                      });
                                    }
                                  },
                            icon: const Icon(
                              Icons.lock_reset_rounded,
                              size: 16,
                            ),
                            label: Text(
                              zh ? '重置管理员密码' : 'Reset Admin Password',
                            ),
                          ),
                      ],
                    ),
                    if (status.recentLogs.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Text(
                            zh
                                ? '最近运行日志 (${status.recentLogs.length})'
                                : 'Recent Logs (${status.recentLogs.length})',
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const Spacer(),
                          TextButton.icon(
                            onPressed: () async {
                              await Clipboard.setData(
                                ClipboardData(
                                  text: status.recentLogs.join('\n'),
                                ),
                              );
                              if (mounted) {
                                setState(() {
                                  _notice = zh ? '已复制运行日志' : 'Copied logs';
                                });
                              }
                            },
                            icon: const Icon(Icons.copy_rounded, size: 14),
                            label: Text(zh ? '复制日志' : 'Copy'),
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
                            status.recentLogs.join('\n'),
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 11,
                              color: Color(0xFFD6E4F0),
                              height: 1.35,
                            ),
                          ),
                        ),
                      ),
                    ],
                    if (status.installed) ...[
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Checkbox(
                            visualDensity: VisualDensity.compact,
                            value: _uninstallRemoveData,
                            onChanged: (v) => setState(
                              () => _uninstallRemoveData = v ?? false,
                            ),
                          ),
                          Expanded(
                            child: Text(
                              zh ? '同时删除 OpenList 数据目录（将清除已挂载的网盘配置）' : 'Also delete OpenList data directory (removes mounted storages)',
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                          TextButton.icon(
                            onPressed: sidecar.busy
                                ? null
                                : () => unawaited(
                                    notifier.uninstall(
                                      removeData: _uninstallRemoveData,
                                    ),
                                  ),
                            style: TextButton.styleFrom(
                              foregroundColor: scheme.error,
                            ),
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              size: 16,
                            ),
                            label: Text(zh ? '卸载内核' : 'Uninstall'),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(sidecar.isRunning),
          child: Text(zh ? '关闭' : 'Close'),
        ),
      ],
    );
  }
}
