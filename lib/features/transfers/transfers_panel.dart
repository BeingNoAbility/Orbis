import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/offline_download_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/features/transfers/offline_download_dialog.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:orbis/l10n/app_localizations.dart';

Future<void> _runTransferAction(
  BuildContext context,
  AppLocalizations strings,
  Future<void> Function() action,
) async {
  try {
    await action();
  } catch (error) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(formatCoreError(error, strings))));
  }
}

/// Human-readable localized label of a transfer status.
String transferStatusLabel(TransferStatus status, {AppLocalizations? strings}) {
  final l10n = (strings ?? l10nForLocale(const Locale('en')));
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
class TransfersPanel extends ConsumerStatefulWidget {
  /// Creates the panel.
  const TransfersPanel({
    this.compact = false,
    this.showHeader = true,
    this.alwaysShowCloudOffline = false,
    this.enableSwipe = false,
    this.onAddSite,
    super.key,
  });

  /// Tighter padding for the Desktop right drawer.
  final bool compact;

  /// Set `false` when the parent AppBar already displays the Transfers title
  /// and toolbar actions (e.g. Mobile Transfers tab) to prevent duplicate headers.
  final bool showHeader;

  /// Always exposes the Local / Cloud Offline segment switcher regardless of
  /// whether the Files browser currently points at Local Storage or a WebDAV site.
  final bool alwaysShowCloudOffline;

  /// Allows horizontal swipe gestures between Local Transfers and Cloud Offline.
  final bool enableSwipe;

  /// Optional callback invoked when zero OpenList sites exist and the user taps
  /// to add one from the Cloud Offline empty state.
  final VoidCallback? onAddSite;

  @override
  ConsumerState<TransfersPanel> createState() => _TransfersPanelState();
}

class _TransfersPanelState extends ConsumerState<TransfersPanel> {
  PageController? _pageController;

  PageController _ensureController(int initialTab) {
    return _pageController ??= PageController(initialPage: initialTab);
  }

  @override
  void dispose() {
    _pageController?.dispose();
    super.dispose();
  }

  void _selectSegment(int tab) {
    ref.read(transfersPanelTabProvider.notifier).select(tab);
    final ctrl = _pageController;
    if (widget.enableSwipe && ctrl != null && ctrl.hasClients) {
      if (MediaQuery.disableAnimationsOf(context)) {
        ctrl.jumpToPage(tab);
      } else {
        unawaited(
          ctrl.animateToPage(
            tab,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appLocalizationsProvider);
    final activeServer = ref.watch(activeServerProvider);
    final offlineServer = ref.watch(effectiveOfflineServerProvider);
    final offlinePerms = ref.watch(effectiveOfflinePermissionsProvider);
    final offlineTools = ref.watch(effectiveOfflineToolsProvider);
    final showOfflineSegment =
        widget.alwaysShowCloudOffline ||
        activeServer?.serverType == ServerType.openList;
    final activeTab = ref.watch(transfersPanelTabProvider);
    final effectiveTab = showOfflineSegment ? activeTab : 0;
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
    final targetPath =
        offlineServer != null && activeServer?.id == offlineServer.id
        ? ref.read(browserProvider).path
        : '/';

    if (widget.enableSwipe && showOfflineSegment) {
      ref.listen<int>(transfersPanelTabProvider, (_, next) {
        final ctrl = _pageController;
        if (ctrl != null &&
            ctrl.hasClients &&
            (ctrl.page?.round() ?? next) != next) {
          if (MediaQuery.disableAnimationsOf(context)) {
            ctrl.jumpToPage(next);
          } else {
            unawaited(
              ctrl.animateToPage(
                next,
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
              ),
            );
          }
        }
      });
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showHeader)
          Padding(
            padding: EdgeInsets.fromLTRB(14, widget.compact ? 10 : 14, 8, 6),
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
                if (effectiveTab == 1 &&
                    offlineServer != null &&
                    offlineTools.isNotEmpty &&
                    offlinePerms.canOfflineDl)
                  IconButton(
                    tooltip: strings.addCloudOfflineDownload,
                    visualDensity: VisualDensity.compact,
                    onPressed: () => showOfflineDownloadDialog(
                      context: context,
                      ref: ref,
                      targetPath: targetPath,
                      serverId: offlineServer.id,
                    ),
                    icon: const Icon(Icons.add_link_rounded, size: 18),
                  ),
                IconButton(
                  tooltip: strings.clearFinishedTasks,
                  visualDensity: VisualDensity.compact,
                  onPressed: effectiveTab == 0
                      ? (hasClearableLocal
                            ? () => unawaited(
                                _runTransferAction(
                                  context,
                                  strings,
                                  () => ref
                                      .read(transferListProvider.notifier)
                                      .clearCompleted(),
                                ),
                              )
                            : null)
                      : (hasClearableOffline
                            ? () => unawaited(
                                _runTransferAction(
                                  context,
                                  strings,
                                  () => ref
                                      .read(offlineTasksProvider.notifier)
                                      .clearDone(),
                                ),
                              )
                            : null),
                  icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                ),
                IconButton(
                  tooltip: strings.refresh,
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    if (effectiveTab == 0) {
                      unawaited(
                        _runTransferAction(
                          context,
                          strings,
                          () =>
                              ref.read(transferListProvider.notifier).reload(),
                        ),
                      );
                    } else {
                      unawaited(
                        _runTransferAction(
                          context,
                          strings,
                          () =>
                              ref.read(offlineTasksProvider.notifier).reload(),
                        ),
                      );
                    }
                  },
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                ),
              ],
            ),
          ),
        if (showOfflineSegment)
          Padding(
            padding: EdgeInsets.fromLTRB(
              12,
              widget.showHeader ? 2 : 10,
              12,
              10,
            ),
            child: OrbisSegmentedPill<int>(
              compact: widget.compact,
              selected: activeTab,
              options: <OrbisSegmentOption<int>>[
                OrbisSegmentOption<int>(
                  value: 0,
                  icon: Icons.swap_vert_rounded,
                  label: localCount > 0
                      ? '${strings.localTransfersTab} ($localCount)'
                      : (strings.localTransfersTab),
                ),
                OrbisSegmentOption<int>(
                  value: 1,
                  icon: Icons.cloud_download_outlined,
                  label: offlineCount > 0
                      ? '${strings.offline} ($offlineCount)'
                      : (strings.cloudOffline),
                ),
              ],
              onChanged: _selectSegment,
            ),
          ),
        if (widget.showHeader || showOfflineSegment) const Divider(height: 1),
        Expanded(
          child: widget.enableSwipe && showOfflineSegment
              ? PageView(
                  controller: _ensureController(activeTab),
                  onPageChanged: (index) {
                    if (ref.read(transfersPanelTabProvider) != index) {
                      ref
                          .read(transfersPanelTabProvider.notifier)
                          .select(index);
                    }
                  },
                  children: <Widget>[
                    const LocalTransfersList(
                      key: PageStorageKey<String>('transfers-panel-local'),
                    ),
                    CloudOfflineTransfersList(
                      key: const PageStorageKey<String>(
                        'transfers-panel-offline',
                      ),
                      showSiteBanner: widget.alwaysShowCloudOffline,
                      onAddSite: widget.onAddSite,
                    ),
                  ],
                )
              : effectiveTab == 1
              ? CloudOfflineTransfersList(
                  showSiteBanner: widget.alwaysShowCloudOffline,
                  onAddSite: widget.onAddSite,
                )
              : const LocalTransfersList(),
        ),
      ],
    );
  }
}

