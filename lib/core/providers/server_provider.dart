import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/core/platform/android_platform_bridge.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/src/rust/models.dart';

/// Virtual server ID matching Rust `LOCAL_SERVER_ID` for first-class local storage.
const String kLocalServerId = '__local__';

/// All configured sites, with passwords transparently migrated to OS Keychain
/// (`SecretStore`) and hydrated into Rust's in-memory secret map (`setServerSecret`).
class ServerListNotifier extends AsyncNotifier<List<ServerConfig>> {
  static const String _folderVaultKeySlot = '__folder_vault_key__';

  Future<void> _hydrateFolderVaultKey({
    required CoreRepository repository,
    required SecretStore secretStore,
  }) async {
    try {
      var hexKey = await secretStore.readPassword(_folderVaultKeySlot);
      if (hexKey == null || hexKey.length != 64) {
        final rng = Random.secure();
        final buf = StringBuffer();
        for (var i = 0; i < 32; i++) {
          buf.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
        }
        hexKey = buf.toString();
        await secretStore.writePassword(_folderVaultKeySlot, hexKey);
      }
      await repository.setFolderVaultKey(hexKey);
    } catch (_) {
      // Non-fatal: DB falls back to reading existing rows if key hydration fails.
    }
  }

  @override
  Future<List<ServerConfig>> build() async {
    final repository = ref.read(coreRepositoryProvider);
    final secretStore = ref.read(secretStoreProvider);
    await _hydrateFolderVaultKey(
      repository: repository,
      secretStore: secretStore,
    );
    final rawServers = await repository.listServers();
    final servers = await _hydrateAndMigrate(
      rawServers,
      repository: repository,
      secretStore: secretStore,
    );
    _ensureActiveServer(servers);
    return servers;
  }

  static ServerConfig _withPassword(ServerConfig config, String password) {
    return ServerConfig(
      id: config.id,
      name: config.name,
      serverType: config.serverType,
      baseUrl: config.baseUrl,
      username: config.username,
      password: password,
      rootPath: config.rootPath,
      allowInsecureTls: config.allowInsecureTls,
      maxConcurrency: config.maxConcurrency,
      createdAt: config.createdAt,
      updatedAt: config.updatedAt,
    );
  }

  /// Migrates legacy plaintext SQLite passwords into the OS Keychain, scrubs
  /// `servers.password` in SQLite when the keychain is persistent, and hydrates
  /// Rust's in-memory secret vault so storage providers authenticate seamlessly.
  Future<List<ServerConfig>> _hydrateAndMigrate(
    List<ServerConfig> rawServers, {
    required CoreRepository repository,
    required SecretStore secretStore,
  }) async {
    if (rawServers.isEmpty) return const <ServerConfig>[];
    final result = await Future.wait(
      rawServers.map((server) async {
        if (server.password.isNotEmpty) {
          final secret = server.password;
          await secretStore.writePassword(server.id, secret);
          await repository.setServerSecret(
            serverId: server.id,
            password: secret,
          );
          if (secretStore.isPersistent) {
            final scrubbed = _withPassword(server, '');
            try {
              await repository.upsertServer(scrubbed);
              return scrubbed;
            } catch (_) {
              return server;
            }
          }
          return server;
        }
        final secret = await secretStore.readPassword(server.id);
        if (secret != null && secret.isNotEmpty) {
          await repository.setServerSecret(
            serverId: server.id,
            password: secret,
          );
        }
        return server;
      }),
    );
    return List<ServerConfig>.unmodifiable(result);
  }

  /// Ensures an active site is selected automatically on startup (restoring
  /// `lastActiveServerId` when present, otherwise picking the first site).
  void _ensureActiveServer(List<ServerConfig> servers) {
    if (!ref.mounted || servers.isEmpty) return;
    final currentActive = ref.read(activeServerIdProvider);
    if (currentActive == kLocalServerId ||
        (currentActive != null && servers.any((s) => s.id == currentActive))) {
      return;
    }
    final preferred = ref.read(appSettingsProvider).lastActiveServerId;
    final match =
        preferred != null &&
            (preferred == kLocalServerId ||
                servers.any((s) => s.id == preferred))
        ? preferred
        : servers.first.id;
    Future<void>.microtask(() {
      if (!ref.mounted) return;
      final latest = ref.read(activeServerIdProvider);
      if (latest == null ||
          (latest != kLocalServerId && !servers.any((s) => s.id == latest))) {
        ref.read(activeServerIdProvider.notifier).select(match);
      }
    });
  }

