import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/local_openlist_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_chrome_widgets.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_drag_drop.dart';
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
    this.onMiddleClickLocation,
    this.onDropToLocation,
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

  /// Optional handler invoked when middle-clicking a cloud site, local drive,
  /// or pinned folder (opens `(serverId, path)` in a new tab).
  final void Function(String serverId, String path)? onMiddleClickLocation;

  /// Optional handler invoked when files/folders are dropped onto a cloud site,
  /// local drive, or pinned folder in the sidebar.
  final Future<void> Function(
    DesktopDragPayload payload,
    String dstServerId,
    String dstDir,
    bool isMove,
  )?
  onDropToLocation;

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
    final defaultLocalRoots = ref.watch(localRootsProvider);
    final visibleLocalRoots = ref.watch(visibleLocalRootsProvider);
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
                        color: theme.brightness == Brightness.dark
                            ? (accentCount
                                  ? scheme.secondary.withValues(alpha: 0.16)
                                  : scheme.primary.withValues(alpha: 0.14))
                            : (accentCount
                                  ? const Color(0xFFCCFBF1)
                                  : const Color(0xFFDBEAFE)),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '$count',
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: theme.brightness == Brightness.dark
                              ? (accentCount
                                    ? scheme.secondary
                                    : scheme.primary)
                              : (accentCount
                                    ? const Color(0xFF0F766E)
                                    : const Color(0xFF1D4ED8)),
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
          child: Scrollbar(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 24),
              children: [
                // 0. Top-level workspace navigation
                if (onSelectSection != null || onToggleTransfers != null) ...[
                  if (onSelectSection != null) ...[
                    navRow(
                      icon: Icons.apps_rounded,
                      label: strings.l10n.allLocations,
                      selected: section == DesktopContentSection.hub,
                      onTap: () => onSelectSection!(DesktopContentSection.hub),
                    ),
                    navRow(
                      icon: Icons.star_outline_rounded,
                      label: strings.l10n.favorites3,
                      selected: section == DesktopContentSection.favorites,
                      count: library.favorites.length,
                      onTap: () =>
                          onSelectSection!(DesktopContentSection.favorites),
                    ),
                    navRow(
                      icon: Icons.history_rounded,
                      label: strings.l10n.recentHistory,
                      selected: section == DesktopContentSection.history,
                      count: library.history.length,
                      onTap: () =>
                          onSelectSection!(DesktopContentSection.history),
                    ),
                  ],
                  if (onToggleTransfers != null)
                    navRow(
                      icon: Icons.swap_vert_rounded,
                      label: strings.l10n.transfersTitle,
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
                    strings.l10n.cloudSites,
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
                          strings.l10n.noCloudSitesYet,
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
                if (defaultLocalRoots.isNotEmpty ||
                    visibleLocalRoots.isNotEmpty) ...[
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
                            strings.l10n.localDrives3,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: scheme.primary,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        Builder(
                          builder: (btnCtx) => IconButton(
                            tooltip: strings.l10n.addOrRestoreLocalFolders,
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 24,
                              minHeight: 24,
                            ),
                            iconSize: 16,
                            color: scheme.onSurfaceVariant,
                            onPressed: () {
                              final box =
                                  btnCtx.findRenderObject() as RenderBox?;
                              final pos = box == null
                                  ? const Offset(200, 320)
                                  : box.localToGlobal(
                                      Offset(box.size.width, box.size.height),
                                    );
                              unawaited(
                                showManageLocalRootsMenu(context, ref, pos),
                              );
                            },
                            icon: const Icon(Icons.add_rounded),
                          ),
                        ),
                      ],
                    ),
                  ),
                  for (final item in visibleLocalRoots)
                    _wrapSidebarLocationTarget(
                      dstServerId: kLocalServerId,
                      targetPath: item.root.path,
                      child: _SidebarLocalRootRow(
                        label: localLabel(item.root),
                        icon: localRootIcon(item.root.kind),
                        path: item.root.path,
                        selected:
                            section == DesktopContentSection.files &&
                            activeId == kLocalServerId &&
                            currentPath == item.root.path,
                        removeTooltip: strings.l10n.removeFromSidebar,
                        onTap: () {
                          if (onOpenLocation != null) {
                            onOpenLocation!(kLocalServerId, item.root.path);
                            return;
                          }
                          onSelectSection?.call(DesktopContentSection.files);
                          ref
                              .read(activeServerIdProvider.notifier)
                              .select(kLocalServerId);
                          ref
                              .read(browserProvider.notifier)
                              .navigateTo(item.root.path);
                        },
                        onRemove: () => removeManagedLocalRoot(ref, item),
                        onContextMenu: (pos) => unawaited(
                          _showLocalRootContextMenu(context, ref, pos, item),
                        ),
                      ),
                    ),
                ],
              ],
            ),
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
            _wrapSidebarLocationTarget(
              dstServerId: activeId,
              targetPath: pinned.path,
              child: ListTile(
                visualDensity: VisualDensity.compact,
                leading: const Icon(Icons.push_pin_outlined, size: 17),
                title: Text(
                  pinned.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: IconButton(
                  tooltip: strings.l10n.unpin,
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
                  if (onOpenLocation == null) {
                    onSelectSection?.call(DesktopContentSection.files);
                  }
                  onOpenPinned(pinned.path);
                },
              ),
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

  Widget _wrapSidebarLocationTarget({
    required String? dstServerId,
    required String targetPath,
    required Widget child,
  }) {
    var result = child;
    if (dstServerId != null && onMiddleClickLocation != null) {
      result = DesktopMiddleClickDetector(
        onMiddleClick: () => onMiddleClickLocation!(dstServerId, targetPath),
        child: result,
      );
    }
    if (dstServerId != null && onDropToLocation != null) {
      result = DesktopSidebarDropTarget(
        dstServerId: dstServerId,
        targetPath: targetPath,
        onAcceptDrop: (payload, dstSid, dstDir, isMove) =>
            unawaited(onDropToLocation!(payload, dstSid, dstDir, isMove)),
        child: result,
      );
    }
    return result;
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
    final isDark = theme.brightness == Brightness.dark;
    final sidecarDotColor = sidecarState == null
        ? null
        : sidecarState.isRunning
        ? (isDark ? const Color(0xFF10B981) : const Color(0xFF047857))
        : sidecarState.isTransitioning
        ? (isDark ? const Color(0xFFF59E0B) : const Color(0xFFB45309))
        : (isDark
              ? scheme.onSurfaceVariant.withValues(alpha: 0.55)
              : const Color(0xFF475569));
    final subtitleText = isLocalSidecar && sidecarState != null
        ? (sidecarState.isRunning
              ? (strings.l10n.localEngineRunning)
              : sidecarState.isTransitioning
              ? (strings.l10n.localEngineStarting)
              : (strings.l10n.localEngineStopped))
        : (isReadOnly ? '$proto · ${strings.l10n.ro}' : proto);

    return _wrapSidebarLocationTarget(
      dstServerId: server.id,
      targetPath: '/',
      child: _SidebarSiteRow(
        server: server,
        selected: selected,
        isLocalSidecar: isLocalSidecar,
        sidecarState: sidecarState,
        sidecarDotColor: sidecarDotColor,
        subtitleText: subtitleText,
        actionsTooltip: strings.l10n.siteActionsTooltip,
        onTap: () {
          if (onOpenLocation != null) {
            onOpenLocation!(server.id, '/');
            return;
          }
          onSelectSection?.call(DesktopContentSection.files);
          ref.read(activeServerIdProvider.notifier).select(server.id);
          ref.read(browserProvider.notifier).navigateTo('/');
        },
        onContextMenu: (pos) => _showSiteContextMenu(context, ref, pos, server),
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
                  ? (strings.l10n.stopLocalEngine)
                  : (strings.l10n.startLocalEngine),
              icon: sidecarState.isRunning
                  ? Icons.stop_circle_outlined
                  : Icons.play_arrow_rounded,
            ),
          ),
          if (sidecarState.isRunning)
            OrbisMenuAction(
              OrbisMenuItem(
                id: 'sidecar_webui',
                label: strings.l10n.openWebuiAdmin2,
                icon: Icons.open_in_browser_rounded,
              ),
            ),
          OrbisMenuAction(
            OrbisMenuItem(
              id: 'sidecar_console',
              label: strings.l10n.localEngineConsole,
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
      final messenger = ScaffoldMessenger.maybeOf(context);
      final serverListNotifier = ref.read(serverListProvider.notifier);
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
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.error,
                foregroundColor: Theme.of(ctx).colorScheme.onError,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(strings.delete),
            ),
          ],
        ),
      );
      if (confirmed == true) {
        await serverListNotifier.remove(server.id);
        if (messenger != null && messenger.mounted) {
          messenger.hideCurrentSnackBar();
        }
      }
    }
  }

  Future<void> _showLocalRootContextMenu(
    BuildContext context,
    WidgetRef ref,
    Offset position,
    ManagedLocalRootEntry item,
  ) async {
    final strings = ref.read(appStringsProvider);
    final action = await showOrbisFrostedMenu(
      context: context,
      anchorPosition: position,
      entries: <OrbisMenuEntry>[
        OrbisMenuAction(
          OrbisMenuItem(
            id: 'remove',
            label: strings.l10n.removeFromSidebar2,
            icon: Icons.close_rounded,
          ),
        ),
      ],
      minWidth: 168,
      maxWidth: 210,
    );
    if (action == 'remove') {
      removeManagedLocalRoot(ref, item);
    }
  }
}

