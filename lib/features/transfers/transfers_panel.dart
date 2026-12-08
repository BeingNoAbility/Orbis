import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/offline_download_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/features/transfers/offline_download_dialog.dart';
import 'package:orbis/src/rust/models.dart';

/// Human-readable localized label of a transfer status.
String transferStatusLabel(TransferStatus status, {AppStrings? strings}) {
  final l10n = (strings ?? const AppStrings(AppLanguage.en)).l10n;
  return switch (status) {
    TransferStatus.pending => l10n.pending,
    TransferStatus.running => l10n.running3,
    TransferStatus.paused => l10n.paused,
    TransferStatus.completed => l10n.completed,
    TransferStatus.failed => l10n.failed,
    TransferStatus.cancelled => l10n.cancelled,
  };
}

/// Formats remaining transfer time into a concise human string (`42s`, `3m 12s`).
String formatTransferEta(int remainingBytes, int speedBps, {bool isZh = true}) {
  if (remainingBytes <= 0 || speedBps <= 0) return '';
  final secs = (remainingBytes / speedBps).ceil();
  if (secs < 60) return AppStrings.l10nFor(isZh).sLeft(secs);
  final mins = secs ~/ 60;
  final remS = secs % 60;
  if (mins < 60) {
    return AppStrings.l10nFor(isZh).mSLeft(mins, remS);
  }
  final hrs = mins ~/ 60;
  final remM = mins % 60;
  return AppStrings.l10nFor(isZh).hMLeft(hrs, remM);
}

/// Colour of the status badge calibrated to >= 4.5:1 contrast on both themes,
/// including when rendered inside tinted status pills.
Color transferStatusColor(TransferStatus status, ColorScheme scheme) {
  final isDark = scheme.brightness == Brightness.dark;
  return switch (status) {
    TransferStatus.pending =>
      isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569),
    TransferStatus.running =>
      isDark ? const Color(0xFF2DD4BF) : const Color(0xFF0D5E58),
    TransferStatus.paused =>
      isDark ? const Color(0xFFFBBF24) : const Color(0xFF92400E),
    TransferStatus.completed =>
      isDark ? const Color(0xFF34D399) : const Color(0xFF065F46),
    TransferStatus.failed => scheme.error,
    TransferStatus.cancelled =>
      isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569),
  };
}

/// The transfer queue: segmented between Local Transfers (downloads/uploads/
/// relays with live speed & ETA) and OpenList Cloud Offline Downloads.
class TransfersPanel extends ConsumerWidget {
  /// Creates the panel.
  const TransfersPanel({
    this.compact = false,
    this.showHeader = true,
    super.key,
  });

  /// Tighter padding for the Desktop right drawer.
  final bool compact;

