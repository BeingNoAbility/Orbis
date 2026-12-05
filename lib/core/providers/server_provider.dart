import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/src/rust/models.dart';

/// All configured sites.
class ServerListNotifier extends AsyncNotifier<List<ServerConfig>> {
  @override
  Future<List<ServerConfig>> build() async {
    final servers = await ref.read(coreRepositoryProvider).listServers();
    _ensureActiveServer(servers);
    return servers;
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

  /// Re-reads the site list from the core.
  Future<void> reload() async {
    state = const AsyncValue<List<ServerConfig>>.loading();
    final repository = ref.read(coreRepositoryProvider);
    final servers = await AsyncValue.guard(repository.listServers);
    if (!ref.mounted) return;
    state = servers;
    final list = servers.value;
    if (list != null) {
      _ensureActiveServer(list);
    }
  }

  /// Inserts or updates a site, syncing its password into the OS keychain,
  /// and automatically activates it when no site was selected yet (or when new).
  Future<ServerConfig> save(ServerConfig config) async {
    final repository = ref.read(coreRepositoryProvider);
    final secretStore = ref.read(secretStoreProvider);
    final stored = await repository.upsertServer(config);
    if (stored.password.isNotEmpty) {
      await secretStore.writePassword(stored.id, stored.password);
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

  /// Deletes a site and purges its password from the OS keychain.
  Future<void> remove(String serverId) async {
    final repository = ref.read(coreRepositoryProvider);
    final secretStore = ref.read(secretStoreProvider);
    await repository.deleteServer(serverId);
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
