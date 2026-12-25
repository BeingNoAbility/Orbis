import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Executes a transfer queue mutation and surfaces any failure via SnackBar.
Future<void> runTransferAction(
  BuildContext context,
  AppLocalizations strings,
  Future<void> Function() action,
) async {
  try {
    await action();
  } on Object catch (error) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(formatCoreError(error, strings))));
  }
}

/// Human-readable localized label of a transfer status.
String transferStatusLabel(TransferStatus status, {AppLocalizations? strings}) {
  final l10n = strings ?? l10nForLocale(const Locale('en'));
  return switch (status) {
    TransferStatus.pending => l10n.pending,
    TransferStatus.running => l10n.transferStatusRunning,
    TransferStatus.paused => l10n.paused,
    TransferStatus.completed => l10n.completed,
    TransferStatus.failed => l10n.failed,
    TransferStatus.cancelled => l10n.cancelled,
  };
}

/// Formats remaining transfer time into a concise human string (`42s`, `3m 12s`).
String formatTransferEta(
  int remainingBytes,
  int speedBps, {
  required AppLocalizations l10n,
}) {
  if (remainingBytes <= 0 || speedBps <= 0) return '';
  final secs = (remainingBytes / speedBps).ceil();
  if (secs < 60) return l10n.sLeft(secs);
  final mins = secs ~/ 60;
  final remS = secs % 60;
  if (mins < 60) {
    return l10n.mSLeft(mins, remS);
  }
  final hrs = mins ~/ 60;
  final remM = mins % 60;
  return l10n.hMLeft(hrs, remM);
}

/// Colour of the status badge calibrated to >= 4.5:1 contrast on both themes,
/// including when rendered inside tinted status pills.
Color transferStatusColor(TransferStatus status, ColorScheme scheme) {
  final isDark = scheme.brightness == Brightness.dark;
  return switch (status) {
    TransferStatus.pending =>
      isDark ? TvPalette.textMuted : MicaPalette.lightOnSurfaceVariant,
    TransferStatus.running =>
      isDark
          ? OrbisPalettes.tealLight
          : Color.lerp(OrbisPalettes.tealAccent, Colors.black, 0.50)!,
    TransferStatus.paused =>
      isDark
          ? OrbisPalettes.warningDark
          : Color.lerp(OrbisPalettes.warningLight, Colors.black, 0.18)!,
    TransferStatus.completed =>
      isDark
          ? OrbisPalettes.successDark
          : Color.lerp(OrbisPalettes.successLight, Colors.black, 0.18)!,
    TransferStatus.failed => scheme.error,
    TransferStatus.cancelled =>
      isDark ? TvPalette.textMuted : MicaPalette.lightOnSurfaceVariant,
  };
}

/// Card widget rendering a single local transfer task (download, upload, relay).
class TransferTaskTile extends ConsumerWidget {
  /// Creates the transfer task tile.
  const TransferTaskTile({required this.task, super.key});

  /// Transfer task rendered by this tile.
  final TransferTask task;