class _SidebarSiteRow extends StatefulWidget {
  const _SidebarSiteRow({
    required this.server,
    required this.selected,
    required this.isLocalSidecar,
    required this.sidecarState,
    required this.sidecarDotColor,
    required this.subtitleText,
    required this.actionsTooltip,
    required this.onTap,
    required this.onContextMenu,
  });

  final ServerConfig server;
  final bool selected;
  final bool isLocalSidecar;
  final LocalOpenListState? sidecarState;
  final Color? sidecarDotColor;
  final String subtitleText;
  final String actionsTooltip;
  final VoidCallback onTap;
  final ValueChanged<Offset> onContextMenu;

  @override
  State<_SidebarSiteRow> createState() => _SidebarSiteRowState();
}

class _SidebarSiteRowState extends State<_SidebarSiteRow> {
  bool _hovered = false;
  bool _focused = false;

  Offset _rowMenuAnchor(BuildContext ctx) {
    final box = ctx.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return const Offset(220, 160);
    return box.localToGlobal(Offset(box.size.width - 8, box.size.height * 0.7));
  }

  KeyEventResult _handleKey(BuildContext ctx, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final isContextKey =
        key == LogicalKeyboardKey.contextMenu ||
        (key == LogicalKeyboardKey.f10 &&
            HardwareKeyboard.instance.isShiftPressed);
    if (isContextKey) {
      widget.onContextMenu(_rowMenuAnchor(ctx));
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final showMenuBtn = _hovered || _focused;
    return Semantics(
      selected: widget.selected,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Builder(
          builder: (rowCtx) => Focus(
            canRequestFocus: false,
            onFocusChange: (focused) {
              if (_focused != focused && mounted) {
                setState(() => _focused = focused);
              }
            },
            onKeyEvent: (_, event) => _handleKey(rowCtx, event),
            child: MouseRegion(
              onEnter: (_) => setState(() => _hovered = true),
              onExit: (_) => setState(() => _hovered = false),
              child: GestureDetector(
                onSecondaryTapDown: (details) {
                  if (DesktopDragCancelGuard.isSecondaryTapSuppressed) return;
                  widget.onContextMenu(details.globalPosition);
                },
                child: Material(
                  color: widget.selected
                      ? scheme.primary.withValues(alpha: 0.14)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                    onTap: widget.onTap,
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(9, 7, 3, 7),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                        border: Border.all(
                          color: _focused
                              ? AppTheme.focusBorder(context)
                              : widget.selected
                              ? scheme.primary.withValues(alpha: 0.28)
                              : Colors.transparent,
                          width: 1.8,
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 3,
                            height: 20,
                            decoration: BoxDecoration(
                              color: widget.selected
                                  ? scheme.primary
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Icon(
                                widget.isLocalSidecar
                                    ? Icons.hub_rounded
                                    : switch (widget.server.serverType) {
                                        ServerType.openList =>
                                          Icons.cloud_outlined,
                                        ServerType.webDav => Icons.dns_outlined,
                                      },
                                size: 18,
                                color: widget.selected
                                    ? scheme.primary
                                    : scheme.onSurfaceVariant,
                              ),
                              if (widget.sidecarDotColor != null)
                                Positioned(
                                  right: -2,
                                  bottom: -2,
                                  child: Container(
                                    width: 8,
                                    height: 8,
                                    decoration: BoxDecoration(
                                      color: widget.sidecarDotColor,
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
                                  widget.server.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: widget.selected
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                  ),
                                ),
                                Text(
                                  widget.subtitleText,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color:
                                        widget.sidecarState?.isRunning == true
                                        ? (theme.brightness == Brightness.dark
                                              ? const Color(0xFF34D399)
                                              : const Color(0xFF047857))
                                        : scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (showMenuBtn)
                            Builder(
                              builder: (btnCtx) => IconButton(
                                tooltip: widget.actionsTooltip,
                                visualDensity: VisualDensity.compact,
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                  minWidth: 24,
                                  minHeight: 24,
                                ),
                                iconSize: 16,
                                color: scheme.onSurfaceVariant,
                                onPressed: () {
                                  final box =
                                      btnCtx.findRenderObject() as RenderBox?;
                                  final anchor = box != null
                                      ? box.localToGlobal(
                                          Offset(
                                            box.size.width,
                                            box.size.height,
                                          ),
                                        )
                                      : _rowMenuAnchor(rowCtx);
                                  widget.onContextMenu(anchor);
                                },
                                icon: const Icon(Icons.more_vert_rounded),
                              ),
                            )
                          else
                            const SizedBox(width: 24, height: 24),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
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
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final showRemove = _hovered || _focused;
    return Semantics(
      selected: widget.selected,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: Builder(
          builder: (rowCtx) => Focus(
            canRequestFocus: false,
            onFocusChange: (focused) {
              if (_focused != focused && mounted) {
                setState(() => _focused = focused);
              }
            },
            onKeyEvent: (_, event) {
              if (event is! KeyDownEvent) return KeyEventResult.ignored;
              final key = event.logicalKey;
              final isContextKey =
                  key == LogicalKeyboardKey.contextMenu ||
                  (key == LogicalKeyboardKey.f10 &&
                      HardwareKeyboard.instance.isShiftPressed);
              if (isContextKey) {
                final box = rowCtx.findRenderObject() as RenderBox?;
                final anchor = box != null
                    ? box.localToGlobal(
                        Offset(box.size.width - 8, box.size.height * 0.7),
                      )
                    : const Offset(220, 220);
                widget.onContextMenu(anchor);
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: MouseRegion(
              onEnter: (_) => setState(() => _hovered = true),
              onExit: (_) => setState(() => _hovered = false),
              child: GestureDetector(
                onSecondaryTapDown: (d) {
                  if (DesktopDragCancelGuard.isSecondaryTapSuppressed) return;
                  widget.onContextMenu(d.globalPosition);
                },
                child: Material(
                  color: widget.selected
                      ? scheme.primary.withValues(alpha: 0.14)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                    onTap: widget.onTap,
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(9, 5, 3, 5),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                        border: Border.all(
                          color: _focused
                              ? AppTheme.focusBorder(context)
                              : widget.selected
                              ? scheme.primary.withValues(alpha: 0.28)
                              : Colors.transparent,
                          width: 1.8,
                        ),
                      ),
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
                          if (showRemove)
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
          ),
        ),
      ),
    );
  }
}
