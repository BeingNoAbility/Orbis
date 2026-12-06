import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/src/rust/models.dart';

/// Inline configured-sites switcher list rendered inside Mobile Files tab.
class MobileInlineServersView extends ConsumerWidget {
  /// Creates the inline servers overview.
  const MobileInlineServersView({
    required this.strings,
    required this.servers,
    required this.activeServer,
    required this.onSelectServer,
    this.isLocalActive = false,
    this.onSelectLocal,
    super.key,
  });

  final AppStrings strings;
  final List<ServerConfig> servers;
  final ServerConfig? activeServer;
  final ValueChanged<ServerConfig> onSelectServer;
  final bool isLocalActive;
  final VoidCallback? onSelectLocal;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasAllFiles = ref.watch(allFilesPermissionProvider).value ?? true;
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 96),
      children: [
        if (onSelectLocal != null) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
            child: Text(
              strings.isZh ? '本机设备' : 'This Device',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
                color: scheme.primary,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: AppTheme.frostedPanel(
              context,
              borderRadius: AppTheme.radiusLg,
              child: ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 6,
                ),
                leading: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color:
                        (isLocalActive
                                ? scheme.primary
                                : scheme.surfaceContainerHighest)
                            .withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.smartphone_rounded,
                    color: isLocalActive
                        ? scheme.primary
                        : scheme.onSurfaceVariant,
                  ),
                ),
                title: Text(
                  strings.isZh ? '本机存储' : 'Local Storage',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
                subtitle: Text(
                  hasAllFiles
                      ? (strings.isZh
                            ? '全盘文件管理已就绪 · 支持与云盘双向互传'
                            : 'Full local storage access · Copy/Move with cloud sites')
                      : (strings.isZh
                            ? '点击授予全盘文件管理权限'
                            : 'Tap to grant full storage access'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                trailing: Icon(
                  Icons.chevron_right_rounded,
                  color: scheme.onSurfaceVariant,
                ),
                onTap: onSelectLocal,
              ),
            ),
          ),
        ],
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 4, 10),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  strings.isZh ? '已配置站点' : 'Configured Sites',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              FilledButton.icon(
                onPressed: () => ServerFormDialog.show(context),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text(strings.addSite),
              ),
            ],
          ),
        ),
        for (final srv in servers)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: AppTheme.frostedPanel(
              context,
              borderRadius: AppTheme.radiusLg,
              child: ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 6,
                ),
                leading: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color:
                        (srv.id == activeServer?.id
                                ? scheme.primary
                                : scheme.surfaceContainerHighest)
                            .withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    srv.serverType == ServerType.openList
                        ? Icons.cloud_outlined
                        : Icons.dns_outlined,
                    color: srv.id == activeServer?.id
                        ? scheme.primary
                        : scheme.onSurfaceVariant,
                  ),
                ),
                title: Text(
                  srv.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
                subtitle: Text(
                  '${srv.serverType == ServerType.openList ? 'OpenList' : 'WebDAV'} · ${srv.baseUrl}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: strings.editSite,
                      icon: const Icon(Icons.edit_outlined, size: 20),
                      onPressed: () =>
                          ServerFormDialog.show(context, existing: srv),
                    ),
                    IconButton(
                      tooltip: strings.delete,
                      icon: Icon(
                        Icons.delete_outline_rounded,
                        size: 20,
                        color: scheme.error,
                      ),
                      onPressed: () =>
                          ref.read(serverListProvider.notifier).remove(srv.id),
                    ),
                  ],
                ),
                onTap: () => onSelectServer(srv),
              ),
            ),
          ),
      ],
    );
  }
}

/// First-run onboarding card shown when no sites have been configured yet.
class MobileOnboardingEmptyState extends StatelessWidget {
  /// Creates the onboarding card.
  const MobileOnboardingEmptyState({required this.strings, super.key});

  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: AppTheme.frostedPanel(
          context,
          borderRadius: AppTheme.radiusLg,
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppTheme.brandLogo(size: 76),
                const SizedBox(height: 16),
                Text(
                  strings.isZh ? '欢迎使用 Orbis' : 'Welcome to Orbis',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  strings.isZh ? '添加你的 OpenList 或 WebDAV 站点，即可直接浏览与播放媒体文件。' : 'Add your OpenList or WebDAV server to start browsing and streaming.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: () => ServerFormDialog.show(context),
                  icon: const Icon(Icons.add_rounded),
                  label: Text(strings.isZh ? '添加第一个站点' : 'Add your first site'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Bottom sheet site picker for Mobile shell.
Future<void> showMobileSitesSheet(BuildContext context, AppStrings strings) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => Consumer(
      builder: (ctx, sheetRef, _) {
        final servers = sheetRef.watch(serverListProvider).value ?? const [];
        final activeId = sheetRef.watch(activeServerIdProvider);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  strings.sitesTooltip,
                  style: Theme.of(ctx).textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                if (servers.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Text(
                      strings.isZh ? '还没有添加任何站点' : 'No sites added yet',
                      textAlign: TextAlign.center,
                    ),
                  )
                else
                  for (final server in servers)
                    ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                      leading: Icon(
                        switch (server.serverType) {
                          ServerType.openList => Icons.cloud_outlined,
                          ServerType.webDav => Icons.dns_outlined,
                        },
                        color: server.id == activeId
                            ? Theme.of(ctx).colorScheme.primary
                            : null,
                      ),
                      title: Text(
                        server.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: server.id == activeId
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                      ),
                      subtitle: Text(
                        server.baseUrl,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: strings.editSite,
                            icon: const Icon(Icons.edit_outlined, size: 18),
                            onPressed: () async {
                              Navigator.of(ctx).pop();
                              await ServerFormDialog.show(
                                context,
                                existing: server,
                              );
                            },
                          ),
                          IconButton(
                            tooltip: strings.deleteSite,
                            icon: Icon(
                              Icons.delete_outline,
                              size: 18,
                              color: Theme.of(ctx).colorScheme.error,
                            ),
                            onPressed: () async {
                              await sheetRef
                                  .read(serverListProvider.notifier)
                                  .remove(server.id);
                            },
                          ),
                        ],
                      ),
                      onTap: () {
                        sheetRef
                            .read(activeServerIdProvider.notifier)
                            .select(server.id);
                        unawaited(
                          sheetRef
                              .read(browserProvider.notifier)
                              .navigateTo('/'),
                        );
                        Navigator.of(ctx).pop();
                      },
                    ),
                const SizedBox(height: 10),
                FilledButton.icon(
                  onPressed: () async {
                    Navigator.of(ctx).pop();
                    await ServerFormDialog.show(context);
                  },
                  icon: const Icon(Icons.add_rounded),
                  label: Text(strings.addSite),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
