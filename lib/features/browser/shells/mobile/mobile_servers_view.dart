import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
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
              strings.l10n.thisDevice,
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
              enableBlur: false,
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
                  strings.l10n.localStorage,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
                subtitle: Text(
                  hasAllFiles
                      ? (strings.l10n.fullLocalStorageAccessCopy)
                      : (strings.l10n.tapToGrantFullStorage),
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
                  strings.l10n.configuredSites,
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
              enableBlur: false,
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
                      onPressed: () async {
                        final confirmed = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: Text(strings.confirmDeleteTitle),
                            content: Text(strings.confirmDeleteBody(srv.name)),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.of(ctx).pop(false),
                                child: Text(strings.cancel),
                              ),
                              FilledButton(
                                style: FilledButton.styleFrom(
                                  backgroundColor: scheme.error,
                                  foregroundColor: scheme.onError,
                                ),
                                onPressed: () => Navigator.of(ctx).pop(true),
                                child: Text(strings.delete),
                              ),
                            ],
                          ),
                        );
                        if (confirmed == true) {
                          await ref
                              .read(serverListProvider.notifier)
                              .remove(srv.id);
                        }
                      },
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
                  strings.l10n.welcomeToOrbis,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  strings.l10n.addYourOpenlistOrWebdav,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: () => ServerFormDialog.show(context),
                  icon: const Icon(Icons.add_rounded),
                  label: Text(strings.l10n.addYourFirstSite),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
