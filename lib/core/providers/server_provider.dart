import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/core/platform/android_platform_bridge.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/src/rust/models.dart';

/// Virtual server ID matching Rust `LOCAL_SERVER_ID` for first-class local storage.
const String kLocalServerId = '__local__';

/// Identifies an independent file-browser pane (primary Explorer / Mobile / TV
/// pane vs. Desktop Split View secondary pane).
enum BrowserPaneId {
  /// Primary browser pane (shared across Desktop primary tab, Mobile, and TV).
  primary,

  /// Secondary right-hand pane used in Desktop Split View.
  secondary,
}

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
        // Never fabricate an ephemeral RAM-only vault key when no persistent
        // OS Keychain is available — sealing rows with a volatile key would
        // render saved folder passwords permanently unreadable after restart.
        if (!secretStore.isPersistent) return;
        final rng = Random.secure();
        final buf = StringBuffer();
        for (var i = 0; i < 32; i++) {
          buf.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
        }
        hexKey = buf.toString();
        await secretStore.writePassword(_folderVaultKeySlot, hexKey);
      }
      await repository.setFolderVaultKey(hexKey);
    } on TransientSecretStoreException {
      // Transient Keystore/Keychain lock or timeout: NEVER regenerate and
      // overwrite the persisted folder vault key.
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
        // Hydrate persisted OpenList JWT session token and optional TOTP secret first
        // so subsequent provider construction immediately reuses the 2FA session.
        String? savedToken;
        try {
          savedToken = await secretStore.readAuthToken(server.id);
        } on TransientSecretStoreException {
          savedToken = null;
        }
        if (savedToken != null && savedToken.isNotEmpty) {
          await repository.setServerAuthToken(
            serverId: server.id,
            token: savedToken,
          );
        }
        String? savedTotp;
        try {
          savedTotp = await secretStore.readTotpSecret(server.id);
        } on TransientSecretStoreException {
          savedTotp = null;
        }
        if (savedTotp != null && savedTotp.isNotEmpty) {
          await repository.setServerTotpSecret(
            serverId: server.id,
            totpSecret: savedTotp,
          );
        }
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
        String? secret;
        try {
          secret = await secretStore.readPassword(server.id);
        } on TransientSecretStoreException {
          secret = null;
        }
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

  /// Inserts or updates a site, persisting its password (plus optional OpenList
  /// JWT session token and optional TOTP secret) in the OS keychain, hydrating
  /// Rust's in-memory vault, preserving existing display order on edit, and
  /// activating the site when newly created.
  Future<ServerConfig> save(
    ServerConfig config, {
    String? authToken,
    String? totpSecret,
    bool clearTotpSecret = false,
    bool clearAuthToken = false,
    bool preservePasswordWhenEmpty = false,
  }) async {
    final repository = ref.read(coreRepositoryProvider);
    final secretStore = ref.read(secretStoreProvider);
    final rawPassword = config.password;
    final previousList = state.value ?? const <ServerConfig>[];
    ServerConfig? previousServer;
    for (final s in previousList) {
      if (s.id == config.id && config.id.isNotEmpty) {
        previousServer = s;
        break;
      }
    }
    String? previousPassword;
    var previousPasswordReadFailed = false;
    if (previousServer != null) {
      try {
        previousPassword = await secretStore.readPassword(previousServer.id);
      } catch (_) {
        previousPasswordReadFailed = true;
        previousPassword = previousServer.password;
      }
    }
    final credentialsChanged =
        previousServer != null &&
        (previousServer.baseUrl.trim() != config.baseUrl.trim() ||
            previousServer.username.trim() != config.username.trim() ||
            previousServer.serverType != config.serverType ||
            (!preservePasswordWhenEmpty &&
                !previousPasswordReadFailed &&
                (previousPassword ?? '') != rawPassword));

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
    } else if (!preservePasswordWhenEmpty) {
      await secretStore.deletePassword(stored.id);
      await repository.clearServerSecret(stored.id);
    }

    // Persist & hydrate optional OpenList 2FA JWT session token; purge stale
    // JWT whenever credentials/URL/type changed or caller explicitly requests reset.
    final cleanToken = authToken?.trim();
    if (cleanToken != null && cleanToken.isNotEmpty) {
      await secretStore.writeAuthToken(stored.id, cleanToken);
      await repository.setServerAuthToken(
        serverId: stored.id,
        token: cleanToken,
      );
    } else if (clearAuthToken ||
        credentialsChanged ||
        config.serverType != ServerType.openList) {
      await secretStore.deleteAuthToken(stored.id);
      await repository.setServerAuthToken(serverId: stored.id, token: '');
    }

    // Persist & hydrate optional RFC 6238 TOTP secret.
    if (clearTotpSecret || config.serverType != ServerType.openList) {
      await secretStore.deleteTotpSecret(stored.id);
      await repository.setServerTotpSecret(serverId: stored.id, totpSecret: '');
    } else if (totpSecret != null) {
      final cleanTotp = totpSecret.trim();
      if (cleanTotp.isNotEmpty) {
        await secretStore.writeTotpSecret(stored.id, cleanTotp);
        await repository.setServerTotpSecret(
          serverId: stored.id,
          totpSecret: cleanTotp,
        );
      } else {
        await secretStore.deleteTotpSecret(stored.id);
        await repository.setServerTotpSecret(
          serverId: stored.id,
          totpSecret: '',
        );
      }
    }

    if (!ref.mounted) return stored;
    final current = state.value ?? const <ServerConfig>[];
    final existingIdx = current.indexWhere((s) => s.id == stored.id);
    final wasNew = existingIdx < 0;
    final next = List<ServerConfig>.of(current);
    if (wasNew) {
      next.add(stored);
    } else {
      next[existingIdx] = stored;
    }
    state = AsyncValue<List<ServerConfig>>.data(
      List<ServerConfig>.unmodifiable(next),
    );
    // Bump session epoch so derived permissions & capacity refresh without
    // creating a Riverpod 3 circular invalidation edge back to serverListProvider.
    ref.read(serverSessionEpochProvider.notifier).bump(stored.id);
    if (wasNew || ref.read(activeServerIdProvider) == null) {
      ref.read(activeServerIdProvider.notifier).select(stored.id);
    }
    return stored;
  }

  /// Persists a user-defined display ordering by moving the item at [fromIndex]
  /// to final 0-based position [toIndex] (matching `SliverReorderableList.onReorderItem`).
  Future<void> reorder(int fromIndex, int toIndex) async {
    final current = state.value;
    if (current == null || current.length <= 1) return;
    if (fromIndex < 0 || fromIndex >= current.length) return;
    final target = toIndex.clamp(0, current.length - 1);
    if (target == fromIndex) return;
    final next = List<ServerConfig>.of(current);
    final moved = next.removeAt(fromIndex);
    next.insert(target, moved);
    state = AsyncValue<List<ServerConfig>>.data(
      List<ServerConfig>.unmodifiable(next),
    );
    await ref
        .read(coreRepositoryProvider)
        .reorderServers(next.map((s) => s.id).toList(growable: false));
  }

  /// Submits a 6-digit OpenList 2FA OTP code for [serverId], persists the
  /// newly minted JWT into OS Keychain, and refreshes cached permissions/space.
  Future<void> submitTwoFactorCode({
    required String serverId,
    required String otpCode,
  }) async {
    final repository = ref.read(coreRepositoryProvider);
    final secretStore = ref.read(secretStoreProvider);
    final token = await repository.submitServer2fa(
      serverId: serverId,
      otpCode: otpCode.trim(),
    );
    if (token.isNotEmpty) {
      await secretStore.writeAuthToken(serverId, token);
    }
    if (!ref.mounted) return;
    ref.read(serverSessionEpochProvider.notifier).bump(serverId);
  }

  /// Deletes a site and purges its password, JWT, and TOTP secret from Rust RAM & OS keychain.
  Future<void> remove(String serverId) async {
    final repository = ref.read(coreRepositoryProvider);
    final secretStore = ref.read(secretStoreProvider);
    await repository.deleteServer(serverId);
    await repository.clearServerSecret(serverId);
    await secretStore.deletePassword(serverId);
    await secretStore.deleteAuthToken(serverId);
    await secretStore.deleteTotpSecret(serverId);
    if (!ref.mounted) return;
    final settings = ref.read(appSettingsProvider);
    if (settings.startupServerId == serverId) {
      ref
          .read(appSettingsProvider.notifier)
          .setStartupLocation(
            mode: StartupLocationMode.home,
            clearServerId: true,
            path: '/',
          );
    }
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

/// Id of the site currently browsed in Desktop Split View's secondary pane
/// (`null` when split view is closed or uninitialized).
class SecondaryPaneServerIdNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  /// Selects a site for the secondary pane without mutating `lastActiveServerId`.
  void select(String? serverId) {
    if (state == serverId) return;
    state = serverId;
  }
}