  Future<void> _handleMenuAction(
    BuildContext context,
    WidgetRef ref,
    String action,
  ) async {
    final strings = ref.read(appLocalizationsProvider);
    switch (action) {
      case 'open_file':
        final ok = await NativeFileBridge.openWithNativeApp(task.localPath);
        if (!ok && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(strings.couldNotOpen(task.localPath))),
          );
        }
      case 'reveal_folder':
        final ok = await NativeFileBridge.revealInFileManager(task.localPath);
        if (!ok && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(strings.location(task.localPath))),
          );
        }
      case 'remove':
        await runTransferAction(
          context,
          strings,
          () => ref.read(transferListProvider.notifier).remove(task.id),
        );
    }
  }

  Future<void> _showMoreMenu(
    BuildContext context,
    BuildContext buttonContext,
    WidgetRef ref,
    AppLocalizations strings,
    bool hasLocalFile,
  ) async {
    final box = buttonContext.findRenderObject() as RenderBox?;
    final anchor = box != null
        ? box.localToGlobal(Offset(box.size.width, box.size.height + 4))
        : const Offset(200, 200);
    final picked = await showOrbisFrostedMenu(
      context: context,
      anchorPosition: anchor,
      alignRight: true,
      minWidth: 176,
      maxWidth: 224,
      entries: <OrbisMenuEntry>[
        if (hasLocalFile)
          OrbisMenuAction(
            OrbisMenuItem(
              id: 'open_file',
              label: strings.openWithSystemApp,
              icon: Icons.open_in_new_rounded,
            ),
          ),
        if (hasLocalFile)
          OrbisMenuAction(
            OrbisMenuItem(
              id: 'reveal_folder',
              label: strings.showInFolder,
              icon: Icons.folder_open_rounded,
            ),
          ),
        if (hasLocalFile) const OrbisMenuDivider(),
        OrbisMenuAction(
          OrbisMenuItem(
            id: 'remove',
            label: strings.removeRecord,
            icon: Icons.delete_outline_rounded,
            destructive: true,
          ),
        ),
      ],
    );
    if (picked != null && context.mounted) {
      await _handleMenuAction(context, ref, picked);
    }
  }

  Widget _buildHeaderRow({
    required ThemeData theme,
    required ColorScheme scheme,
    required AppLocalizations strings,
    required Color statusColor,
    required Color dirColor,
  }) {
    return Row(
      children: [
        Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: dirColor.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(
            switch (task.direction) {
              TransferDirection.download => Icons.download_rounded,
              TransferDirection.upload => Icons.upload_rounded,
              TransferDirection.relay => Icons.swap_horiz_rounded,
            },
            size: 16,
            color: dirColor,
          ),
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Text(
            task.fileName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(width: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: statusColor.withValues(
              alpha: scheme.brightness == Brightness.dark ? 0.16 : 0.09,
            ),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            transferStatusLabel(task.status, strings: strings),
            style: theme.textTheme.labelSmall?.copyWith(
              color: statusColor,
              fontWeight: FontWeight.w700,
              fontSize: 11,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildProgressRow({
    required ThemeData theme,
    required ColorScheme scheme,
    required double progress,
    required Color statusColor,
  }) {
    return Row(
      children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 5,
              color: statusColor,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          '${(progress * 100).toStringAsFixed(0)}%',
          style: theme.textTheme.labelSmall?.copyWith(
            color: scheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

  Widget _buildFooterRow(
    BuildContext context,
    WidgetRef ref, {
    required ThemeData theme,
    required ColorScheme scheme,
    required AppLocalizations strings,
    required int total,
    required String speedLabel,
    required String etaLabel,
  }) {
    final canPause =
        task.status == TransferStatus.running ||
        task.status == TransferStatus.pending;
    final canResume =
        task.status == TransferStatus.paused ||
        task.status == TransferStatus.failed;
    final cancellable = !task.status.isTerminal;
    final hasLocalFile = task.localPath.trim().isNotEmpty;

    return Row(
      children: [
        Expanded(
          child: Text(
            '${formatFileSize(task.transferredBytes)} / '
            '${total > 0 ? formatFileSize(total) : '—'}'
            '${speedLabel.isNotEmpty ? ' · $speedLabel' : ''}'
            '${etaLabel.isNotEmpty ? ' · $etaLabel' : ''}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(width: 4),
        if (canPause)
          CompactTransferCardAction(
            tooltip: strings.pause,
            icon: Icons.pause_rounded,
            onPressed: () => unawaited(
              runTransferAction(
                context,
                strings,
                () => ref.read(transferListProvider.notifier).pause(task.id),
              ),
            ),
          ),
        if (canResume)
          CompactTransferCardAction(
            tooltip: task.status == TransferStatus.failed
                ? strings.retry
                : strings.resume,
            icon: task.status == TransferStatus.failed
                ? Icons.refresh_rounded
                : Icons.play_arrow_rounded,
            onPressed: () => unawaited(
              runTransferAction(
                context,
                strings,
                () => ref.read(transferListProvider.notifier).resume(task.id),
              ),
            ),
          ),
        if (cancellable)
          CompactTransferCardAction(
            tooltip: strings.cancel,
            icon: Icons.close_rounded,
            onPressed: () => unawaited(
              runTransferAction(
                context,
                strings,
                () => ref.read(transferListProvider.notifier).cancel(task.id),
              ),
            ),
          ),
        Builder(
          builder: (btnCtx) => CompactTransferCardAction(
            tooltip: strings.moreActions,
            icon: Icons.more_horiz_rounded,
            onPressed: () => unawaited(
              _showMoreMenu(context, btnCtx, ref, strings, hasLocalFile),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appLocalizationsProvider);
    final speedBps = ref.watch(
      transferSpeedsProvider.select((speeds) => speeds[task.id] ?? 0),
    );
    final total = task.totalBytes;
    final progress = total > 0
        ? (task.transferredBytes / total).clamp(0.0, 1.0)
        : (task.status == TransferStatus.completed ? 1.0 : 0.0);
    final speedLabel = task.status == TransferStatus.running && speedBps > 0
        ? '${formatFileSize(speedBps)}/s'
        : '';
    final etaLabel =
        task.status == TransferStatus.running && speedBps > 0 && total > 0
        ? formatTransferEta(
            total - task.transferredBytes,
            speedBps,
            l10n: strings,
          )
        : '';
    final statusColor = transferStatusColor(task.status, scheme);
    final isDark = scheme.brightness == Brightness.dark;
    final dirColor = switch (task.direction) {
      TransferDirection.download => scheme.primary,
      TransferDirection.upload =>
        isDark ? OrbisPalettes.tealLight : OrbisPalettes.tealAccent,
      TransferDirection.relay =>
        isDark ? OrbisPalettes.violetAccent : scheme.tertiary,
    };

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      decoration: BoxDecoration(
        color: AppTheme.panelSurface(context),
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        border: Border.all(color: AppTheme.hairline(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeaderRow(
            theme: theme,
            scheme: scheme,
            strings: strings,
            statusColor: statusColor,
            dirColor: dirColor,
          ),
          const SizedBox(height: 8),
          _buildProgressRow(
            theme: theme,
            scheme: scheme,
            progress: progress,
            statusColor: statusColor,
          ),
          const SizedBox(height: 6),
          _buildFooterRow(
            context,
            ref,
            theme: theme,
            scheme: scheme,
            strings: strings,
            total: total,
            speedLabel: speedLabel,
            etaLabel: etaLabel,
          ),
          if (task.errorCode != null || task.errorMessage != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                formatTransferError(
                  errorCode: task.errorCode,
                  errorMessage: task.errorMessage,
                  l10n: strings,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.error,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Accessible icon button calibrated for dense transfer cards (48dp on touch).
class CompactTransferCardAction extends StatelessWidget {
  /// Creates a compact transfer card action button.
  const CompactTransferCardAction({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.color,
    super.key,
  });

  /// Tooltip and semantic button label.
  final String tooltip;

  /// Action icon.
  final IconData icon;

  /// Tap callback.
  final VoidCallback onPressed;

  /// Optional tint override.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final platform = Theme.of(context).platform;
    final isTouch =
        platform == TargetPlatform.android || platform == TargetPlatform.iOS;
    final side = isTouch ? 48.0 : 34.0;
    return Semantics(
      button: true,
      label: tooltip,
      excludeSemantics: true,
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onPressed,
          child: SizedBox(
            width: side,
            height: side,
            child: Icon(
              icon,
              size: isTouch ? 18 : 16,
              color: color ?? scheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}