  /// Set `false` when the parent AppBar already displays the Transfers title
  /// and toolbar actions (e.g. Mobile Transfers tab) to prevent duplicate headers.
  final bool showHeader;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appStringsProvider);
    final activeServer = ref.watch(activeServerProvider);
    final perms = ref.watch(activeServerPermissionsProvider);
    final offlineTools = ref.watch(activeOfflineToolsProvider);
    final isOpenList = activeServer?.serverType == ServerType.openList;
    final activeTab = ref.watch(transfersPanelTabProvider);
    final transfers = ref.watch(transferListProvider);
    final offlineTasks = ref.watch(offlineTasksProvider);
    final localCount = transfers.value?.length ?? 0;
    final offlineCount = offlineTasks.value?.length ?? 0;
    final hasClearableLocal = (transfers.value ?? const <TransferTask>[]).any(
      (t) => t.status.isTerminal,
    );
    final hasClearableOffline =
        (offlineTasks.value ?? const <OfflineDownloadTask>[]).any(
          (t) => !isOfflineTaskActive(t.state),
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showHeader)
          Padding(
            padding: EdgeInsets.fromLTRB(14, compact ? 10 : 14, 8, 6),
            child: Row(
              children: [
                Icon(Icons.swap_vert_rounded, size: 18, color: scheme.primary),
                const SizedBox(width: 7),
                Text(
                  strings.transfers,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                if (activeTab == 1 &&
                    isOpenList &&
                    offlineTools.isNotEmpty &&
                    perms.canOfflineDl)
                  IconButton(
                    tooltip: strings.l10n.addCloudOfflineDownload,
                    visualDensity: VisualDensity.compact,
                    onPressed: () => showOfflineDownloadDialog(
                      context: context,
                      ref: ref,
                      targetPath: ref.read(browserProvider).path,
                    ),
                    icon: const Icon(Icons.add_link_rounded, size: 18),
                  ),
                IconButton(
                  tooltip: strings.l10n.clearFinishedTasks,
                  visualDensity: VisualDensity.compact,
                  onPressed: activeTab == 0
                      ? (hasClearableLocal
                            ? () => ref
                                  .read(transferListProvider.notifier)
                                  .clearCompleted()
                            : null)
                      : (hasClearableOffline
                            ? () => ref
                                  .read(offlineTasksProvider.notifier)
                                  .clearDone()
                            : null),
                  icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                ),
                IconButton(
                  tooltip: strings.refresh,
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    if (activeTab == 0) {
                      ref.read(transferListProvider.notifier).reload();
                    } else {
                      ref.read(offlineTasksProvider.notifier).reload();
                    }
                  },
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                ),
              ],
            ),
          ),
        if (isOpenList)
          Padding(
            padding: EdgeInsets.fromLTRB(12, showHeader ? 2 : 10, 12, 10),
            child: OrbisSegmentedPill<int>(
              compact: compact,
              selected: activeTab,
              options: <OrbisSegmentOption<int>>[
                OrbisSegmentOption<int>(
                  value: 0,
                  icon: Icons.swap_vert_rounded,
                  label: localCount > 0
                      ? '${strings.l10n.local3} ($localCount)'
                      : (strings.l10n.local3),
                ),
                OrbisSegmentOption<int>(
                  value: 1,
                  icon: Icons.cloud_download_outlined,
                  label: offlineCount > 0
                      ? '${strings.l10n.offline} ($offlineCount)'
                      : (strings.l10n.cloudOffline),
                ),
              ],
              onChanged: (tab) =>
                  ref.read(transfersPanelTabProvider.notifier).select(tab),
            ),
          ),
        if (showHeader || isOpenList) const Divider(height: 1),
        Expanded(
          child: activeTab == 1 && isOpenList
              ? _OfflineTasksList(
                  tasksAsync: offlineTasks,
                  hasTools: offlineTools.isNotEmpty,
                  canOfflineDl: perms.canOfflineDl,
                  scheme: scheme,
                )
              : transfers.when(
                  loading: () =>
                      const Center(child: CircularProgressIndicator()),
                  error: (error, _) => Center(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        formatCoreError(error, strings),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                  data: (tasks) {
                    if (tasks.isEmpty) {
                      return Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 52,
                                height: 52,
                                decoration: BoxDecoration(
                                  color: scheme.primary.withValues(alpha: 0.12),
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  Icons.swap_vert_rounded,
                                  size: 26,
                                  color: scheme.primary,
                                ),
                              ),
                              const SizedBox(height: 12),
                              Text(
                                strings.l10n.noTransfersYet,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                strings.l10n.downloadsUploadsAndCrossSite,
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }
                    return ListView.separated(
                      padding: const EdgeInsets.fromLTRB(10, 10, 10, 14),
                      itemCount: tasks.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (context, index) {
                        return _TransferTile(task: tasks[index]);
                      },
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _OfflineTasksList extends ConsumerWidget {
  const _OfflineTasksList({
    required this.tasksAsync,
    required this.hasTools,
    required this.canOfflineDl,
    required this.scheme,
  });

  final AsyncValue<List<OfflineDownloadTask>> tasksAsync;
  final bool hasTools;
  final bool canOfflineDl;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    final theme = Theme.of(context);
    return tasksAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (err, _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            formatCoreError(err, strings),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
          ),
        ),
      ),
      data: (tasks) {
        if (tasks.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 52,
                    height: 52,
                    decoration: BoxDecoration(
                      color: scheme.primary.withValues(alpha: 0.12),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.cloud_download_outlined,
                      size: 26,
                      color: scheme.primary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    !hasTools
                        ? (strings.l10n.noOfflineDownloadToolsConfigured)
                        : !canOfflineDl
                        ? (strings.l10n.accountLacksOfflineDownloadPermission)
                        : (strings.l10n.noCloudOfflineTasksYet),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  if (hasTools && canOfflineDl) ...[
                    const SizedBox(height: 14),
                    FilledButton.tonalIcon(
                      onPressed: () => showOfflineDownloadDialog(
                        context: context,
                        ref: ref,
                        targetPath: ref.read(browserProvider).path,
                      ),
                      icon: const Icon(Icons.add_link_rounded, size: 16),
                      label: Text(strings.l10n.newOfflineTask),
                    ),
                  ],
                ],
              ),
            ),
          );
        }
        return ListView.separated(
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 14),
          itemCount: tasks.length,
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (context, index) => _OfflineTaskTile(task: tasks[index]),
        );
      },
    );
  }
}

