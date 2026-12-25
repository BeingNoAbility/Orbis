import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/library_lists.dart';
import 'package:orbis/features/browser/widgets/local_root_meta.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/features/browser/widgets/storage_capacity_bar.dart';
import 'package:orbis/features/servers/local_openlist_dialog.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/l10n/app_localizations.dart';

/// Top-level "All Locations" hub displayed when clicking **全部位置** in the
/// Desktop sidebar, clicking the root hub crumb, or navigating Up from `/`.
///
/// Surfaces every connected Cloud Site alongside Local Drives in unified
/// frosted cards so users can see and jump into any storage from one root page.
class DesktopAllLocationsHubView extends ConsumerWidget {
  /// Creates the hub view.
  const DesktopAllLocationsHubView({
    required this.onOpenSite,
    required this.onOpenLocalRoot,
    super.key,
  });

  /// Invoked when clicking a remote cloud site card.
  final ValueChanged<ServerConfig> onOpenSite;

  /// Invoked when clicking a local drive/folder card.
  final ValueChanged<LocalRootEntry> onOpenLocalRoot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appLocalizationsProvider);
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];
    final activeId = ref.watch(activeServerIdProvider);
    final defaultLocalRoots = ref.watch(localRootsProvider);
    final visibleLocalRoots = ref.watch(visibleLocalRootsProvider);
    final hiddenDefaults = ref.watch(hiddenDefaultLocalRootsProvider);
    final capsOverride = ref.watch(platformCapabilitiesOverrideProvider);
    final caps =
        capsOverride ??
        PlatformCapabilities.resolve(
          formFactor: AppFormFactor.desktop,
          platform: defaultTargetPlatform,
        );

    return ListView(
      padding: const EdgeInsets.fromLTRB(22, 18, 22, 24),
      children: [
        _buildHubHeader(context, theme, scheme, strings),
        const SizedBox(height: 20),
        _buildCloudSitesSection(
          context: context,
          theme: theme,
          scheme: scheme,
          strings: strings,
          servers: servers,
          activeId: activeId,
          caps: caps,
        ),
        if (defaultLocalRoots.isNotEmpty || visibleLocalRoots.isNotEmpty) ...[
          const SizedBox(height: 24),
          _buildLocalDrivesSection(
            context: context,
            ref: ref,
            strings: strings,
            visibleLocalRoots: visibleLocalRoots,
            hiddenDefaults: hiddenDefaults,
          ),
        ],
      ],
    );
  }

  Widget _buildHubHeader(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    AppLocalizations strings,
  ) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                strings.allLocations,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                strings.browseAllConnectedCloudSites,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        FilledButton.tonalIcon(
          onPressed: () => unawaited(ServerFormDialog.show(context)),
          icon: const Icon(Icons.add_rounded, size: 18),
          label: Text(strings.addSite),
        ),
      ],
    );
  }

  Widget _buildCloudSitesSection({
    required BuildContext context,
    required ThemeData theme,
    required ColorScheme scheme,
    required AppLocalizations strings,
    required List<ServerConfig> servers,
    required String? activeId,
    required PlatformCapabilities caps,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionLabel(
          icon: Icons.cloud_outlined,
          label: strings.cloudSitesCount(servers.length),
        ),
        const SizedBox(height: 10),
        if (servers.isEmpty)
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: AppTheme.panelSurface(context),
              borderRadius: BorderRadius.circular(AppTheme.radiusLg),
              border: Border.all(color: AppTheme.hairline(context)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.cloud_off_rounded,
                      size: 28,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Text(
                        strings.noCloudSitesYetConnect,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
                if (caps.supportsLocalOpenListSidecar) ...[
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: () =>
                            unawaited(LocalOpenListDialog.show(context)),
                        icon: const Icon(Icons.hub_rounded, size: 18),
                        label: Text(strings.localCloudAggregationService),
                      ),
                      OutlinedButton.icon(
                        onPressed: () =>
                            unawaited(ServerFormDialog.show(context)),
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: Text(strings.addSite),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          )
        else
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final server in servers)
                _HubSiteCard(
                  server: server,
                  active: server.id == activeId,
                  onTap: () => onOpenSite(server),
                ),
            ],
          ),
      ],
    );
  }

  Widget _buildLocalDrivesSection({
    required BuildContext context,
    required WidgetRef ref,
    required AppLocalizations strings,
    required List<ManagedLocalRootEntry> visibleLocalRoots,
    required List<LocalRootEntry> hiddenDefaults,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: _SectionLabel(
                icon: Icons.storage_rounded,
                label: strings.localDrivesCountHeader(visibleLocalRoots.length),
              ),
            ),
            Builder(
              builder: (btnCtx) => TextButton.icon(
                onPressed: () {
                  final box = btnCtx.findRenderObject() as RenderBox?;
                  final pos = box == null
                      ? const Offset(360, 320)
                      : box.localToGlobal(
                          Offset(box.size.width, box.size.height),
                        );
                  unawaited(showManageLocalRootsMenu(context, ref, pos));
                },
                icon: const Icon(Icons.add_rounded, size: 17),
                label: Text(strings.addOrRestoreLocalFolders),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (visibleLocalRoots.isEmpty)
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppTheme.panelSurface(context),
              borderRadius: BorderRadius.circular(AppTheme.radiusLg),
              border: Border.all(color: AppTheme.hairline(context)),
            ),
            child: Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton.icon(
                  onPressed: () async {
                    final picked = await NativeFileBridge.pickDirectoryPath(
                      title: strings.chooseFolderToPin,
                    );
                    if (picked != null && picked.trim().isNotEmpty) {
                      ref
                          .read(appSettingsProvider.notifier)
                          .addCustomLocalRoot(picked);
                    }
                  },
                  icon: const Icon(Icons.create_new_folder_outlined, size: 17),
                  label: Text(strings.pinLocalFolder),
                ),
                if (hiddenDefaults.isNotEmpty)
                  FilledButton.tonalIcon(
                    onPressed: () => ref
                        .read(appSettingsProvider.notifier)
                        .restoreAllLocalRoots(),
                    icon: const Icon(
                      Icons.settings_backup_restore_rounded,
                      size: 17,
                    ),
                    label: Text(strings.restoreAllDefaults),
                  ),
              ],
            ),
          )
        else
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final item in visibleLocalRoots)
                _HubLocalCard(
                  icon: localRootIcon(item.root.kind, rounded: true),
                  title: localRootLabel(item.root, strings),
                  path: item.root.path,
                  openLabel: strings.open,
                  removeLabel: strings.removeFromSidebarTitle,
                  removeTooltip: strings.removeFromSidebar,
                  onTap: () => onOpenLocalRoot(item.root),
                  onRemove: () => removeManagedLocalRoot(ref, item),
                ),
            ],
          ),
      ],
    );
  }
}

