import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/offline_download_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/features/transfers/cloud_offline_list.dart';
import 'package:orbis/features/transfers/offline_download_dialog.dart';
import 'package:orbis/features/transfers/transfer_task_tile.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

export 'package:orbis/features/transfers/cloud_offline_list.dart';
export 'package:orbis/features/transfers/transfer_task_tile.dart'
    show formatTransferEta, transferStatusColor, transferStatusLabel;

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

  void _listenTabSyncForSwipe() {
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

  Widget _buildHeader(
    BuildContext context, {
    required ThemeData theme,
    required ColorScheme scheme,
    required AppLocalizations strings,
    required int effectiveTab,
    required ServerConfig? offlineServer,
    required List<String> offlineTools,
    required bool canOfflineDl,
    required String targetPath,
    required bool hasClearableLocal,
    required bool hasClearableOffline,
  }) {
    return Padding(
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
              canOfflineDl)
            IconButton(
              tooltip: strings.addCloudOfflineDownload,
              visualDensity: VisualDensity.compact,
              onPressed: () => unawaited(
                showOfflineDownloadDialog(
                  context: context,
                  ref: ref,
                  targetPath: targetPath,
                  serverId: offlineServer.id,
                ),
              ),
              icon: const Icon(Icons.add_link_rounded, size: 18),
            ),
          IconButton(
            tooltip: strings.clearFinishedTasks,
            visualDensity: VisualDensity.compact,
            onPressed: effectiveTab == 0
                ? (hasClearableLocal
                      ? () => unawaited(
                          runTransferAction(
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
                          runTransferAction(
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
              final action = effectiveTab == 0
                  ? () => ref.read(transferListProvider.notifier).reload()
                  : () => ref.read(offlineTasksProvider.notifier).reload();
              unawaited(runTransferAction(context, strings, action));
            },
            icon: const Icon(Icons.refresh_rounded, size: 18),
          ),
        ],
      ),
    );
  }

  Widget _buildSegmentSwitcher(
    AppLocalizations strings, {
    required int activeTab,
    required int localCount,
    required int offlineCount,
  }) {
    return Padding(
      padding: EdgeInsets.fromLTRB(12, widget.showHeader ? 2 : 10, 12, 10),
      child: OrbisSegmentedPill<int>(
        compact: widget.compact,
        selected: activeTab,
        options: <OrbisSegmentOption<int>>[
          OrbisSegmentOption<int>(
            value: 0,
            icon: Icons.swap_vert_rounded,
            label: localCount > 0
                ? '${strings.localTransfersTab} ($localCount)'
                : strings.localTransfersTab,
          ),
          OrbisSegmentOption<int>(
            value: 1,
            icon: Icons.cloud_download_outlined,
            label: offlineCount > 0
                ? '${strings.offline} ($offlineCount)'
                : strings.cloudOffline,
          ),
        ],
        onChanged: _selectSegment,
      ),
    );
  }

  Widget _buildTabContent({
    required bool showOfflineSegment,
    required int activeTab,
    required int effectiveTab,
  }) {
    if (widget.enableSwipe && showOfflineSegment) {
      return PageView(
        controller: _ensureController(activeTab),
        onPageChanged: (index) {
          if (ref.read(transfersPanelTabProvider) != index) {
            ref.read(transfersPanelTabProvider.notifier).select(index);
          }
        },
        children: <Widget>[
          const LocalTransfersList(
            key: PageStorageKey<String>('transfers-panel-local'),
          ),
          CloudOfflineTransfersList(
            key: const PageStorageKey<String>('transfers-panel-offline'),
            showSiteBanner: widget.alwaysShowCloudOffline,
            onAddSite: widget.onAddSite,
          ),
        ],
      );
    }
    if (effectiveTab == 1) {
      return CloudOfflineTransfersList(
        showSiteBanner: widget.alwaysShowCloudOffline,
        onAddSite: widget.onAddSite,
      );
    }
    return const LocalTransfersList();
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
      _listenTabSyncForSwipe();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showHeader)
          _buildHeader(
            context,
            theme: theme,
            scheme: scheme,
            strings: strings,
            effectiveTab: effectiveTab,
            offlineServer: offlineServer,
            offlineTools: offlineTools,
            canOfflineDl: offlinePerms.canOfflineDl,
            targetPath: targetPath,
            hasClearableLocal: hasClearableLocal,
            hasClearableOffline: hasClearableOffline,
          ),
        if (showOfflineSegment)
          _buildSegmentSwitcher(
            strings,
            activeTab: activeTab,
            localCount: localCount,
            offlineCount: offlineCount,
          ),
        if (widget.showHeader || showOfflineSegment) const Divider(height: 1),
        Expanded(
          child: _buildTabContent(
            showOfflineSegment: showOfflineSegment,
            activeTab: activeTab,
            effectiveTab: effectiveTab,
          ),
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

  Widget _buildEmptyState(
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
          return _buildEmptyState(theme, scheme, strings);
        }
        return ListView.separated(
          padding: padding,
          itemCount: tasks.length,
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (context, index) => TransferTaskTile(task: tasks[index]),
        );
      },
    );
  }
}