  /// Re-reads the site list from the core and re-hydrates keychain secrets.
  Future<void> reload() async {
    state = const AsyncValue<List<ServerConfig>>.loading();
    final repository = ref.read(coreRepositoryProvider);
    final secretStore = ref.read(secretStoreProvider);
    final servers = await AsyncValue.guard(() async {
      final raw = await repository.listServers();
      return _hydrateAndMigrate(
        raw,
        repository: repository,
        secretStore: secretStore,
      );
    });
    if (!ref.mounted) return;
    state = servers;
    final list = servers.value;
    if (list != null) {
      _ensureActiveServer(list);
    }
  }

  /// Inserts or updates a site, persisting its password in the OS keychain
  /// (and scrubbing SQLite whenever the OS keychain is persistent), hydrating
  /// Rust's in-memory vault, and activating the site when new.
  Future<ServerConfig> save(ServerConfig config) async {
    final repository = ref.read(coreRepositoryProvider);
    final secretStore = ref.read(secretStoreProvider);
    final rawPassword = config.password;

    // Never write plaintext passwords to SQLite first; upsert scrubbed metadata
    // to obtain/preserve the normalized site ID.
    var stored = await repository.upsertServer(_withPassword(config, ''));

    if (rawPassword.isNotEmpty) {
      await secretStore.writePassword(stored.id, rawPassword);
      await repository.setServerSecret(
        serverId: stored.id,
        password: rawPassword,
      );
      // Only fall back to SQLite storage on headless Linux hosts without a
      // persistent keyring daemon so users do not lose credentials on reboot.
      if (!secretStore.isPersistent) {
        stored = await repository.upsertServer(
          _withPassword(stored, rawPassword),
        );
      }
    } else {
      await secretStore.deletePassword(stored.id);
      await repository.clearServerSecret(stored.id);
    }

    if (!ref.mounted) return stored;
    final current = state.value ?? const <ServerConfig>[];
    final wasNew = !current.any((s) => s.id == stored.id);
    final next = <ServerConfig>[
      for (final server in current)
        if (server.id != stored.id) server,
      stored,
    ];
    state = AsyncValue<List<ServerConfig>>.data(next);
    // Invalidate cached permissions so credential/account edits reflect immediately.
    ref.invalidate(serverPermissionsProvider(stored.id));
    if (wasNew || ref.read(activeServerIdProvider) == null) {
      ref.read(activeServerIdProvider.notifier).select(stored.id);
    }
    return stored;
  }

  /// Deletes a site and purges its password from both Rust RAM and OS keychain.
  Future<void> remove(String serverId) async {
    final repository = ref.read(coreRepositoryProvider);
    final secretStore = ref.read(secretStoreProvider);
    await repository.deleteServer(serverId);
    await repository.clearServerSecret(serverId);
    await secretStore.deletePassword(serverId);
    if (!ref.mounted) return;
    final current = state.value ?? const <ServerConfig>[];
    final remaining = current
        .where((server) => server.id != serverId)
        .toList(growable: false);
    state = AsyncValue<List<ServerConfig>>.data(remaining);
    if (ref.read(activeServerIdProvider) == serverId) {
      ref
          .read(activeServerIdProvider.notifier)
          .select(remaining.isNotEmpty ? remaining.first.id : null);
    }
  }
}

/// The site list.
final serverListProvider =
    AsyncNotifierProvider<ServerListNotifier, List<ServerConfig>>(
      ServerListNotifier.new,
    );

