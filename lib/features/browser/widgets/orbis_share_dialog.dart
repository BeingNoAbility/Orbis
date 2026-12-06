import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/scannable_qr_code.dart';
import 'package:orbis/src/rust/models.dart';

/// Displays a real cross-device Share dialog:
/// - Resolves OpenList signed direct link (`raw_url`) with scannable QR code.
/// - Warns clearly on WebDAV links that credentials are required.
/// - Offers Android native Share Sheet (`ACTION_SEND`) for link or cached file.
/// - Separates the secondary local loopback proxy stream link clearly.
Future<void> showOrbisShareDialog({
  required BuildContext context,
  required WidgetRef ref,
  required String serverId,
  required FileEntry entry,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _OrbisShareDialog(serverId: serverId, entry: entry),
  );
}

class _OrbisShareDialog extends ConsumerStatefulWidget {
  const _OrbisShareDialog({required this.serverId, required this.entry});

  final String serverId;
  final FileEntry entry;

  @override
  ConsumerState<_OrbisShareDialog> createState() => _OrbisShareDialogState();
}

class _OrbisShareDialogState extends ConsumerState<_OrbisShareDialog> {
  ShareLinkInfo? _info;
  String? _error;
  bool _loading = true;
  bool _sharingFile = false;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  Future<void> _resolve() async {
    try {
      final info = await ref
          .read(coreRepositoryProvider)
          .resolveShareLink(serverId: widget.serverId, path: widget.entry.path);
      if (!mounted) return;
      setState(() {
        _info = info;
        _loading = false;
      });
    } catch (err) {
      if (!mounted) return;
      final strings = ref.read(appStringsProvider);
      final serverType = ref.read(activeServerProvider)?.serverType;
      setState(() {
        _error = formatCoreError(err, strings, serverType: serverType);
        _loading = false;
      });
    }
  }

  Future<void> _copy(String url, String toast) async {
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(toast)));
  }

  Future<void> _shareFileNative() async {
    if (_sharingFile) return;
    final strings = ref.read(appStringsProvider);
    setState(() => _sharingFile = true);
    try {
      final localPath = await NativeFileBridge.cacheViaTransferQueue(
        ref: ref,
        serverId: widget.serverId,
        entry: widget.entry,
      );
      final ok = await NativeFileBridge.shareFile(localPath: localPath);
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              strings.isZh ? '无法拉起系统分享面板' : 'Could not open system share sheet',
            ),
          ),
        );
      }
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(formatCoreError(err, strings))));
      }
    } finally {
      if (mounted) setState(() => _sharingFile = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appStringsProvider);
    final isAndroid = !kIsWeb && Platform.isAndroid;

    return AlertDialog(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusXl),
      ),
      title: Row(
        children: [
          FileTypeBadge(fileType: widget.entry.fileType, size: 28),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  strings.isZh ? '分享文件' : 'Share File',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  widget.entry.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 360,
        child: _loading
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 32),
                child: Center(child: CircularProgressIndicator()),
              )
            : _error != null
            ? Text(_error!, style: TextStyle(color: scheme.error))
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_info!.isDirect && _info!.url.length <= 1200)
                      Center(
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: ScannableQrCode(data: _info!.url, size: 168),
                        ),
                      ),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest.withValues(
                          alpha: 0.45,
                        ),
                        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                        border: Border.all(
                          color: scheme.outlineVariant.withValues(alpha: 0.4),
                        ),
                      ),
                      child: SelectableText(
                        _info!.url,
                        maxLines: 3,
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color:
                            (_info!.requiresAuth
                                    ? scheme.errorContainer
                                    : scheme.primaryContainer)
                                .withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            _info!.requiresAuth
                                ? Icons.lock_outline_rounded
                                : Icons.verified_outlined,
                            size: 16,
                            color: _info!.requiresAuth
                                ? scheme.onErrorContainer
                                : scheme.onPrimaryContainer,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _info!.requiresAuth
                                  ? (strings.isZh
                                        ? 'WebDAV 链接访问需要账号密码认证，请勿直接外发给未授权他人。'
                                        : 'WebDAV links require server credentials and are not anonymous.')
                                  : (strings.isZh
                                        ? 'OpenList 带签名免登录直链，可在其他设备浏览器或下载器直接打开（请妥善控制传播范围）。'
                                        : 'OpenList signed direct link — works across devices without login. Share responsibly.'),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: _info!.requiresAuth
                                    ? scheme.onErrorContainer
                                    : scheme.onPrimaryContainer,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          onPressed: () => _copy(
                            _info!.url,
                            strings.isZh
                                ? '已复制分享直链'
                                : 'Copied shareable direct link',
                          ),
                          icon: const Icon(Icons.copy_rounded, size: 16),
                          label: Text(
                            strings.isZh ? '复制分享直链' : 'Copy Direct Link',
                          ),
                        ),
                        if (isAndroid)
                          OutlinedButton.icon(
                            onPressed: () => NativeFileBridge.shareText(
                              text: _info!.url,
                              subject: widget.entry.name,
                            ),
                            icon: const Icon(Icons.share_rounded, size: 16),
                            label: Text(strings.isZh ? '系统分享链接' : 'Share Link'),
                          ),
                        if (isAndroid)
                          OutlinedButton.icon(
                            onPressed: _sharingFile ? null : _shareFileNative,
                            icon: _sharingFile
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(
                                    Icons.attach_file_rounded,
                                    size: 16,
                                  ),
                            label: Text(
                              strings.isZh ? '下载并分享文件' : 'Share File',
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(strings.isZh ? '关闭' : 'Close'),
        ),
      ],
    );
  }
}