/// Currently selected site in Desktop Split View's secondary pane.
final secondaryPaneServerIdProvider =
    NotifierProvider<SecondaryPaneServerIdNotifier, String?>(
      SecondaryPaneServerIdNotifier.new,
    );

/// Active server ID scoped to [paneId] (`primary` reads [activeServerIdProvider],
/// `secondary` reads [secondaryPaneServerIdProvider]).
final paneServerIdProvider = Provider.family<String?, BrowserPaneId>((
  ref,
  paneId,
) {
  return paneId == BrowserPaneId.primary
      ? ref.watch(activeServerIdProvider)
      : ref.watch(secondaryPaneServerIdProvider);
});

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

/// Per-server monotonic revision bumped whenever credentials or a 2FA JWT
/// session changes so derived providers ([serverPermissionsProvider],
/// [storageSpaceProvider], [offlineDownloadToolsProvider]) refresh cleanly.
class ServerSessionEpochNotifier extends Notifier<Map<String, int>> {
  @override
  Map<String, int> build() => const <String, int>{};

  /// Advances the session epoch for [serverId].
  void bump(String serverId) {
    state = <String, int>{...state, serverId: (state[serverId] ?? 0) + 1};
  }
}

/// Public per-server session epoch watched by permissions, storage space, and offline tools.
final serverSessionEpochProvider =
    NotifierProvider<ServerSessionEpochNotifier, Map<String, int>>(
      ServerSessionEpochNotifier.new,
    );