class _OfflineTaskTile extends ConsumerWidget {
  const _OfflineTaskTile({required this.task});

  final OfflineDownloadTask task;

  String _stateLabel(AppStrings strings) {
    if (isOfflineTaskSucceeded(task.state)) {
      return strings.l10n.completed;
    }
    if (isOfflineTaskFailed(task.state)) {
      return strings.l10n.failed;
    }
    if (task.state == 4) {
      return strings.l10n.canceled;
    }
    if (task.state == 1) {
      return strings.l10n.running4;
    }
    if (task.state == 8 || task.state == 9) {
      return strings.l10n.retrying;
    }
    return strings.l10n.pending;
  }

  Color _stateColor(ColorScheme scheme) {
    final isDark = scheme.brightness == Brightness.dark;
    if (isOfflineTaskSucceeded(task.state)) {
      return isDark ? const Color(0xFF34D399) : const Color(0xFF065F46);
    }
    if (isOfflineTaskFailed(task.state)) return scheme.error;
    if (task.state == 4) {
      return isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569);
    }
    if (task.state == 1) {
      return isDark ? const Color(0xFF2DD4BF) : const Color(0xFF0D5E58);
    }
    return isDark ? const Color(0xFFFBBF24) : const Color(0xFF92400E);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appStringsProvider);
    final succeeded = isOfflineTaskSucceeded(task.state);
    final active = isOfflineTaskActive(task.state);
    final failed = isOfflineTaskFailed(task.state);
    // OpenList leaves progress at 0 when total_bytes == -1 even after state == 2.
    final normalizedProgress = succeeded
        ? 1.0
        : (task.progress / 100.0).clamp(0.0, 1.0);
    final badgeColor = _stateColor(scheme);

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
          Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  Icons.cloud_download_outlined,
                  size: 16,
                  color: scheme.primary,
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  task.name.isEmpty ? task.id : task.name,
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
                  color: badgeColor.withValues(
                    alpha: scheme.brightness == Brightness.dark ? 0.16 : 0.09,
                  ),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  _stateLabel(strings),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: badgeColor,
                    fontWeight: FontWeight.w700,
                    fontSize: 11,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    value: active && task.totalBytes <= 0 && task.progress <= 0
                        ? null
                        : normalizedProgress,
                    minHeight: 5,
                    color: badgeColor,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${(normalizedProgress * 100).round()}%',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  task.status.isNotEmpty
                      ? task.status
                      : (task.totalBytes > 0
                            ? formatFileSize(task.totalBytes)
                            : '—'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              if (active)
                _CompactCardAction(
                  tooltip: strings.cancel,
                  icon: Icons.close_rounded,
                  onPressed: () =>
                      ref.read(offlineTasksProvider.notifier).cancel(task.id),
                ),
              if (failed)
                _CompactCardAction(
                  tooltip: strings.l10n.retry,
                  icon: Icons.refresh_rounded,
                  onPressed: () =>
                      ref.read(offlineTasksProvider.notifier).retry(task.id),
                ),
              if (!active)
                _CompactCardAction(
                  tooltip: strings.l10n.remove,
                  icon: Icons.delete_outline_rounded,
                  color: scheme.error,
                  onPressed: () =>
                      ref.read(offlineTasksProvider.notifier).delete(task.id),
                ),
            ],
          ),
          if (task.error.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                task.error.trim(),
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

class _TransferTile extends ConsumerWidget {
  const _TransferTile({required this.task});

  final TransferTask task;

  Future<void> _handleMenuAction(
    BuildContext context,
    WidgetRef ref,
    String action,
  ) async {
    final strings = ref.read(appStringsProvider);
    switch (action) {
      case 'open_file':
        final ok = await NativeFileBridge.openWithNativeApp(task.localPath);
        if (!ok && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(strings.l10n.couldNotOpen(task.localPath))),
          );
        }
      case 'reveal_folder':
        final ok = await NativeFileBridge.revealInFileManager(task.localPath);
        if (!ok && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(strings.l10n.location(task.localPath))),
          );
        }
      case 'remove':
        await ref.read(transferListProvider.notifier).remove(task.id);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appStringsProvider);
    final speedBps = ref.watch(
      transferSpeedsProvider.select((speeds) => speeds[task.id] ?? 0),
    );
    final total = task.totalBytes;
    final progress = total > 0
        ? (task.transferredBytes / total).clamp(0.0, 1.0)
        : (task.status == TransferStatus.completed ? 1.0 : 0.0);
    final canPause =
        task.status == TransferStatus.running ||
        task.status == TransferStatus.pending;
    final canResume =
        task.status == TransferStatus.paused ||
        task.status == TransferStatus.failed;
    final cancellable = !task.status.isTerminal;
    final hasLocalFile = task.localPath.trim().isNotEmpty;
    final speedLabel = task.status == TransferStatus.running && speedBps > 0
        ? '${formatFileSize(speedBps)}/s'
        : '';
    final etaLabel =
        task.status == TransferStatus.running && speedBps > 0 && total > 0
        ? formatTransferEta(
            total - task.transferredBytes,
            speedBps,
            isZh: strings.isZh,
          )
        : '';
    final statusColor = transferStatusColor(task.status, scheme);
    final dirColor = switch (task.direction) {
      TransferDirection.download => scheme.primary,
      TransferDirection.upload => const Color(0xFF14B8A6),
      TransferDirection.relay => const Color(0xFF8B5CF6),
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
          // Row 1: direction squircle + full filename + status pill
          Row(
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
          ),
          const SizedBox(height: 8),
          // Row 2: sleek rounded progress bar + aligned tabular percentage
          Row(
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
          ),
          const SizedBox(height: 6),
          // Row 3: progress metadata + neatly aligned compact action buttons
          Row(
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
                _CompactCardAction(
                  tooltip: strings.l10n.pause,
                  icon: Icons.pause_rounded,
                  onPressed: () =>
                      ref.read(transferListProvider.notifier).pause(task.id),
                ),
              if (canResume)
                _CompactCardAction(
                  tooltip: task.status == TransferStatus.failed
                      ? (strings.l10n.retry)
                      : (strings.l10n.resume),
                  icon: task.status == TransferStatus.failed
                      ? Icons.refresh_rounded
                      : Icons.play_arrow_rounded,
                  onPressed: () =>
                      ref.read(transferListProvider.notifier).resume(task.id),
                ),
              if (cancellable)
                _CompactCardAction(
                  tooltip: strings.cancel,
                  icon: Icons.close_rounded,
                  onPressed: () =>
                      ref.read(transferListProvider.notifier).cancel(task.id),
                ),
              Builder(
                builder: (btnCtx) => _CompactCardAction(
                  tooltip: strings.l10n.moreActions,
                  icon: Icons.more_horiz_rounded,
                  onPressed: () async {
                    final box = btnCtx.findRenderObject() as RenderBox?;
                    final anchor = box != null
                        ? box.localToGlobal(
                            Offset(box.size.width, box.size.height + 4),
                          )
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
                              label: strings.l10n.openWithSystemApp,
                              icon: Icons.open_in_new_rounded,
                            ),
                          ),
                        if (hasLocalFile)
                          OrbisMenuAction(
                            OrbisMenuItem(
                              id: 'reveal_folder',
                              label: strings.l10n.showInFolder,
                              icon: Icons.folder_open_rounded,
                            ),
                          ),
                        if (hasLocalFile) const OrbisMenuDivider(),
                        OrbisMenuAction(
                          OrbisMenuItem(
                            id: 'remove',
                            label: strings.l10n.removeRecord,
                            icon: Icons.delete_outline_rounded,
                            destructive: true,
                          ),
                        ),
                      ],
                    );
                    if (picked != null && context.mounted) {
                      await _handleMenuAction(context, ref, picked);
                    }
                  },
                ),
              ),
            ],
          ),
          if (task.errorMessage != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                formatCoreError(task.errorMessage!, strings),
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

class _CompactCardAction extends StatelessWidget {
  const _CompactCardAction({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.color,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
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
