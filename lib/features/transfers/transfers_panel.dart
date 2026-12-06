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
import 'package:orbis/features/transfers/offline_download_dialog.dart';
import 'package:orbis/src/rust/models.dart';

/// Human-readable localized label of a transfer status.
String transferStatusLabel(TransferStatus status, {AppStrings? strings}) {
  final isZh = strings?.isZh ?? false;
  return switch (status) {
    TransferStatus.pending => isZh ? '等待中' : 'Pending',
    TransferStatus.running => isZh ? '传输中' : 'Running',
    TransferStatus.paused => isZh ? '已暂停' : 'Paused',
    TransferStatus.completed => isZh ? '已完成' : 'Completed',
    TransferStatus.failed => isZh ? '失败' : 'Failed',
    TransferStatus.cancelled => isZh ? '已取消' : 'Cancelled',
  };
}

/// Formats remaining transfer time into a concise human string (`42s`, `3m 12s`).
String formatTransferEta(int remainingBytes, int speedBps, {bool isZh = true}) {
  if (remainingBytes <= 0 || speedBps <= 0) return '';
  final secs = (remainingBytes / speedBps).ceil();
  if (secs < 60) return isZh ? '剩余 $secs秒' : '${secs}s left';
  final mins = secs ~/ 60;
  final remS = secs % 60;
  if (mins < 60) {
    return isZh ? '剩余 $mins分$remS秒' : '${mins}m ${remS}s left';
  }
  final hrs = mins ~/ 60;
  final remM = mins % 60;
  return isZh ? '剩余 $hrs小时$remM分' : '${hrs}h ${remM}m left';
}

/// Colour of the status badge.
Color transferStatusColor(TransferStatus status, ColorScheme scheme) {
  return switch (status) {
    TransferStatus.pending => scheme.outline,
    TransferStatus.running => const Color(0xFF2F9E8F),
    TransferStatus.paused => const Color(0xFFE0A93B),
    TransferStatus.completed => const Color(0xFF4FAE8B),
    TransferStatus.failed => scheme.error,
    TransferStatus.cancelled => scheme.outline,
  };
}

/// The transfer queue: segmented between Local Transfers (downloads/uploads/
/// relays with live speed & ETA) and OpenList Cloud Offline Downloads.
class TransfersPanel extends ConsumerWidget {
  /// Creates the panel.
  const TransfersPanel({this.compact = false, super.key});