/// Id of the site currently being browsed (`null` when none is selected).
class ActiveServerIdNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  /// Selects a site and persists it as `lastActiveServerId`.
  void select(String? serverId) {
    if (state == serverId) return;
    state = serverId;
    ref.read(appSettingsProvider.notifier).setLastActiveServerId(serverId);
  }
}

/// Currently selected site.
final activeServerIdProvider =
    NotifierProvider<ActiveServerIdNotifier, String?>(
      ActiveServerIdNotifier.new,
    );

/// The full configuration of the selected site, if any.
final activeServerProvider = Provider<ServerConfig?>((ref) {
  final id = ref.watch(activeServerIdProvider);
  if (id == null) return null;
  final servers = ref.watch(serverListProvider).value;
  if (servers == null) return null;
  for (final server in servers) {
    if (server.id == id) return server;
  }
  return null;
});

/// Conservative read-only placeholder used while `/api/me` or WebDAV permissions
/// are still loading so read-only sites never flash enabled Upload/Delete buttons.
const AccountPermissions loadingReadOnlyPermissions = AccountPermissions(
  canWrite: false,
  canRename: false,
  canMove: false,
  canCopy: false,
  canDelete: false,
  canOfflineDl: false,
  isReadOnly: true,
);

/// Default permissive account permissions for local storage or explicit fallback.
const AccountPermissions defaultAccountPermissions = AccountPermissions(
  canWrite: true,
  canRename: true,
  canMove: true,
  canCopy: true,
  canDelete: true,
  canOfflineDl: false,
  isReadOnly: false,
);

/// Resolves and caches effective account permissions for [serverId].
///
/// Waits for [serverListProvider] so OS Keychain secrets are guaranteed to be
/// hydrated into Rust RAM before probing `/api/me` or WebDAV `OPTIONS`.
final serverPermissionsProvider =
    FutureProvider.family<AccountPermissions, String>((ref, serverId) async {
      try {
        if (serverId != kLocalServerId) {
          await ref.watch(serverListProvider.future);
        }
        return await ref
            .read(coreRepositoryProvider)
            .getServerPermissions(serverId);
      } catch (_) {
        return defaultAccountPermissions;
      }
    });

/// Resolves effective permissions for `(serverId, path)`.
///
/// For remote sites (`OpenList` / `WebDAV`) this delegates to account-level
/// [serverPermissionsProvider]; for host local storage (`kLocalServerId`) it
/// inspects the target host directory's writability.
final pathPermissionsProvider =
    FutureProvider.family<AccountPermissions, ({String serverId, String path})>(
      (ref, target) async {
        if (target.serverId != kLocalServerId) {
          return ref.watch(serverPermissionsProvider(target.serverId).future);
        }
        try {
          return await ref
              .read(coreRepositoryProvider)
              .getServerPermissions(target.serverId, path: target.path);
        } catch (_) {
          return defaultAccountPermissions;
        }
      },
    );

/// Returns true if transferring items from [srcServerId] into [dstServerId]
/// (with effective permissions [dstPerms]) is permitted.
///
/// - Same-site Move requires `dstPerms.canMove`.
/// - Same-site Copy requires `dstPerms.canCopy` on remote sites, or `dstPerms.canWrite` locally.
/// - Cross-site / Local ↔ Remote Copy or Move writes into destination, requiring `dstPerms.canWrite`.
bool canAcceptTransferInto({
  required String srcServerId,
  required String dstServerId,
  required bool isMove,
  required AccountPermissions dstPerms,
}) {
  if (srcServerId == dstServerId) {
    if (isMove) return dstPerms.canMove;
    return dstServerId == kLocalServerId ? dstPerms.canWrite : dstPerms.canCopy;
  }
  return dstPerms.canWrite;
}

/// Synchronous effective account-level permissions for the active site.
final activeServerPermissionsProvider = Provider<AccountPermissions>((ref) {
  final activeId = ref.watch(activeServerIdProvider);
  if (activeId == null || activeId == kLocalServerId) {
    return defaultAccountPermissions;
  }
  final asyncPerms = ref.watch(serverPermissionsProvider(activeId));
  // Fail-closed while loading so read-only sites never flicker write buttons.
  return asyncPerms.value ?? loadingReadOnlyPermissions;
});

