import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/local_openlist_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/widgets/local_root_meta.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/features/servers/local_openlist_dialog.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:url_launcher/url_launcher.dart';

/// Left frosted sidebar listing top navigation (All Locations, Favorites,
/// Recent History, Transfer Queue), configured Cloud Sites, Local Drives,
/// pinned Quick Access folders, Add Site action, and Settings shortcut.
class DesktopSiteSidebar extends ConsumerWidget {
  /// Creates the sidebar.
  const DesktopSiteSidebar({
    required this.pinnedFolders,
    required this.onOpenPinned,
    this.section = DesktopContentSection.files,
    this.onSelectSection,
    this.onOpenLocation,
    this.onToggleTransfers,
    this.transfersOpen = false,
    super.key,
  });

  /// Pinned folder shortcuts for the active site.
  final List<FileEntry> pinnedFolders;

  /// Callback when a pinned folder is clicked.
  final ValueChanged<String> onOpenPinned;

  /// Active center-pane content section.
  final DesktopContentSection section;

  /// Invoked when the user picks All Locations / Favorites / History / Files.
  final ValueChanged<DesktopContentSection>? onSelectSection;

  /// Optional unified handler for navigating to `(serverId, path)` so the
  /// host shell records typed cross-site history cleanly.
  final void Function(String serverId, String path)? onOpenLocation;

  /// Invoked when clicking the sidebar Transfer Queue entry.
  final VoidCallback? onToggleTransfers;

  /// Whether the Transfers drawer is currently visible.
  final bool transfersOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final servers = ref.watch(serverListProvider);
    final activeId = ref.watch(activeServerIdProvider);
    final currentPath = ref.watch(browserProvider.select((s) => s.path));
    final localRoots = ref.watch(localRootsProvider);
    final (hiddenLocalRoots, customLocalRoots) = ref.watch(
      appSettingsProvider.select(
        (s) => (s.hiddenLocalRoots, s.customLocalRoots),
      ),
    );
    final hiddenRootSet = hiddenLocalRoots.toSet();
    final defaultRootPaths = localRoots.map((r) => r.path).toSet();
    final visibleDefaultRoots = localRoots
        .where((r) => !hiddenRootSet.contains(r.path))
        .toList(growable: false);
    final customRootEntries = customLocalRoots
        .where((p) => !defaultRootPaths.contains(p))
        .map((p) {
          final normalized = p.replaceAll('\\', '/');
          final parts = normalized
              .split('/')
              .where((s) => s.isNotEmpty)
              .toList(growable: false);
          final name = parts.isEmpty ? p : parts.last;
          return LocalRootEntry(name: name, path: p, kind: 'folder');
        })
        .toList(growable: false);
    final visibleLocalRoots = <LocalRootEntry>[
      ...visibleDefaultRoots,
      ...customRootEntries,
    ];
    final hiddenDefaults = localRoots
        .where((r) => hiddenRootSet.contains(r.path))
        .toList(growable: false);
    final library = ref.watch(libraryProvider);
    final runningTransfers = ref.watch(runningTransferCountProvider);
    final strings = ref.watch(appStringsProvider);

    String localLabel(LocalRootEntry root) =>
        localRootLabel(root, isZh: strings.isZh);