  /// Drops the header padding (used inside the desktop drawer).
  final bool compact;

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
        Padding(
          padding: EdgeInsets.fromLTRB(12, compact ? 8 : 12, 8, 4),
          child: Row(
            children: [
              Text(
                strings.transfers,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              if (activeTab == 1 &&
                  isOpenList &&
                  offlineTools.isNotEmpty &&
                  perms.canOfflineDl)
                IconButton(
                  tooltip: strings.isZh
                      ? '添加云端离线下载'
                      : 'Add Cloud Offline Download',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => showOfflineDownloadDialog(
                    context: context,
                    ref: ref,
                    targetPath: ref.read(browserProvider).path,
                  ),
                  icon: const Icon(Icons.add_link_rounded, size: 18),
                ),
              IconButton(
                tooltip: strings.isZh ? '清空已完成记录' : 'Clear finished tasks',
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
                icon: const Icon(Icons.refresh, size: 18),
              ),
            ],
          ),
        ),
        if (isOpenList)
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
            child: SegmentedButton<int>(
              showSelectedIcon: false,
              style: ButtonStyle(
                visualDensity: VisualDensity.compact,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                textStyle: WidgetStatePropertyAll(theme.textTheme.labelSmall),
              ),
              segments: <ButtonSegment<int>>[
                ButtonSegment<int>(
                  value: 0,
                  label: Text(strings.isZh ? '本地传输' : 'Local'),
                ),
                ButtonSegment<int>(
                  value: 1,
                  label: Text(strings.isZh ? '云端离线' : 'Cloud Offline'),
                ),
              ],
              selected: <int>{activeTab},
              onSelectionChanged: (set) {
                if (set.isNotEmpty) {
                  ref
                      .read(transfersPanelTabProvider.notifier)
                      .select(set.first);
                }
              },
            ),
          ),
        const Divider(height: 1),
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
                        child: Text(
                          strings.isZh ? '暂无传输任务' : 'No transfers yet',
                        ),
                      );
                    }
                    return ListView.separated(
                      itemCount: tasks.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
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
              padding: const EdgeInsets.all(18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.cloud_download_outlined,
                    size: 36,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    !hasTools
                        ? (strings.isZh
                              ? '当前 OpenList 未配置离线下载工具'
                              : 'No offline download tools configured')
                        : !canOfflineDl
                        ? (strings.isZh
                              ? '当前账号无离线下载权限'
                              : 'Account lacks offline download permission')
                        : (strings.isZh
                              ? '暂无云端离线下载任务'
                              : 'No cloud offline tasks yet'),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  if (hasTools && canOfflineDl) ...[
                    const SizedBox(height: 12),
                    FilledButton.tonalIcon(
                      onPressed: () => showOfflineDownloadDialog(
                        context: context,
                        ref: ref,
                        targetPath: ref.read(browserProvider).path,
                      ),
                      icon: const Icon(Icons.add_link_rounded, size: 16),
                      label: Text(strings.isZh ? '新建离线任务' : 'New Offline Task'),
                    ),
                  ],
                ],
              ),
            ),
          );
        }
        return ListView.separated(
          itemCount: tasks.length,
          separatorBuilder: (_, _) => const Divider(height: 1),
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
      return strings.isZh ? '已完成' : 'Completed';
    }
    if (isOfflineTaskFailed(task.state)) {
      return strings.isZh ? '失败' : 'Failed';
    }
    if (task.state == 4) {
      return strings.isZh ? '已取消' : 'Canceled';
    }
    if (task.state == 1) {
      return strings.isZh ? '下载中' : 'Running';
    }
    if (task.state == 8 || task.state == 9) {
      return strings.isZh ? '重试中' : 'Retrying';
    }
    return strings.isZh ? '等待中' : 'Pending';
  }

  Color _stateColor(ColorScheme scheme) {
    if (isOfflineTaskSucceeded(task.state)) return const Color(0xFF4FAE8B);
    if (isOfflineTaskFailed(task.state)) return scheme.error;
    if (task.state == 4) return scheme.outline;
    if (task.state == 1) return const Color(0xFF2F9E8F);
    return const Color(0xFFE0A93B);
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

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.cloud_download_outlined,
                size: 16,
                color: scheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  task.name.isEmpty ? task.id : task.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                ),
                child: Text(
                  _stateLabel(strings),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: badgeColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (active)
                IconButton(
                  tooltip: strings.cancel,
                  visualDensity: VisualDensity.compact,
                  iconSize: 16,
                  onPressed: () =>
                      ref.read(offlineTasksProvider.notifier).cancel(task.id),
                  icon: const Icon(Icons.close),
                ),
              if (failed)
                IconButton(
                  tooltip: strings.isZh ? '重试' : 'Retry',
                  visualDensity: VisualDensity.compact,
                  iconSize: 16,
                  onPressed: () =>
                      ref.read(offlineTasksProvider.notifier).retry(task.id),
                  icon: const Icon(Icons.refresh_rounded),
                ),
              if (!active)
                IconButton(
                  tooltip: strings.isZh ? '删除记录' : 'Remove',
                  visualDensity: VisualDensity.compact,
                  iconSize: 16,
                  onPressed: () =>
                      ref.read(offlineTasksProvider.notifier).delete(task.id),
                  icon: Icon(Icons.delete_outline_rounded, color: scheme.error),
                ),
            ],
          ),
          const SizedBox(height: 6),
          LinearProgressIndicator(
            value: active && task.totalBytes <= 0 && task.progress <= 0
                ? null
                : normalizedProgress,
            minHeight: 4,
          ),
          const SizedBox(height: 4),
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
              Text(
                '${(normalizedProgress * 100).round()}%',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          if (task.error.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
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
            SnackBar(
              content: Text(
                strings.isZh
                    ? '无法调用系统应用打开：${task.localPath}'
                    : 'Could not open: ${task.localPath}',
              ),
            ),
          );
        }
      case 'reveal_folder':
        final ok = await NativeFileBridge.revealInFileManager(task.localPath);
        if (!ok && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                strings.isZh
                    ? '文件位置：${task.localPath}'
                    : 'Location: ${task.localPath}',
              ),
            ),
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
    final speedBps = ref.watch(transferSpeedsProvider)[task.id] ?? 0;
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

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                switch (task.direction) {
                  TransferDirection.download => Icons.download_outlined,
                  TransferDirection.upload => Icons.upload_outlined,
                  TransferDirection.relay => Icons.swap_horiz_rounded,
                },
                size: 16,
                color: task.direction == TransferDirection.relay
                    ? scheme.primary
                    : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  task.fileName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: transferStatusColor(
                    task.status,
                    scheme,
                  ).withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                ),
                child: Text(
                  transferStatusLabel(task.status, strings: strings),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: transferStatusColor(task.status, scheme),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (canPause)
                IconButton(
                  tooltip: strings.isZh ? '暂停' : 'Pause',
                  visualDensity: VisualDensity.compact,
                  iconSize: 16,
                  onPressed: () =>
                      ref.read(transferListProvider.notifier).pause(task.id),
                  icon: const Icon(Icons.pause),
                ),
              if (canResume)
                IconButton(
                  tooltip: task.status == TransferStatus.failed
                      ? (strings.isZh ? '重试' : 'Retry')
                      : (strings.isZh ? '继续' : 'Resume'),
                  visualDensity: VisualDensity.compact,
                  iconSize: 16,
                  onPressed: () =>
                      ref.read(transferListProvider.notifier).resume(task.id),
                  icon: Icon(
                    task.status == TransferStatus.failed
                        ? Icons.refresh_rounded
                        : Icons.play_arrow,
                  ),
                ),
              if (cancellable)
                IconButton(
                  tooltip: strings.cancel,
                  visualDensity: VisualDensity.compact,
                  iconSize: 16,
                  onPressed: () =>
                      ref.read(transferListProvider.notifier).cancel(task.id),
                  icon: const Icon(Icons.close),
                ),
              PopupMenuButton<String>(
                tooltip: strings.isZh ? '更多操作' : 'More actions',
                padding: EdgeInsets.zero,
                iconSize: 18,
                onSelected: (action) => _handleMenuAction(context, ref, action),
                itemBuilder: (_) => <PopupMenuEntry<String>>[
                  if (hasLocalFile)
                    PopupMenuItem<String>(
                      value: 'open_file',
                      child: Row(
                        children: [
                          const Icon(Icons.open_in_new_rounded, size: 16),
                          const SizedBox(width: 8),
                          Text(
                            strings.isZh ? '系统直接打开' : 'Open with System App',
                          ),
                        ],
                      ),
                    ),
                  if (hasLocalFile)
                    PopupMenuItem<String>(
                      value: 'reveal_folder',
                      child: Row(
                        children: [
                          const Icon(Icons.folder_open_rounded, size: 16),
                          const SizedBox(width: 8),
                          Text(strings.isZh ? '打开所在位置' : 'Show in Folder'),
                        ],
                      ),
                    ),
                  PopupMenuItem<String>(
                    value: 'remove',
                    child: Row(
                      children: [
                        Icon(
                          Icons.delete_outline_rounded,
                          size: 16,
                          color: scheme.error,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          strings.isZh ? '删除记录' : 'Remove Record',
                          style: TextStyle(color: scheme.error),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 6),
          LinearProgressIndicator(value: progress, minHeight: 4),
          const SizedBox(height: 4),
          Row(
            children: [
              Flexible(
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
              const SizedBox(width: 6),
              Text(
                '${(progress * 100).toStringAsFixed(0)}%',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          if (task.errorMessage != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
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