/// Lightweight per-server storage-space refresh revision bumped on explicit
/// folder refresh or file mutations without forcing `/api/me` permission probes.
class StorageSpaceEpochNotifier extends Notifier<Map<String, int>> {
  @override
  Map<String, int> build() => const <String, int>{};

  /// Invalidates cached storage capacity for [serverId].
  void bump(String serverId) {
    state = <String, int>{...state, serverId: (state[serverId] ?? 0) + 1};
  }
}

/// Reactive revision watched by [storageSpaceProvider].
final storageSpaceEpochProvider =
    NotifierProvider<StorageSpaceEpochNotifier, Map<String, int>>(
      StorageSpaceEpochNotifier.new,
    );

/// Resolves and caches effective account permissions for [serverId].
///
/// Waits for [serverListProvider] so OS Keychain secrets are guaranteed to be
/// hydrated into Rust RAM before probing `/api/me` or WebDAV `OPTIONS`.
final serverPermissionsProvider =
    FutureProvider.family<AccountPermissions, String>((ref, serverId) async {
      ref.watch(serverSessionEpochProvider.select((m) => m[serverId] ?? 0));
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
/// Auto-disposed so browsing thousands of folders never leaks unbounded family entries.
final pathPermissionsProvider = FutureProvider.autoDispose
    .family<AccountPermissions, ({String serverId, String path})>((
      ref,
      target,
    ) async {
      if (target.serverId != kLocalServerId) {
        return ref.watch(serverPermissionsProvider(target.serverId).future);
      }
      // Re-evaluate local directory writability whenever Android's
      // All-Files Access permission transitions (denied -> granted), so
      // `/storage/emulated/0` never remains stuck showing a stale read-only
      // badge after the user grants storage access in System Settings.
      final hasAllFiles = ref.watch(
        allFilesPermissionProvider.select((v) => v.value),
      );
      final isAppPrivate = normalizeBoundaryPath(target.path)
          .contains('/Android/data/');
      if (hasAllFiles == false && !isAppPrivate) {
        return loadingReadOnlyPermissions;
      }
      try {
        return await ref
            .read(coreRepositoryProvider)
            .getServerPermissions(target.serverId, path: target.path);
      } catch (_) {
        return defaultAccountPermissions;
      }
    });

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
/// Watches Android full-storage permission changes so volumes refresh automatically on grant.
final localRootsProvider = Provider<List<LocalRootEntry>>((ref) {
  ref.watch(allFilesPermissionProvider.select((v) => v.value));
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

String _localRootDedupeKey(String path) {
  final norm = normalizeBoundaryPath(path);
  return (!kIsWeb && Platform.isWindows) ? norm.toLowerCase() : norm;
}

/// Single source of truth for user-visible local storage locations across
/// Sidebar, All Locations Hub, Split Pane, and Destination Picker.
final visibleLocalRootsProvider = Provider<List<ManagedLocalRootEntry>>((ref) {
  final defaultRoots = ref.watch(localRootsProvider);
  final (hiddenLocalRoots, customLocalRoots) = ref.watch(
    appSettingsProvider.select((s) => (s.hiddenLocalRoots, s.customLocalRoots)),
  );
  final hiddenSet = hiddenLocalRoots.map(_localRootDedupeKey).toSet();
  final seenKeys = <String>{};
  final visibleDefaults = <ManagedLocalRootEntry>[];
  for (final r in defaultRoots) {
    final key = _localRootDedupeKey(r.path);
    seenKeys.add(key);
    if (!hiddenSet.contains(key)) {
      visibleDefaults.add(ManagedLocalRootEntry(root: r, isDefault: true));
    }
  }
  final customEntries = <ManagedLocalRootEntry>[];
  for (final rawPath in customLocalRoots) {
    final normPath = normalizeBoundaryPath(rawPath);
    final key = _localRootDedupeKey(normPath);
    if (!seenKeys.add(key)) continue;
    final parts = normPath
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    final name = parts.isEmpty ? normPath : parts.last;
    customEntries.add(
      ManagedLocalRootEntry(
        root: LocalRootEntry(name: name, path: normPath, kind: 'folder'),
        isDefault: false,
      ),
    );
  }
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
      .map(_localRootDedupeKey)
      .toSet();
  return List<LocalRootEntry>.unmodifiable(
    defaultRoots.where((r) => hiddenSet.contains(_localRootDedupeKey(r.path))),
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

/// Resolves storage capacity (`total_bytes`, `used_bytes`, `free_bytes`) for a
/// local volume, OpenList site, or WebDAV site (`null` when unsupported or unavailable).
/// Auto-disposed so browsing many folders never leaks unbounded family entries.
final storageSpaceProvider = FutureProvider.autoDispose
    .family<StorageSpaceInfo?, ({String serverId, String path})>((
      ref,
      target,
    ) async {
      ref.watch(
        serverSessionEpochProvider.select((m) => m[target.serverId] ?? 0),
      );
      ref.watch(
        storageSpaceEpochProvider.select((m) => m[target.serverId] ?? 0),
      );
      try {
        if (target.serverId != kLocalServerId) {
          await ref.watch(serverListProvider.future);
        }
        return await ref
            .read(coreRepositoryProvider)
            .getStorageSpace(target.serverId, path: target.path);
      } catch (_) {
        return null;
      }
    });

/// Global full-storage access permission provider.
final allFilesPermissionProvider =
    AsyncNotifierProvider<AllFilesPermissionNotifier, bool>(
      AllFilesPermissionNotifier.new,
    );