    Widget navRow({
      required IconData icon,
      required String label,
      required bool selected,
      required VoidCallback onTap,
      int? count,
      bool accentCount = false,
    }) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: Material(
          color: selected
              ? scheme.primary.withValues(alpha: 0.14)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: selected
                  ? BoxDecoration(
                      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                      border: Border.all(
                        color: scheme.primary.withValues(alpha: 0.28),
                      ),
                    )
                  : null,
              child: Row(
                children: [
                  Icon(
                    icon,
                    size: 18,
                    color: selected ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: selected ? scheme.primary : scheme.onSurface,
                      ),
                    ),
                  ),
                  if (count != null && count > 0)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: accentCount
                            ? AppTheme.accent.withValues(alpha: 0.18)
                            : scheme.primary.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '$count',
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: accentCount ? AppTheme.accent : scheme.primary,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 15, 12, 11),
          child: Row(
            children: [
              AppTheme.brandLogo(size: 32),
              const SizedBox(width: 10),
              Text(
                'Orbis',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            children: [
              // 0. Top-level workspace navigation
              if (onSelectSection != null || onToggleTransfers != null) ...[
                if (onSelectSection != null) ...[
                  navRow(
                    icon: Icons.apps_rounded,
                    label: strings.isZh ? '全部位置' : 'All Locations',
                    selected: section == DesktopContentSection.hub,
                    onTap: () => onSelectSection!(DesktopContentSection.hub),
                  ),
                  navRow(
                    icon: Icons.star_outline_rounded,
                    label: strings.isZh ? '收藏夹' : 'Favorites',
                    selected: section == DesktopContentSection.favorites,
                    count: library.favorites.length,
                    onTap: () =>
                        onSelectSection!(DesktopContentSection.favorites),
                  ),
                  navRow(
                    icon: Icons.history_rounded,
                    label: strings.isZh ? '最近访问' : 'Recent History',
                    selected: section == DesktopContentSection.history,
                    count: library.history.length,
                    onTap: () =>
                        onSelectSection!(DesktopContentSection.history),
                  ),
                ],
                if (onToggleTransfers != null)
                  navRow(
                    icon: Icons.swap_vert_rounded,
                    label: strings.isZh ? '传输队列' : 'Transfers',
                    selected: transfersOpen,
                    count: runningTransfers,
                    accentCount: true,
                    onTap: onToggleTransfers!,
                  ),
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 6),
                  child: Divider(height: 1),
                ),
              ],

              // 1. Remote Cloud Sites section
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
                child: Text(
                  strings.isZh ? '云端站点' : 'Cloud Sites',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              servers.when(
                loading: () => const Padding(
                  padding: EdgeInsets.all(16),
                  child: Center(
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
                error: (error, _) => Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text(
                    error.toString(),
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                data: (list) {
                  if (list.isEmpty) {
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
                      child: Text(
                        strings.isZh ? '暂无云端站点' : 'No cloud sites yet',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    );
                  }
                  return Column(
                    children: [
                      for (final server in list)
                        _buildSiteItem(
                          context,
                          ref,
                          server,
                          selected:
                              section == DesktopContentSection.files &&
                              server.id == activeId,
                        ),
                    ],
                  );
                },
              ),

              // 2. Removable & customizable Local Drives & Folders section
              if (localRoots.isNotEmpty || customRootEntries.isNotEmpty) ...[
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 6),
                  child: Divider(height: 1),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 2, 4, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          strings.isZh ? '本机位置' : 'Local Drives',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: scheme.primary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      Builder(
                        builder: (btnCtx) => IconButton(
                          tooltip: strings.isZh
                              ? '添加或管理侧栏本机目录'
                              : 'Add or restore local folders',
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 24,
                            minHeight: 24,
                          ),
                          iconSize: 16,
                          color: scheme.onSurfaceVariant,
                          onPressed: () {
                            final box = btnCtx.findRenderObject() as RenderBox?;
                            final pos = box == null
                                ? const Offset(200, 320)
                                : box.localToGlobal(
                                    Offset(box.size.width, box.size.height),
                                  );
                            unawaited(
                              _showManageLocalRootsMenu(
                                context,
                                ref,
                                pos,
                                hiddenDefaults,
                                localLabel,
                              ),
                            );
                          },
                          icon: const Icon(Icons.add_rounded),
                        ),
                      ),
                    ],
                  ),
                ),
                for (final root in visibleLocalRoots)
                  _SidebarLocalRootRow(
                    label: localLabel(root),
                    icon: localRootIcon(root.kind),
                    path: root.path,
                    selected:
                        section == DesktopContentSection.files &&
                        activeId == kLocalServerId &&
                        currentPath == root.path,
                    removeTooltip: strings.isZh
                        ? '从侧栏移除'
                        : 'Remove from sidebar',
                    onTap: () {
                      if (onOpenLocation != null) {
                        onOpenLocation!(kLocalServerId, root.path);
                        return;
                      }
                      onSelectSection?.call(DesktopContentSection.files);
                      ref
                          .read(activeServerIdProvider.notifier)
                          .select(kLocalServerId);
                      ref.read(browserProvider.notifier).navigateTo(root.path);
                    },
                    onRemove: () {
                      final notifier = ref.read(appSettingsProvider.notifier);
                      if (defaultRootPaths.contains(root.path)) {
                        notifier.hideLocalRoot(root.path);
                      } else {
                        notifier.removeCustomLocalRoot(root.path);
                      }
                    },
                    onContextMenu: (pos) => unawaited(
                      _showLocalRootContextMenu(
                        context,
                        ref,
                        pos,
                        root,
                        isDefault: defaultRootPaths.contains(root.path),
                      ),
                    ),
                  ),
              ],
            ],
          ),
        ),
        if (pinnedFolders.isNotEmpty) ...[
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Text(
              strings.quickAccess,
              style: theme.textTheme.labelMedium?.copyWith(
                color: scheme.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          for (final pinned in pinnedFolders)
            ListTile(
              visualDensity: VisualDensity.compact,
              leading: const Icon(Icons.push_pin_outlined, size: 17),
              title: Text(
                pinned.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: IconButton(
                tooltip: strings.isZh ? '取消固定' : 'Unpin',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.close_rounded, size: 15),
                onPressed: () {
                  final sid = ref.read(activeServerIdProvider);
                  if (sid != null) {
                    ref
                        .read(libraryProvider.notifier)
                        .toggleFavorite(serverId: sid, entry: pinned);
                  }
                },
              ),
              onTap: () {
                onSelectSection?.call(DesktopContentSection.files);
                onOpenPinned(pinned.path);
              },
            ),
        ],
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => ServerFormDialog.show(context),
                  icon: const Icon(Icons.add, size: 16),
                  label: Text(strings.addSite),
                ),
              ),
              const SizedBox(width: 6),
              IconButton(
                tooltip: strings.settings,
                visualDensity: VisualDensity.compact,
                onPressed: () => context.push('/settings'),
                icon: const Icon(Icons.settings_outlined, size: 18),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSiteItem(
    BuildContext context,
    WidgetRef ref,
    ServerConfig server, {
    required bool selected,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appStringsProvider);
    final perms = ref.watch(serverPermissionsProvider(server.id)).value;
    final isLocalSidecar = server.id == kLocalOpenListServerId;
    final sidecarState = isLocalSidecar
        ? ref.watch(localOpenListProvider)
        : null;
    final proto = switch (server.serverType) {
      ServerType.openList => 'OpenList',
      ServerType.webDav => 'WebDAV',
    };
    final isReadOnly = perms != null && perms.isReadOnly;
    final sidecarDotColor = sidecarState == null
        ? null
        : sidecarState.isRunning
        ? const Color(0xFF10B981)
        : sidecarState.isTransitioning
        ? const Color(0xFFF59E0B)
        : scheme.onSurfaceVariant.withValues(alpha: 0.45);
    final subtitleText = isLocalSidecar && sidecarState != null
        ? (sidecarState.isRunning
              ? (strings.isZh ? '本机引擎 · 运行中' : 'Local Engine · Running')
              : sidecarState.isTransitioning
              ? (strings.isZh ? '本机引擎 · 启动中…' : 'Local Engine · Starting…')
              : (strings.isZh ? '本机引擎 · 已停止' : 'Local Engine · Stopped'))
        : (isReadOnly ? '$proto · ${strings.isZh ? '只读' : 'RO'}' : proto);

    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: GestureDetector(
        onSecondaryTapDown: (details) =>
            _showSiteContextMenu(context, ref, details.globalPosition, server),
        child: Material(
          color: selected
              ? scheme.primary.withValues(alpha: 0.14)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            onTap: () {
              if (onOpenLocation != null) {
                onOpenLocation!(server.id, '/');
                return;
              }
              onSelectSection?.call(DesktopContentSection.files);
              ref.read(activeServerIdProvider.notifier).select(server.id);
              ref.read(browserProvider.notifier).navigateTo('/');
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: selected
                  ? BoxDecoration(
                      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                      border: Border.all(
                        color: scheme.primary.withValues(alpha: 0.28),
                      ),
                    )
                  : null,
              child: Row(
                children: [
                  Container(
                    width: 3,
                    height: 20,
                    decoration: BoxDecoration(
                      color: selected ? scheme.primary : Colors.transparent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Icon(
                        isLocalSidecar
                            ? Icons.hub_rounded
                            : switch (server.serverType) {
                                ServerType.openList => Icons.cloud_outlined,
                                ServerType.webDav => Icons.dns_outlined,
                              },
                        size: 18,
                        color: selected
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                      if (sidecarDotColor != null)
                        Positioned(
                          right: -2,
                          bottom: -2,
                          child: Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: sidecarDotColor,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: theme.scaffoldBackgroundColor,
                                width: 1.2,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          server.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w500,
                          ),
                        ),
                        Text(
                          subtitleText,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: sidecarState?.isRunning == true
                                ? const Color(0xFF10B981)
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showSiteContextMenu(
    BuildContext context,
    WidgetRef ref,
    Offset position,
    ServerConfig server,
  ) async {
    final strings = ref.read(appStringsProvider);
    final isLocalSidecar = server.id == kLocalOpenListServerId;
    final sidecarState = isLocalSidecar
        ? ref.read(localOpenListProvider)
        : null;
    final action = await showOrbisFrostedMenu(
      context: context,
      anchorPosition: position,
      entries: <OrbisMenuEntry>[
        if (isLocalSidecar && sidecarState != null) ...[
          OrbisMenuAction(
            OrbisMenuItem(
              id: sidecarState.isRunning ? 'sidecar_stop' : 'sidecar_start',
              label: sidecarState.isRunning
                  ? (strings.isZh ? '停止本机服务' : 'Stop Local Engine')
                  : (strings.isZh ? '启动本机服务' : 'Start Local Engine'),
              icon: sidecarState.isRunning
                  ? Icons.stop_circle_outlined
                  : Icons.play_arrow_rounded,
            ),
          ),
          if (sidecarState.isRunning)
            OrbisMenuAction(
              OrbisMenuItem(
                id: 'sidecar_webui',
                label: strings.isZh ? '打开 WebUI 管理后台' : 'Open WebUI Admin',
                icon: Icons.open_in_browser_rounded,
              ),
            ),
          OrbisMenuAction(
            OrbisMenuItem(
              id: 'sidecar_console',
              label: strings.isZh ? '本机引擎控制台…' : 'Local Engine Console…',
              icon: Icons.hub_rounded,
            ),
          ),
          const OrbisMenuDivider(),
        ],
        OrbisMenuAction(
          OrbisMenuItem(
            id: 'edit',
            label: strings.editSite,
            icon: Icons.edit_outlined,
          ),
        ),
        const OrbisMenuDivider(),
        OrbisMenuAction(
          OrbisMenuItem(
            id: 'delete',
            label: strings.deleteSite,
            icon: Icons.delete_outline,
            destructive: true,
          ),
        ),
      ],
      minWidth: 184,
      maxWidth: 230,
    );
    if (!context.mounted || action == null) return;
    if (action == 'sidecar_start') {
      await ref.read(localOpenListProvider.notifier).installAndStart();
      if (context.mounted) {
        unawaited(
          ref.read(browserProvider.notifier).load(path: '/', refresh: true),
        );
      }
      return;
    }
    if (action == 'sidecar_stop') {
      await ref.read(localOpenListProvider.notifier).stop();
      return;
    }
    if (action == 'sidecar_webui') {
      final url = ref.read(localOpenListProvider).status.localUrl;
      final uri = Uri.tryParse('${url.replaceAll(RegExp(r'/+$'), '')}/@manage');
      if (uri != null) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
      return;
    }
    if (action == 'sidecar_console') {
      await LocalOpenListDialog.show(context);
      return;
    }
    if (action == 'edit') {
      await ServerFormDialog.show(context, existing: server);
    } else if (action == 'delete') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(strings.confirmDeleteTitle),
          content: Text(strings.confirmDeleteBody(server.name)),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(strings.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(strings.delete),
            ),
          ],
        ),
      );
      if (confirmed == true) {
        await ref.read(serverListProvider.notifier).remove(server.id);
      }
    }
  }

  Future<void> _showLocalRootContextMenu(
    BuildContext context,
    WidgetRef ref,
    Offset position,
    LocalRootEntry root, {
    required bool isDefault,
  }) async {
    final strings = ref.read(appStringsProvider);
    final action = await showOrbisFrostedMenu(
      context: context,
      anchorPosition: position,
      entries: <OrbisMenuEntry>[
        OrbisMenuAction(
          OrbisMenuItem(
            id: 'remove',
            label: strings.isZh ? '从侧栏移除' : 'Remove from Sidebar',
            icon: Icons.close_rounded,
          ),
        ),
      ],
      minWidth: 168,
      maxWidth: 210,
    );
    if (action == 'remove') {
      final notifier = ref.read(appSettingsProvider.notifier);
      if (isDefault) {
        notifier.hideLocalRoot(root.path);
      } else {
        notifier.removeCustomLocalRoot(root.path);
      }
    }
  }

  Future<void> _showManageLocalRootsMenu(
    BuildContext context,
    WidgetRef ref,
    Offset position,
    List<LocalRootEntry> hiddenDefaults,
    String Function(LocalRootEntry root) localLabel,
  ) async {
    final strings = ref.read(appStringsProvider);
    final entries = <OrbisMenuEntry>[
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'add_custom',
          label: strings.isZh ? '添加本机目录…' : 'Pin Local Folder…',
          icon: Icons.create_new_folder_outlined,
        ),
      ),
      if (hiddenDefaults.isNotEmpty) ...[
        const OrbisMenuDivider(),
        for (final hidden in hiddenDefaults)
          OrbisMenuAction(
            OrbisMenuItem(
              id: 'restore:${hidden.path}',
              label: strings.isZh
                  ? '恢复「${localLabel(hidden)}」'
                  : 'Restore ${localLabel(hidden)}',
              icon: Icons.restore_rounded,
            ),
          ),
        if (hiddenDefaults.length > 1) ...[
          const OrbisMenuDivider(),
          OrbisMenuAction(
            OrbisMenuItem(
              id: 'restore_all',
              label: strings.isZh ? '恢复全部默认目录' : 'Restore All Defaults',
              icon: Icons.settings_backup_restore_rounded,
            ),
          ),
        ],
      ],
    ];
    final action = await showOrbisFrostedMenu(
      context: context,
      anchorPosition: position,
      entries: entries,
      minWidth: 184,
      maxWidth: 240,
    );
    if (!context.mounted || action == null) return;
    final notifier = ref.read(appSettingsProvider.notifier);
    if (action == 'add_custom') {
      final picked = await NativeFileBridge.pickDirectoryPath(
        title: strings.isZh ? '选择要固定到侧栏的目录' : 'Choose folder to pin',
      );
      if (picked != null && picked.trim().isNotEmpty) {
        notifier.addCustomLocalRoot(picked);
      }
      return;
    }
    if (action == 'restore_all') {
      notifier.restoreAllLocalRoots();
      return;
    }
    if (action.startsWith('restore:')) {
      notifier.restoreLocalRoot(action.substring('restore:'.length));
    }
  }
}

class _SidebarLocalRootRow extends StatefulWidget {
  const _SidebarLocalRootRow({
    required this.label,
    required this.icon,
    required this.path,
    required this.selected,
    required this.removeTooltip,
    required this.onTap,
    required this.onRemove,
    required this.onContextMenu,
  });

  final String label;
  final IconData icon;
  final String path;
  final bool selected;
  final String removeTooltip;
  final VoidCallback onTap;
  final VoidCallback onRemove;
  final ValueChanged<Offset> onContextMenu;

  @override
  State<_SidebarLocalRootRow> createState() => _SidebarLocalRootRowState();
}

class _SidebarLocalRootRowState extends State<_SidebarLocalRootRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onSecondaryTapDown: (d) => widget.onContextMenu(d.globalPosition),
          child: Material(
            color: widget.selected
                ? scheme.primary.withValues(alpha: 0.14)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            child: InkWell(
              borderRadius: BorderRadius.circular(AppTheme.radiusMd),
              onTap: widget.onTap,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
                child: Row(
                  children: [
                    Icon(
                      widget.icon,
                      size: 18,
                      color: widget.selected
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        widget.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: widget.selected
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                    if (_hovered)
                      IconButton(
                        tooltip: widget.removeTooltip,
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 22,
                          minHeight: 22,
                        ),
                        iconSize: 14,
                        color: scheme.onSurfaceVariant,
                        onPressed: widget.onRemove,
                        icon: const Icon(Icons.close_rounded),
                      )
                    else
                      const SizedBox(width: 22, height: 22),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