/// Reusable Local Transfers queue body (downloads, uploads, cross-site relays).
class LocalTransfersList extends ConsumerWidget {
  /// Creates the local transfers list.
  const LocalTransfersList({
    this.padding = const EdgeInsets.fromLTRB(10, 10, 10, 14),
    super.key,
  });

  /// Scroll list padding.
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appLocalizationsProvider);
    final transfers = ref.watch(transferListProvider);

    return transfers.when(
      loading: () => const Center(child: CircularProgressIndicator()),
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
                      Icons.swap_vert_rounded,
                      size: 26,
                      color: scheme.primary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    strings.noTransfersYet,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    strings.downloadsUploadsAndCrossSite,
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
          padding: padding,
          itemCount: tasks.length,
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (context, index) => _TransferTile(task: tasks[index]),
        );
      },
    );
  }
}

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
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: openListSites.length > 1
                ? SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (var i = 0; i < openListSites.length; i++) ...[
                          if (i > 0) const SizedBox(width: 8),
                          Builder(
                            builder: (_) {
                              final isSelected =
                                  openListSites[i].id == offlineServer.id;
                              return ChoiceChip(
                                // Keep showCheckmark: false to prevent overlap
                                // with the leading cloud icon (v3.0.3 fix).
                                showCheckmark: false,
                                avatar: Icon(
                                  isSelected
                                      ? Icons.cloud_done_outlined
                                      : Icons.cloud_outlined,
                                  size: 16,
                                  color: isSelected
                                      ? scheme.primary
                                      : scheme.onSurfaceVariant,
                                ),
                                label: Text(
                                  openListSites[i].name,
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    fontWeight: isSelected
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: isSelected
                                        ? scheme.primary
                                        : scheme.onSurface,
                                  ),
                                ),
                                selected: isSelected,
                                selectedColor: scheme.primary.withValues(
                                  alpha: 0.16,
                                ),
                                side: BorderSide(
                                  width: isSelected ? 1.5 : 1.0,
                                  color: isSelected
                                      ? scheme.primary
                                      : scheme.outline.withValues(alpha: 0.72),
                                ),
                                onSelected: (_) => ref
                                    .read(
                                      selectedOfflineServerIdProvider.notifier,
                                    )
                                    .select(openListSites[i].id),
                              );
                            },
                          ),
                        ],
                      ],
                    ),
                  )
                : Row(
                    children: [
                      Icon(
                        Icons.cloud_outlined,
                        size: 15,
                        color: scheme.primary,
                      ),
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
                        ? (strings.noOfflineDownloadToolsConfigured)
                        : !canOfflineDl
                        ? (strings.accountLacksOfflineDownloadPermission)
                        : (strings.noCloudOfflineTasksYet),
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
                        targetPath: targetPath,
                        serverId: serverId,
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
                  onPressed: () => unawaited(
                    _runTransferAction(
                      context,
                      strings,
                      () => ref
                          .read(offlineTasksProvider.notifier)
                          .cancel(task.id),
                    ),
                  ),
                ),
              if (failed)
                _CompactCardAction(
                  tooltip: strings.retry,
                  icon: Icons.refresh_rounded,
                  onPressed: () => unawaited(
                    _runTransferAction(
                      context,
                      strings,
                      () => ref
                          .read(offlineTasksProvider.notifier)
                          .retry(task.id),
                    ),
                  ),
                ),
              if (!active)
                _CompactCardAction(
                  tooltip: strings.remove,
                  icon: Icons.delete_outline_rounded,
                  color: scheme.error,
                  onPressed: () => unawaited(
                    _runTransferAction(
                      context,
                      strings,
                      () => ref
                          .read(offlineTasksProvider.notifier)
                          .delete(task.id),
                    ),
                  ),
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
        await _runTransferAction(
          context,
          strings,
          () => ref.read(transferListProvider.notifier).remove(task.id),
        );
    }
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
            l10n: strings,
          )
        : '';
    final statusColor = transferStatusColor(task.status, scheme);
    final isDark = scheme.brightness == Brightness.dark;
    final dirColor = switch (task.direction) {
      TransferDirection.download => scheme.primary,
      TransferDirection.upload =>
        isDark ? const Color(0xFF2DD4BF) : const Color(0xFF0F766E),
      TransferDirection.relay =>
        isDark ? const Color(0xFFA78BFA) : const Color(0xFF6D28D9),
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
                  tooltip: strings.pause,
                  icon: Icons.pause_rounded,
                  onPressed: () => unawaited(
                    _runTransferAction(
                      context,
                      strings,
                      () => ref
                          .read(transferListProvider.notifier)
                          .pause(task.id),
                    ),
                  ),
                ),
              if (canResume)
                _CompactCardAction(
                  tooltip: task.status == TransferStatus.failed
                      ? (strings.retry)
                      : (strings.resume),
                  icon: task.status == TransferStatus.failed
                      ? Icons.refresh_rounded
                      : Icons.play_arrow_rounded,
                  onPressed: () => unawaited(
                    _runTransferAction(
                      context,
                      strings,
                      () => ref
                          .read(transferListProvider.notifier)
                          .resume(task.id),
                    ),
                  ),
                ),
              if (cancellable)
                _CompactCardAction(
                  tooltip: strings.cancel,
                  icon: Icons.close_rounded,
                  onPressed: () => unawaited(
                    _runTransferAction(
                      context,
                      strings,
                      () => ref
                          .read(transferListProvider.notifier)
                          .cancel(task.id),
                    ),
                  ),
                ),
              Builder(
                builder: (btnCtx) => _CompactCardAction(
                  tooltip: strings.moreActions,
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
                  },
                ),
              ),
            ],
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
