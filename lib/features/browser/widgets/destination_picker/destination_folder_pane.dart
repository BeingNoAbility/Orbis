import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/breadcrumb_bar.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Right-hand (wide) or main (compact) folder browser pane for the destination
/// picker dialog, rendering the breadcrumb toolbar, permission/error banners,
/// and navigable subfolder list.
class DestinationFolderPane extends ConsumerWidget {
  /// Creates a destination folder browser pane.
  const DestinationFolderPane({
    required this.strings,
    required this.targetServerId,
    required this.targetPath,
    required this.serverName,
    required this.folders,
    required this.hasLoadedLocation,
    required this.loading,
    required this.targetPerms,
    required this.hasTargetPermission,
    required this.canCreateSubfolder,
    required this.sameSite,
    required this.isMove,
    required this.localOnly,
    required this.pickAnyLocation,
    required this.scrollController,
    required this.onGoUp,
    required this.onNavigatePath,
    required this.onRefresh,
    required this.onRetryInitialLoad,
    required this.onCreateSubfolder,
    required this.onDismissError,
    required this.onGrantAllFiles,
    this.error,
    this.padHorizontal = 14,
    super.key,
  });

  final AppLocalizations strings;
  final String targetServerId;
  final String targetPath;
  final String serverName;
  final List<FileEntry> folders;
  final bool hasLoadedLocation;
  final bool loading;
  final String? error;
  final AccountPermissions targetPerms;
  final bool hasTargetPermission;
  final bool canCreateSubfolder;
  final bool sameSite;
  final bool isMove;
  final bool localOnly;
  final bool pickAnyLocation;
  final ScrollController scrollController;
  final VoidCallback onGoUp;
  final ValueChanged<String> onNavigatePath;
  final VoidCallback onRefresh;
  final VoidCallback onRetryInitialLoad;
  final VoidCallback onCreateSubfolder;
  final VoidCallback onDismissError;
  final VoidCallback onGrantAllFiles;
  final double padHorizontal;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final needsAndroidAllFiles =
        localOnly &&
        ref.watch(isAndroidHostProvider) &&
        ref.watch(allFilesPermissionProvider).value == false;