class _HubSiteCard extends ConsumerWidget {
  const _HubSiteCard({
    required this.server,
    required this.active,
    required this.onTap,
  });

  final ServerConfig server;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appLocalizationsProvider);
    final perms = ref.watch(serverPermissionsProvider(server.id)).value;
    final space = ref
        .watch(storageSpaceProvider((serverId: server.id, path: '/')))
        .value;
    final proto = server.serverType == ServerType.openList
        ? 'OpenList'
        : 'WebDAV';
    final isReadOnly = perms != null && perms.isReadOnly;

    return SizedBox(
      width: 276,
      child: GestureDetector(
        onSecondaryTapDown: (d) => unawaited(
          _showSiteCardMenu(context, ref, d.globalPosition, strings),
        ),
        child: Semantics(
          selected: active,
          child: Material(
            color: active
                ? scheme.primary.withValues(alpha: 0.11)
                : AppTheme.panelSurface(context),
            borderRadius: BorderRadius.circular(AppTheme.radiusLg),
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(AppTheme.radiusLg),
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppTheme.radiusLg),
                  border: Border.all(
                    color: active
                        ? scheme.primary.withValues(alpha: 0.4)
                        : AppTheme.hairline(context),
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: scheme.primary.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        server.serverType == ServerType.openList
                            ? Icons.cloud_outlined
                            : Icons.dns_outlined,
                        size: 22,
                        color: scheme.primary,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  server.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              if (isReadOnly)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: scheme.secondaryContainer.withValues(
                                      alpha: 0.85,
                                    ),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    strings.ro,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: scheme.onSecondaryContainer,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 11.0,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            proto,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            server.baseUrl,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          if (space != null && space.totalBytes > 0) ...[
                            const SizedBox(height: 8),
                            StorageCapacityBar(space: space, compact: true),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showSiteCardMenu(
    BuildContext context,
    WidgetRef ref,
    Offset anchorPosition,
    AppLocalizations strings,
  ) async {
    final action = await showOrbisFrostedMenu(
      context: context,
      anchorPosition: anchorPosition,
      entries: <OrbisMenuEntry>[
        OrbisMenuAction(
          OrbisMenuItem(
            id: 'open',
            label: strings.open,
            icon: Icons.folder_open_rounded,
          ),
        ),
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
            icon: Icons.delete_outline_rounded,
            destructive: true,
          ),
        ),
      ],
    );
    if (!context.mounted || action == null) return;
    if (action == 'open') {
      onTap();
    } else if (action == 'edit') {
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
}

class _HubLocalCard extends ConsumerWidget {
  const _HubLocalCard({
    required this.icon,
    required this.title,
    required this.path,
    required this.openLabel,
    required this.removeLabel,
    required this.removeTooltip,
    required this.onTap,
    required this.onRemove,
  });

  final IconData icon;
  final String title;
  final String path;
  final String openLabel;
  final String removeLabel;
  final String removeTooltip;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final space = ref
        .watch(storageSpaceProvider((serverId: kLocalServerId, path: path)))
        .value;
    final badgeColor = isDark
        ? OrbisPalettes.tealAccent
        : OrbisPalettes.infoLight;
    return SizedBox(
      width: 262,
      child: GestureDetector(
        onSecondaryTapDown: (d) async {
          final action = await showOrbisFrostedMenu(
            context: context,
            anchorPosition: d.globalPosition,
            entries: <OrbisMenuEntry>[
              OrbisMenuAction(
                OrbisMenuItem(
                  id: 'open',
                  label: openLabel,
                  icon: Icons.folder_open_rounded,
                ),
              ),
              const OrbisMenuDivider(),
              OrbisMenuAction(
                OrbisMenuItem(
                  id: 'remove',
                  label: removeLabel,
                  icon: Icons.close_rounded,
                ),
              ),
            ],
            minWidth: 168,
            maxWidth: 216,
          );
          if (action == 'open') {
            onTap();
          } else if (action == 'remove') {
            onRemove();
          }
        },
        child: Material(
          color: AppTheme.panelSurface(context),
          borderRadius: BorderRadius.circular(AppTheme.radiusLg),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(AppTheme.radiusLg),
            child: Container(
              padding: const EdgeInsets.fromLTRB(13, 11, 6, 11),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppTheme.radiusLg),
                border: Border.all(color: AppTheme.hairline(context)),
              ),
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: badgeColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(icon, size: 20, color: badgeColor),
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          path,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        if (space != null && space.totalBytes > 0) ...[
                          const SizedBox(height: 6),
                          StorageCapacityBar(space: space, compact: true),
                        ],
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: removeTooltip,
                    visualDensity: VisualDensity.compact,
                    iconSize: 16,
                    color: scheme.onSurfaceVariant,
                    onPressed: onRemove,
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      children: [
        Icon(icon, size: 16, color: scheme.primary),
        const SizedBox(width: 6),
        Text(
          label,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
            color: scheme.primary,
          ),
        ),
      ],
    );
  }
}

/// Unified Desktop Favorites & Recent History view surfaced directly from the
/// left sidebar (**收藏夹** / **最近访问**).
class DesktopLibraryView extends ConsumerWidget {
  /// Creates the desktop library view.
  const DesktopLibraryView({
    required this.activeTab,
    required this.onChangeTab,
    required this.onOpenFolder,
    required this.onOpenFile,
    super.key,
  });

  /// `0 = Favorites`, `1 = Recent History`.
  final int activeTab;

  /// Switches between Favorites (`0`) and History (`1`).
  final ValueChanged<int> onChangeTab;

  /// Navigates to `(serverId, path)` in the Files view.
  final void Function(String serverId, String path) onOpenFolder;

  /// Opens a file preview on `(serverId, entry)`.
  final void Function(String serverId, FileEntry entry) onOpenFile;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appLocalizationsProvider);
    final library = ref.watch(libraryProvider);
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
          child: Wrap(
            spacing: 12,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320, minWidth: 220),
                child: OrbisSegmentedPill<int>(
                  options: <OrbisSegmentOption<int>>[
                    OrbisSegmentOption<int>(
                      value: 0,
                      icon: Icons.star_rounded,
                      label: strings.favoritesCountHeader(
                        library.favorites.length,
                      ),
                    ),
                    OrbisSegmentOption<int>(
                      value: 1,
                      icon: Icons.history_rounded,
                      label: strings.history(library.history.length),
                    ),
                  ],
                  selected: activeTab,
                  onChanged: onChangeTab,
                ),
              ),
              if (activeTab == 1)
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    TextButton.icon(
                      onPressed: () => ref
                          .read(libraryProvider.notifier)
                          .setHistoryEnabled(!library.historyEnabled),
                      icon: Icon(
                        library.historyEnabled
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 16,
                      ),
                      label: Text(
                        library.historyEnabled
                            ? (strings.pauseHistoryShort)
                            : (strings.resumeHistoryShort),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: library.history.isEmpty
                          ? null
                          : () => ref
                                .read(libraryProvider.notifier)
                                .clearHistory(),
                      icon: const Icon(Icons.delete_sweep_outlined, size: 16),
                      label: Text(strings.clearHistory),
                    ),
                  ],
                ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: activeTab == 0
              ? SharedFavoritesList(
                  strings: strings,
                  library: library,
                  servers: servers,
                  emptyHint: strings.rightClickAnyFolderOr,
                  onTapFavorite: (fav) {
                    if (fav.isDir) {
                      onOpenFolder(fav.serverId, fav.path);
                    } else {
                      onOpenFile(fav.serverId, fav.toFileEntry());
                    }
                  },
                )
              : SharedHistoryList(
                  strings: strings,
                  library: library,
                  servers: servers,
                  showTimestamp: true,
                  onTapItem: (item) =>
                      onOpenFile(item.serverId, item.toFileEntry()),
                  onOpenEnclosingFolder: onOpenFolder,
                ),
        ),
      ],
    );
  }
}
