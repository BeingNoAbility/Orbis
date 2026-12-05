import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/src/rust/models.dart';

/// All configured sites.
class ServerListNotifier extends AsyncNotifier<List<ServerConfig>> {
  @override
  Future<List<ServerConfig>> build() {
    return ref.read(coreRepositoryProvider).listServers();
  }

  /// Re-reads the site list from the core.
  Future<void> reload() async {
    state = const AsyncValue<List<ServerConfig>>.loading();
    final repository = ref.read(coreRepositoryProvider);
    final servers = await AsyncValue.guard(repository.listServers);
    if (!ref.mounted) return;
    state = servers;
  }

  /// Inserts or updates a site, syncing its password into the OS keychain.
  Future<ServerConfig> save(ServerConfig config) async {
    final repository = ref.read(coreRepositoryProvider);
    final secretStore = ref.read(secretStoreProvider);
    final stored = await repository.upsertServer(config);
    if (stored.password.isNotEmpty) {
      await secretStore.writePassword(stored.id, stored.password);
    }
    if (!ref.mounted) return stored;
    final current = state.value ?? const <ServerConfig>[];
    final next = <ServerConfig>[
      for (final server in current)
        if (server.id != stored.id) server,
      stored,
    ];
    state = AsyncValue<List<ServerConfig>>.data(next);
    return stored;
  }

  /// Deletes a site and purges its password from the OS keychain.
  Future<void> remove(String serverId) async {
    final repository = ref.read(coreRepositoryProvider);
    final secretStore = ref.read(secretStoreProvider);
    await repository.deleteServer(serverId);
    await secretStore.deletePassword(serverId);
    if (!ref.mounted) return;
    final current = state.value ?? const <ServerConfig>[];
    state = AsyncValue<List<ServerConfig>>.data(
      current.where((server) => server.id != serverId).toList(growable: false),
    );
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

  /// Selects a site.
  void select(String? serverId) {
    if (state == serverId) return;
    state = serverId;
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