    return Padding(
      padding: EdgeInsets.fromLTRB(padHorizontal, 12, padHorizontal, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildToolbar(context, ref),
          if (needsAndroidAllFiles ||
              (hasLoadedLocation && !hasTargetPermission)) ...[
            const SizedBox(height: 8),
            _buildPermissionBanner(
              theme,
              scheme,
              needsAndroidAllFiles: needsAndroidAllFiles,
            ),
          ],
          if (hasLoadedLocation && error != null) ...[
            const SizedBox(height: 8),
            _buildInlineErrorBanner(theme, scheme, error!),
          ],
          const SizedBox(height: 8),
          Expanded(child: _buildListingArea(theme, scheme)),
        ],
      ),
    );
  }

  Widget _buildToolbar(BuildContext context, WidgetRef ref) {
    final localRoots = ref.watch(localRootsProvider);
    final isAndroid = ref.watch(isAndroidHostProvider);
    final atRoot = isAtEffectiveRootPath(
      serverId: targetServerId,
      currentPath: targetPath,
      localRoots: localRoots,
      isAndroid: isAndroid,
    );
    final crumbParts = resolveBreadcrumbParts(
      serverId: targetServerId,
      currentPath: targetPath,
      localRoots: localRoots,
      isAndroid: isAndroid,
      l10n: strings,
    );
    final displayPath = crumbParts.relativeSegments.isEmpty
        ? '/'
        : '/${crumbParts.relativeSegments.join('/')}';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: AppTheme.panelSurface(context).withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        border: Border.all(color: AppTheme.hairline(context)),
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: strings.backToParent,
            visualDensity: VisualDensity.compact,
            iconSize: 18,
            onPressed: atRoot ? null : onGoUp,
            icon: const Icon(Icons.arrow_upward_rounded),
          ),
          Expanded(
            child: BreadcrumbBar(
              path: displayPath,
              rootLabel: crumbParts.rootLabel ?? serverName,
              compact: true,
              allowEdit: false,
              onNavigate: (nextRelPath) {
                final relSegs = nextRelPath
                    .split('/')
                    .where((s) => s.isNotEmpty)
                    .toList(growable: false);
                onNavigatePath(
                  joinBreadcrumbTarget(crumbParts.rootPath, relSegs),
                );
              },
            ),
          ),
          IconButton(
            tooltip: strings.refresh,
            visualDensity: VisualDensity.compact,
            iconSize: 17,
            onPressed: onRefresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
          if (!pickAnyLocation)
            IconButton(
              tooltip: (!hasLoadedLocation || targetPerms.canWrite)
                  ? strings.newFolder
                  : strings.readOnlyDestination,
              visualDensity: VisualDensity.compact,
              iconSize: 18,
              onPressed: canCreateSubfolder ? onCreateSubfolder : null,
              icon: const Icon(Icons.create_new_folder_outlined),
            ),
        ],
      ),
    );
  }

  Widget _buildPermissionBanner(
    ThemeData theme,
    ColorScheme scheme, {
    required bool needsAndroidAllFiles,
  }) {
    final message = needsAndroidAllFiles
        ? strings.downloadDirNeedAllFilesNotice
        : sameSite && !isMove && !targetPerms.canCopy
        ? strings.noSameSiteCopyPermission
        : strings.destinationIsReadOnlyChoose;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.errorContainer.withValues(alpha: 0.78),
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
      ),
      child: Row(
        children: [
          Icon(
            Icons.lock_outline_rounded,
            size: 16,
            color: scheme.onErrorContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onErrorContainer,
              ),
            ),
          ),
          if (needsAndroidAllFiles) ...[
            const SizedBox(width: 8),
            TextButton(
              onPressed: onGrantAllFiles,
              child: Text(
                strings.grantAllFilesAccess,
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildInlineErrorBanner(
    ThemeData theme,
    ColorScheme scheme,
    String message,
  ) {
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
      decoration: BoxDecoration(
        color: scheme.errorContainer.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
      ),
      child: Row(
        children: [
          Icon(
            Icons.error_outline_rounded,
            size: 16,
            color: scheme.onErrorContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onErrorContainer,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          IconButton(
            tooltip: strings.cancel,
            visualDensity: VisualDensity.compact,
            iconSize: 16,
            onPressed: onDismissError,
            icon: Icon(Icons.close_rounded, color: scheme.onErrorContainer),
          ),
        ],
      ),
    );
  }

  Widget _buildListingArea(ThemeData theme, ColorScheme scheme) {
    if (!hasLoadedLocation) {
      if (loading) {
        return const Center(child: CircularProgressIndicator());
      }
      if (error != null) {
        return Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.error_outline_rounded,
                  size: 34,
                  color: scheme.error,
                ),
                const SizedBox(height: 8),
                Text(
                  error!,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                  ),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: onRetryInitialLoad,
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: Text(strings.retry),
                ),
              ],
            ),
          ),
        );
      }
      return const SizedBox.shrink();
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        if (folders.isEmpty)
          _buildEmptySubfolders(theme, scheme)
        else
          _buildFolderList(theme, scheme),
        if (loading)
          const Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: IgnorePointer(child: LinearProgressIndicator(minHeight: 2)),
          ),
      ],
    );
  }

  Widget _buildEmptySubfolders(ThemeData theme, ColorScheme scheme) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.folder_open_rounded,
            size: 36,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
          ),
          const SizedBox(height: 8),
          Text(
            strings.noSubfoldersHereYouCan,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFolderList(ThemeData theme, ColorScheme scheme) {
    return Scrollbar(
      controller: scrollController,
      thumbVisibility: true,
      child: ListView.builder(
        controller: scrollController,
        itemCount: folders.length,
        itemExtent: 46,
        itemBuilder: (_, index) =>
            _buildFolderRow(theme, scheme, folders[index]),
      ),
    );
  }

  Widget _buildFolderRow(ThemeData theme, ColorScheme scheme, FileEntry dir) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          hoverColor: scheme.primary.withValues(alpha: 0.07),
          onTap: () => onNavigatePath(dir.path),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: OrbisPalettes.warningAccent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Icon(
                    Icons.folder_rounded,
                    size: 17,
                    color: OrbisPalettes.warningAccent,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    dir.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
