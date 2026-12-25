import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/offline_download_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/transfers/offline_download_dialog.dart';
import 'package:orbis/features/transfers/transfer_task_tile.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Reusable Cloud Offline task queue decoupled from Files browser selection.
///
/// Automatically resolves an OpenList site via [effectiveOfflineServerProvider]
/// (even when the user previously opened Local Storage or a WebDAV site) and
/// provides an inline site selector chip bar when multiple OpenList sites exist.
class CloudOfflineTransfersList extends ConsumerWidget {
  /// Creates the cloud offline transfers list.
  const CloudOfflineTransfersList({
    this.padding = const EdgeInsets.fromLTRB(10, 10, 10, 14),
    this.showSiteBanner = true,
    this.onAddSite,
    super.key,
  });

  /// Scroll list padding.
  final EdgeInsetsGeometry padding;

  /// Displays the target OpenList site header / switcher above the task list.
  final bool showSiteBanner;

  /// Optional callback to add a new OpenList site when none are configured.
  final VoidCallback? onAddSite;

  Widget _buildNoSiteState(
    ThemeData theme,
    ColorScheme scheme,
    AppLocalizations strings,
  ) {
    return Center(
      child: SingleChildScrollView(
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
                Icons.cloud_download_outlined,
                size: 26,
                color: scheme.primary,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              strings.noOpenListSiteYet,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              strings.noOpenListSiteOfflineHint,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (onAddSite != null) ...[
              const SizedBox(height: 14),
              FilledButton.tonalIcon(
                onPressed: onAddSite,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text(strings.addSite),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSiteSelectorBar(
    WidgetRef ref, {
    required ThemeData theme,
    required ColorScheme scheme,
    required List<ServerConfig> openListSites,
    required ServerConfig offlineServer,
  }) {
    if (openListSites.length <= 1) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        child: Row(
          children: [
            Icon(Icons.cloud_outlined, size: 15, color: scheme.primary),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                offlineServer.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (var i = 0; i < openListSites.length; i++) ...[
              if (i > 0) const SizedBox(width: 8),
              _buildSiteChoiceChip(
                ref,
                theme: theme,
                scheme: scheme,
                site: openListSites[i],
                isSelected: openListSites[i].id == offlineServer.id,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSiteChoiceChip(
    WidgetRef ref, {
    required ThemeData theme,
    required ColorScheme scheme,
    required ServerConfig site,
    required bool isSelected,
  }) {
    return ChoiceChip(
      // Keep showCheckmark false so the checkmark never overlaps the cloud icon.
      showCheckmark: false,
      avatar: Icon(
        isSelected ? Icons.cloud_done_outlined : Icons.cloud_outlined,
        size: 16,
        color: isSelected ? scheme.primary : scheme.onSurfaceVariant,
      ),
      label: Text(
        site.name,
        style: theme.textTheme.labelMedium?.copyWith(
          fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
          color: isSelected ? scheme.primary : scheme.onSurface,
        ),
      ),
      selected: isSelected,
      selectedColor: scheme.primary.withValues(alpha: 0.16),
      side: BorderSide(
        width: isSelected ? 1.5 : 1.0,
        color: isSelected
            ? scheme.primary
            : scheme.outline.withValues(alpha: 0.72),
      ),
      onSelected: (_) =>
          ref.read(selectedOfflineServerIdProvider.notifier).select(site.id),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appLocalizationsProvider);
    final openListSites = ref.watch(openListServersProvider);
    final offlineServer = ref.watch(effectiveOfflineServerProvider);
    final activeServer = ref.watch(activeServerProvider);
    final offlineTasks = ref.watch(offlineTasksProvider);
    final offlineTools = ref.watch(effectiveOfflineToolsProvider);
    final offlinePerms = ref.watch(effectiveOfflinePermissionsProvider);

    if (offlineServer == null) {
      return _buildNoSiteState(theme, scheme, strings);
    }

    final targetPath = activeServer?.id == offlineServer.id
        ? ref.read(browserProvider).path
        : '/';
    final showSelectorBar =
        openListSites.length > 1 ||
        (showSiteBanner && activeServer?.id != offlineServer.id);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showSelectorBar)
          _buildSiteSelectorBar(
            ref,
            theme: theme,
            scheme: scheme,
            openListSites: openListSites,
            offlineServer: offlineServer,
          ),
        Expanded(
          child: _OfflineTasksList(
            tasksAsync: offlineTasks,
            hasTools: offlineTools.isNotEmpty,
            canOfflineDl: offlinePerms.canOfflineDl,
            scheme: scheme,
            serverId: offlineServer.id,
            targetPath: targetPath,
            padding: padding,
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
    required this.serverId,
    required this.targetPath,
    this.padding = const EdgeInsets.fromLTRB(10, 10, 10, 14),
  });

  final AsyncValue<List<OfflineDownloadTask>> tasksAsync;
  final bool hasTools;
  final bool canOfflineDl;
  final ColorScheme scheme;
  final String serverId;
  final String targetPath;
  final EdgeInsetsGeometry padding;

  Widget _buildEmptyState(
    BuildContext context,
    WidgetRef ref,
    ThemeData theme,
    AppLocalizations strings,
  ) {
    return Center(
      child: SingleChildScrollView(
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
                  ? strings.noOfflineDownloadToolsConfigured
                  : !canOfflineDl
                  ? strings.accountLacksOfflineDownloadPermission
                  : strings.noCloudOfflineTasksYet,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (hasTools && canOfflineDl) ...[
              const SizedBox(height: 14),
              FilledButton.tonalIcon(
                onPressed: () => unawaited(
                  showOfflineDownloadDialog(
                    context: context,
                    ref: ref,
                    targetPath: targetPath,
                    serverId: serverId,
                  ),
                ),
                icon: const Icon(Icons.add_link_rounded, size: 16),
                label: Text(strings.newOfflineTask),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appLocalizationsProvider);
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
          return _buildEmptyState(context, ref, theme, strings);
        }
        return ListView.separated(
          padding: padding,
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

  String _stateLabel(AppLocalizations strings) {
    if (isOfflineTaskSucceeded(task.state)) {
      return strings.completed;
    }
    if (isOfflineTaskFailed(task.state)) {
      return strings.failed;
    }
    if (task.state == 4) {
      return strings.canceled;
    }
    if (task.state == 1) {
      return strings.offlineStatusDownloading;
    }
    if (task.state == 8 || task.state == 9) {
      return strings.retrying;
    }
    return strings.pending;
  }

  Color _stateColor(ColorScheme scheme) {
    final isDark = scheme.brightness == Brightness.dark;
    if (isOfflineTaskSucceeded(task.state)) {
      return isDark
          ? OrbisPalettes.successDark
          : Color.lerp(OrbisPalettes.successLight, Colors.black, 0.18)!;
    }
    if (isOfflineTaskFailed(task.state)) return scheme.error;
    if (task.state == 4) {
      return isDark ? TvPalette.textMuted : MicaPalette.lightOnSurfaceVariant;
    }
    if (task.state == 1) {
      return isDark
          ? OrbisPalettes.tealLight
          : Color.lerp(OrbisPalettes.tealAccent, Colors.black, 0.50)!;
    }
    return isDark
        ? OrbisPalettes.warningDark
        : Color.lerp(OrbisPalettes.warningLight, Colors.black, 0.18)!;
  }

  Widget _buildHeaderRow(
    ThemeData theme,
    ColorScheme scheme,
    AppLocalizations strings,
    Color badgeColor,
  ) {
    return Row(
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
    );
  }

  Widget _buildFooterRow(
    BuildContext context,
    WidgetRef ref, {
    required ThemeData theme,
    required ColorScheme scheme,
    required AppLocalizations strings,
    required bool active,
    required bool failed,
  }) {
    return Row(
      children: [
        Expanded(
          child: Text(
            task.status.isNotEmpty
                ? task.status
                : (task.totalBytes > 0 ? formatFileSize(task.totalBytes) : '—'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
        if (active)
          CompactTransferCardAction(
            tooltip: strings.cancel,
            icon: Icons.close_rounded,
            onPressed: () => unawaited(
              runTransferAction(
                context,
                strings,
                () => ref.read(offlineTasksProvider.notifier).cancel(task.id),
              ),
            ),
          ),
        if (failed)
          CompactTransferCardAction(
            tooltip: strings.retry,
            icon: Icons.refresh_rounded,
            onPressed: () => unawaited(
              runTransferAction(
                context,
                strings,
                () => ref.read(offlineTasksProvider.notifier).retry(task.id),
              ),
            ),
          ),
        if (!active)
          CompactTransferCardAction(
            tooltip: strings.remove,
            icon: Icons.delete_outline_rounded,
            color: scheme.error,
            onPressed: () => unawaited(
              runTransferAction(
                context,
                strings,
                () => ref.read(offlineTasksProvider.notifier).delete(task.id),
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
          _buildHeaderRow(theme, scheme, strings, badgeColor),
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
          _buildFooterRow(
            context,
            ref,
            theme: theme,
            scheme: scheme,
            strings: strings,
            active: active,
            failed: failed,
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