/// True when the user is currently browsing host local storage (`__local__`).
final isLocalStorageActiveProvider = Provider<bool>(
  (ref) => ref.watch(activeServerIdProvider) == kLocalServerId,
);

/// Discovered local folders and mounted drives/volumes on the host OS.
final localRootsProvider = Provider<List<LocalRootEntry>>((ref) {
  try {
    return ref.watch(coreRepositoryProvider).listLocalRoots();
  } catch (_) {
    return const <LocalRootEntry>[];
  }
});

/// A visible local storage root paired with whether it is an OS-discovered
/// default location (`true`) or a user-pinned custom folder (`false`).
class ManagedLocalRootEntry {
  /// Creates a managed local root entry.
  const ManagedLocalRootEntry({required this.root, required this.isDefault});

  /// Underlying local root metadata.
  final LocalRootEntry root;

  /// True when discovered automatically by the host OS (hiding instead of deleting).
  final bool isDefault;
}

/// Single source of truth for user-visible local storage locations across
/// Sidebar, All Locations Hub, Split Pane, and Destination Picker.
final visibleLocalRootsProvider = Provider<List<ManagedLocalRootEntry>>((ref) {
  final defaultRoots = ref.watch(localRootsProvider);
  final (hiddenLocalRoots, customLocalRoots) = ref.watch(
    appSettingsProvider.select(
      (s) => (s.hiddenLocalRoots, s.customLocalRoots),
    ),
  );
  final hiddenSet = hiddenLocalRoots.toSet();
  final defaultPaths = defaultRoots.map((r) => r.path).toSet();
  final visibleDefaults = defaultRoots
      .where((r) => !hiddenSet.contains(r.path))
      .map((r) => ManagedLocalRootEntry(root: r, isDefault: true));
  final customEntries = customLocalRoots
      .where((p) => !defaultPaths.contains(p))
      .map((p) {
        final normalized = p.replaceAll('\\', '/');
        final parts = normalized
            .split('/')
            .where((s) => s.isNotEmpty)
            .toList(growable: false);
        final name = parts.isEmpty ? p : parts.last;
        return ManagedLocalRootEntry(
          root: LocalRootEntry(name: name, path: p, kind: 'folder'),
          isDefault: false,
        );
      });
  return List<ManagedLocalRootEntry>.unmodifiable(<ManagedLocalRootEntry>[
    ...visibleDefaults,
    ...customEntries,
  ]);
});

/// OS-discovered default local roots that the user has currently hidden.
final hiddenDefaultLocalRootsProvider = Provider<List<LocalRootEntry>>((ref) {
  final defaultRoots = ref.watch(localRootsProvider);
  final hiddenSet = ref
      .watch(appSettingsProvider.select((s) => s.hiddenLocalRoots))
      .toSet();
  return List<LocalRootEntry>.unmodifiable(
    defaultRoots.where((r) => hiddenSet.contains(r.path)),
  );
});

/// Reactive Android full-storage management permission state (`MANAGE_EXTERNAL_STORAGE`).
/// Always `true` on Desktop platforms.
class AllFilesPermissionNotifier extends AsyncNotifier<bool> {
  @override
  Future<bool> build() => AndroidPlatformBridge.hasAllFilesPermission();

  /// Re-checks system permission status (called on app resume).
  Future<void> refresh() async {
    final granted = await AndroidPlatformBridge.hasAllFilesPermission();
    if (!ref.mounted) return;
    state = AsyncValue.data(granted);
  }

  /// Launches Android's All Files Access settings screen and updates state.
  Future<bool> request() async {
    final granted = await AndroidPlatformBridge.requestAllFilesPermission();
    if (!ref.mounted) return granted;
    state = AsyncValue.data(granted);
    return granted;
  }
}

/// Global full-storage access permission provider.
final allFilesPermissionProvider =
    AsyncNotifierProvider<AllFilesPermissionNotifier, bool>(
      AllFilesPermissionNotifier.new,
    );
