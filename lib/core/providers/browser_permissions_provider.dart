import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/directory_pane_notifier.dart';
import 'package:orbis/core/providers/local_openlist_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/src/rust/models.dart';

/// Synchronous effective permissions for the currently viewed directory of [paneId].
final paneDirectoryPermissionsProvider =
    Provider.family<AccountPermissions, BrowserPaneId>((ref, paneId) {
      final serverId = ref.watch(paneServerIdProvider(paneId));
      if (serverId == null) return defaultAccountPermissions;
      if (serverId == kLocalServerId) {
        final currentPath = ref.watch(
          directoryPaneProvider(paneId).select((s) => s.path),
        );
        return ref
                .watch(
                  pathPermissionsProvider((
                    serverId: kLocalServerId,
                    path: currentPath,
                  )),
                )
                .value ??
            loadingReadOnlyPermissions;
      }
      if (serverId == kLocalOpenListServerId &&
          !ref.watch(localOpenListProvider.select((s) => s.isRunning))) {
        return loadingReadOnlyPermissions;
      }
      return ref.watch(serverPermissionsProvider(serverId)).value ??
          loadingReadOnlyPermissions;
    });

/// Synchronous effective permissions for the currently viewed directory.
///
/// Mirrors [activeServerPermissionsProvider] for remote sites and reflects real
/// host filesystem writability when browsing local storage (`kLocalServerId`).
final activeDirectoryPermissionsProvider = Provider<AccountPermissions>(
  (ref) => ref.watch(paneDirectoryPermissionsProvider(BrowserPaneId.primary)),
);
