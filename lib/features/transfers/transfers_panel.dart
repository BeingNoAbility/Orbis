import 'package:orbis/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/src/rust/models.dart';

/// Human-readable label of a transfer status.
String transferStatusLabel(TransferStatus status) {
  return switch (status) {
    TransferStatus.pending => 'Pending',
    TransferStatus.running => 'Running',
    TransferStatus.paused => 'Paused',
    TransferStatus.completed => 'Completed',
    TransferStatus.failed => 'Failed',
    TransferStatus.cancelled => 'Cancelled',
  };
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

/// The transfer queue: filename, status badge, progress bar, pause/resume, cancel.
class TransfersPanel extends ConsumerWidget {
  /// Creates the panel.
  const TransfersPanel({this.compact = false, super.key});

  /// Drops the header padding (used inside the desktop drawer).
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final strings = ref.watch(appStringsProvider);
    final transfers = ref.watch(transferListProvider);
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
              IconButton(
                tooltip: strings.refresh,
                visualDensity: VisualDensity.compact,
                onPressed: () =>
                    ref.read(transferListProvider.notifier).reload(),
                icon: const Icon(Icons.refresh, size: 18),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: transfers.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (error, _) => Center(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(error.toString(), textAlign: TextAlign.center),
              ),
            ),
            data: (tasks) {
              if (tasks.isEmpty) {
                return Center(
                  child: Text(strings.isZh ? '暂无传输任务' : 'No transfers yet'),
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

class _TransferTile extends ConsumerWidget {
  const _TransferTile({required this.task});

  final TransferTask task;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final total = task.totalBytes;
    final progress = total > 0
        ? (task.transferredBytes / total).clamp(0.0, 1.0)
        : (task.status == TransferStatus.completed ? 1.0 : 0.0);
    final canPause =
        task.status == TransferStatus.running ||
        task.status == TransferStatus.pending;
    final canResume =
        task.direction == TransferDirection.download &&
        (task.status == TransferStatus.paused ||
            task.status == TransferStatus.failed);
    final cancellable = !task.status.isTerminal;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                task.direction == TransferDirection.download
                    ? Icons.download_outlined
                    : Icons.upload_outlined,
                size: 16,
                color: scheme.onSurfaceVariant,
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
                  transferStatusLabel(task.status),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: transferStatusColor(task.status, scheme),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (canPause)
                IconButton(
                  tooltip: 'Pause',
                  visualDensity: VisualDensity.compact,
                  iconSize: 16,
                  onPressed: () =>
                      ref.read(transferListProvider.notifier).pause(task.id),
                  icon: const Icon(Icons.pause),
                ),
              if (canResume)
                IconButton(
                  tooltip: 'Resume',
                  visualDensity: VisualDensity.compact,
                  iconSize: 16,
                  onPressed: () =>
                      ref.read(transferListProvider.notifier).resume(task.id),
                  icon: const Icon(Icons.play_arrow),
                ),
              if (cancellable)
                IconButton(
                  tooltip: 'Cancel',
                  visualDensity: VisualDensity.compact,
                  iconSize: 16,
                  onPressed: () =>
                      ref.read(transferListProvider.notifier).cancel(task.id),
                  icon: const Icon(Icons.close),
                ),
            ],
          ),
          const SizedBox(height: 6),
          LinearProgressIndicator(value: progress, minHeight: 4),
          const SizedBox(height: 4),
          Row(
            children: [
              Text(
                '${formatFileSize(task.transferredBytes)} / '
                '${total > 0 ? formatFileSize(total) : '—'}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const Spacer(),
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
                task.errorMessage!,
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
