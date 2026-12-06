import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/src/rust/models.dart';

/// All configured sites, with passwords transparently migrated to OS Keychain
/// (`SecretStore`) and hydrated into Rust's in-memory secret map (`setServerSecret`).
class ServerListNotifier extends AsyncNotifier<List<ServerConfig>> {
  @override
  Future<List<ServerConfig>> build() async {
    final repository = ref.read(coreRepositoryProvider);
    final secretStore = ref.read(secretStoreProvider);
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
    final result = <ServerConfig>[];
    for (final server in rawServers) {
      if (server.password.isNotEmpty) {
        final secret = server.password;
        await secretStore.writePassword(server.id, secret);
        await repository.setServerSecret(serverId: server.id, password: secret);
        if (secretStore.isPersistent) {
          final scrubbed = _withPassword(server, '');
          try {
            await repository.upsertServer(scrubbed);
            result.add(scrubbed);
          } catch (_) {
            result.add(server);
          }
        } else {
          result.add(server);
        }
      } else {
        final secret = await secretStore.readPassword(server.id);
        if (secret != null && secret.isNotEmpty) {
          await repository.setServerSecret(
            serverId: server.id,
            password: secret,
          );
        }
        result.add(server);
      }
    }
    return List<ServerConfig>.unmodifiable(result);
  }

  /// Ensures an active site is selected automatically on startup (restoring
  /// `lastActiveServerId` when present, otherwise picking the first site).
  void _ensureActiveServer(List<ServerConfig> servers) {
    if (!ref.mounted || servers.isEmpty) return;
    final currentActive = ref.read(activeServerIdProvider);
    if (currentActive != null && servers.any((s) => s.id == currentActive)) {
      return;
    }
    final preferred = ref.read(appSettingsProvider).lastActiveServerId;
    final match = preferred != null && servers.any((s) => s.id == preferred)
        ? preferred
        : servers.first.id;
    Future<void>.microtask(() {
      if (!ref.mounted) return;
      final latest = ref.read(activeServerIdProvider);
      if (latest == null || !servers.any((s) => s.id == latest)) {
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
