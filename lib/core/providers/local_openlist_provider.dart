import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/src/rust/models.dart';

/// Deterministic server ID matching Rust `LOCAL_OPENLIST_SERVER_ID` for the
/// Desktop managed Local OpenList sidecar site.
const String kLocalOpenListServerId = '__orbis_local_openlist__';

/// Immutable UI state for the Desktop on-demand Local OpenList sidecar engine.
@immutable
class LocalOpenListState {
  /// Creates a state snapshot.
  const LocalOpenListState({
    required this.status,
    this.busy = false,
    this.hydrated = false,
    this.error,
  });

  /// Initial placeholder snapshot before first core query completes.
  factory LocalOpenListState.initial() => const LocalOpenListState(
    status: LocalOpenListStatus(
      supported: false,
      phase: SidecarPhase.notInstalled,
      installed: false,
      installedVersion: '',
      binaryPath: '',
      dataDir: '',
      port: 15244,
      bindLan: false,
      autoStart: true,
      localUrl: 'http://127.0.0.1:15244',
      lanUrl: '',
      mirrorPrefix: '',
      existing5244Detected: false,
      lastError: null,
      recentLogs: <String>[],
      downloadDoneBytes: 0,
      downloadTotalBytes: 0,
    ),
  );

  /// Live snapshot from Rust `SidecarManager`.
  final LocalOpenListStatus status;

  /// True while an install/start/stop/reset/uninstall request is in flight.
  final bool busy;

  /// True after the initial `getLocalOpenListStatus()` query has succeeded.
  final bool hydrated;

  /// Most recent user-visible operation error, if any.
  final String? error;

  /// Whether OpenList is currently accepting requests.
  bool get isRunning => status.phase == SidecarPhase.running;

  /// Whether OpenList is mid-download, extracting, or booting.
  bool get isTransitioning =>
      status.phase == SidecarPhase.downloading ||
      status.phase == SidecarPhase.extracting ||
      status.phase == SidecarPhase.starting;

  /// Returns a copy with overridden fields.
  LocalOpenListState copyWith({
    LocalOpenListStatus? status,
    bool? busy,
    bool? hydrated,
    String? error,
    bool clearError = false,
  }) => LocalOpenListState(
    status: status ?? this.status,
    busy: busy ?? this.busy,
    hydrated: hydrated ?? this.hydrated,
    error: clearError ? null : (error ?? this.error),
  );
}

/// Manages the Desktop Local OpenList sidecar lifecycle and keeps its
/// connected Orbis `ServerConfig` + OS Keychain admin password in sync.
class LocalOpenListNotifier extends Notifier<LocalOpenListState> {
  StreamSubscription<LocalOpenListStatus>? _eventSub;
  bool _autoStartAttempted = false;

  @override
  LocalOpenListState build() {
    ref.onDispose(() {
      unawaited(_eventSub?.cancel());
      _eventSub = null;
    });
    _attachEventStream();
    unawaited(Future<void>.microtask(refresh));
    return LocalOpenListState.initial();
  }

  void _attachEventStream() {
    unawaited(_eventSub?.cancel());
    try {
      final repo = ref.read(coreRepositoryProvider);
      _eventSub = repo.subscribeLocalOpenListEvents().listen(
        (snap) {
          if (!ref.mounted) return;
          state = state.copyWith(
            status: snap,
            hydrated: true,
            error: snap.lastError,
            clearError: snap.lastError == null,
          );
        },
        onError: (Object error) {
          if (kDebugMode) {
            debugPrint('LocalOpenListNotifier event stream error: $error');
          }
        },
      );
    } catch (error) {
      if (kDebugMode) {
        debugPrint('LocalOpenListNotifier._attachEventStream: $error');
      }
    }
  }

  /// Fetches the latest live status from Rust `SidecarManager`.
  Future<LocalOpenListStatus?> refresh() async {
    try {
      final snap = await ref
          .read(coreRepositoryProvider)
          .getLocalOpenListStatus();
      if (!ref.mounted) return null;
      state = state.copyWith(
        status: snap,
        hydrated: true,
        error: snap.lastError,
        clearError: snap.lastError == null,
      );
      return snap;
    } catch (error) {
      if (kDebugMode) {
        debugPrint('LocalOpenListNotifier.refresh: $error');
      }
      return null;
    }
  }

  /// Silently starts the managed OpenList sidecar once per Desktop launch when
  /// already installed and `autoStart` is enabled.
  Future<void> autoStartIfConfigured() async {
    if (_autoStartAttempted) return;
    _autoStartAttempted = true;
    final snap = await refresh();
    if (!ref.mounted || snap == null) return;
    if (snap.supported &&
        snap.installed &&
        snap.autoStart &&
        snap.phase == SidecarPhase.stopped) {
      await start(selectSite: false);
    }
  }

  /// Downloads (if needed) and starts the managed OpenList sidecar, then
  /// automatically creates/updates the connected `本机 OpenList` site in Orbis.
  Future<bool> installAndStart({
    String? mirrorPrefix,
    bool selectSite = true,
  }) async {
    if (state.busy) return false;
    final current = state.hydrated ? state.status : await refresh();
    if (!ref.mounted) return false;
    if (current == null || !current.installed) {
      final installed = await install(mirrorPrefix: mirrorPrefix);
      if (!installed || !ref.mounted) return false;
    }
    return start(selectSite: selectSite);
  }

  /// Downloads, verifies (MD5), and installs the official OpenList binary.
  Future<bool> install({String? mirrorPrefix}) async {
    if (state.busy) return false;
    state = state.copyWith(busy: true, clearError: true);
    try {
      final snap = await ref
          .read(coreRepositoryProvider)
          .installLocalOpenList(mirrorPrefix: mirrorPrefix);
      if (!ref.mounted) return false;
      state = state.copyWith(
        status: snap,
        busy: false,
        hydrated: true,
        clearError: true,
      );
      return true;
    } catch (error) {
      if (!ref.mounted) return false;
      state = state.copyWith(
        busy: false,
        error: formatCoreError(error, ref.l10n),
      );
      return false;
    }
  }

  /// Imports a user-supplied local `openlist` executable or `.tar.gz`/`.zip`.
  Future<bool> importBinary(String sourcePath) async {
    if (state.busy) return false;
    state = state.copyWith(busy: true, clearError: true);
    try {
      final snap = await ref
          .read(coreRepositoryProvider)
          .importLocalOpenListBinary(sourcePath);
      if (!ref.mounted) return false;
      state = state.copyWith(
        status: snap,
        busy: false,
        hydrated: true,
        clearError: true,
      );
      return true;
    } catch (error) {
      if (!ref.mounted) return false;
      state = state.copyWith(
        busy: false,
        error: formatCoreError(error, ref.l10n),
      );
      return false;
    }
  }

  /// Starts the managed OpenList sidecar and auto-connects the Orbis site.
  Future<bool> start({bool selectSite = true}) async {
    if (state.busy) return false;
    state = state.copyWith(busy: true, clearError: true);
    try {
      final result = await ref
          .read(coreRepositoryProvider)
          .startLocalOpenList();
      if (!ref.mounted) return false;
      state = state.copyWith(
        status: result.status,
        busy: false,
        hydrated: true,
        clearError: true,
      );
      await _syncManagedSite(
        result.status,
        newAdminPassword: result.initialAdminPassword,
        selectSite: selectSite,
      );
      return true;
    } catch (error) {
      if (!ref.mounted) return false;
      state = state.copyWith(
        busy: false,
        error: formatCoreError(error, ref.l10n),
      );
      return false;
    }
  }

  /// Gracefully stops the running managed OpenList sidecar.
  Future<bool> stop() async {
    if (state.busy) return false;
    state = state.copyWith(busy: true, clearError: true);
    try {
      final snap = await ref.read(coreRepositoryProvider).stopLocalOpenList();
      if (!ref.mounted) return false;
      state = state.copyWith(
        status: snap,
        busy: false,
        hydrated: true,
        clearError: true,
      );
      return true;
    } catch (error) {
      if (!ref.mounted) return false;
      state = state.copyWith(
        busy: false,
        error: formatCoreError(error, ref.l10n),
      );
      return false;
    }
  }

  /// Restarts the managed OpenList sidecar (aborting if `stop()` fails).
  Future<bool> restart() async {
    final stopped = await stop();
    if (!stopped || !ref.mounted) return false;
    return start(selectSite: false);
  }

  /// Persists config changes (port / LAN bind / auto-start / mirror prefix)
  /// and keeps the connected site URL synced if the listening port changed.
  Future<bool> updateConfig({
    int? preferredPort,
    bool? bindLan,
    bool? autoStart,
    String? mirrorPrefix,
  }) async {
    if (state.busy) return false;
    state = state.copyWith(busy: true, clearError: true);
    try {
      final snap = await ref
          .read(coreRepositoryProvider)
          .updateLocalOpenListConfig(
            LocalOpenListConfigPatch(
              preferredPort: preferredPort,
              bindLan: bindLan,
              autoStart: autoStart,
              mirrorPrefix: mirrorPrefix,
            ),
          );
      if (!ref.mounted) return false;
      state = state.copyWith(
        status: snap,
        busy: false,
        hydrated: true,
        clearError: true,
      );
      if (snap.phase == SidecarPhase.running) {
        await _syncManagedSite(snap, selectSite: false);
      }
      return true;
    } catch (error) {
      if (!ref.mounted) return false;
      state = state.copyWith(
        busy: false,
        error: formatCoreError(error, ref.l10n),
      );
      return false;
    }
  }

  /// Resets the managed OpenList `admin` password and syncs the new secret into
  /// the OS Keychain and Rust credential vault.
  Future<String?> resetAdminPassword() async {
    if (state.busy) return null;
    state = state.copyWith(busy: true, clearError: true);
    try {
      final newPassword = await ref
          .read(coreRepositoryProvider)
          .resetLocalOpenListAdminPassword();
      if (!ref.mounted) return null;
      final snap = await ref
          .read(coreRepositoryProvider)
          .getLocalOpenListStatus();
      if (!ref.mounted) return null;
      state = state.copyWith(
        status: snap,
        busy: false,
        hydrated: true,
        clearError: true,
      );
      await _syncManagedSite(
        snap,
        newAdminPassword: newPassword,
        selectSite: false,
      );
      return newPassword;
    } catch (error) {
      if (!ref.mounted) return null;
      state = state.copyWith(
        busy: false,
        error: formatCoreError(error, ref.l10n),
      );
      return null;
    }
  }

  /// Stops and removes the managed OpenList binary (and optionally `data/` + site).
  Future<bool> uninstall({required bool removeData}) async {
    if (state.busy) return false;
    state = state.copyWith(busy: true, clearError: true);
    try {
      final snap = await ref
          .read(coreRepositoryProvider)
          .uninstallLocalOpenList(removeData: removeData);
      if (!ref.mounted) return false;
      state = state.copyWith(
        status: snap,
        busy: false,
        hydrated: true,
        clearError: true,
      );
      if (removeData) {
        List<ServerConfig> servers;
        try {
          servers = await ref.read(serverListProvider.future);
        } catch (error) {
          if (kDebugMode) {
            debugPrint('LocalOpenListNotifier.uninstall serverList: $error');
          }
          servers =
              ref.read(serverListProvider).value ?? const <ServerConfig>[];
        }
        if (!ref.mounted) return true;
        if (servers.any((s) => s.id == kLocalOpenListServerId)) {
          await ref
              .read(serverListProvider.notifier)
              .remove(kLocalOpenListServerId);
        }
      }
      return true;
    } catch (error) {
      if (!ref.mounted) return false;
      state = state.copyWith(
        busy: false,
        error: formatCoreError(error, ref.l10n),
      );
      return false;
    }
  }

  /// Reads the managed Local OpenList `admin` password from OS Keychain.
  Future<String?> readManagedAdminPassword() async {
    try {
      return await ref
          .read(secretStoreProvider)
          .readPassword(kLocalOpenListServerId);
    } catch (error) {
      if (kDebugMode) {
        debugPrint('LocalOpenListNotifier.readManagedAdminPassword: $error');
      }
      return null;
    }
  }

  Future<void> _syncManagedSite(
    LocalOpenListStatus snap, {
    String? newAdminPassword,
    bool selectSite = true,
  }) async {
    if (!ref.mounted) return;
    final l10n = ref.read(appLocalizationsProvider);
    List<ServerConfig> servers;
    try {
      servers = await ref.read(serverListProvider.future);
    } catch (error) {
      if (kDebugMode) {
        debugPrint('LocalOpenListNotifier._syncManagedSite serverList: $error');
      }
      servers = ref.read(serverListProvider).value ?? const <ServerConfig>[];
    }
    if (!ref.mounted) return;
    final existing = servers
        .where((s) => s.id == kLocalOpenListServerId)
        .firstOrNull;
    final secretStore = ref.read(secretStoreProvider);
    String? storedPwd;
    var passwordReadFailed = false;
    if (newAdminPassword == null || newAdminPassword.isEmpty) {
      try {
        storedPwd = await secretStore.readPassword(kLocalOpenListServerId);
      } catch (error) {
        if (kDebugMode) {
          debugPrint('LocalOpenListNotifier._syncManagedSite readPwd: $error');
        }
        passwordReadFailed = true;
        storedPwd = null;
      }
      if (!ref.mounted) return;
    }
    final effectivePwd =
        (newAdminPassword != null && newAdminPassword.isNotEmpty)
        ? newAdminPassword
        : (storedPwd ?? existing?.password ?? '');
    final now = DateTime.now().millisecondsSinceEpoch;
    final config = ServerConfig(
      id: kLocalOpenListServerId,
      name: existing?.name.isNotEmpty == true
          ? existing!.name
          : l10n.localOpenlist,
      serverType: ServerType.openList,
      baseUrl: snap.localUrl,
      username: existing?.username.isNotEmpty == true
          ? existing!.username
          : 'admin',
      password: effectivePwd,
      rootPath: existing?.rootPath ?? '/',
      allowInsecureTls: false,
      maxConcurrency: existing?.maxConcurrency ?? 4,
      createdAt: existing?.createdAt ?? now,
      updatedAt: now,
    );
    await ref
        .read(serverListProvider.notifier)
        .save(
          config,
          preservePasswordWhenEmpty: passwordReadFailed && effectivePwd.isEmpty,
        );
    if (selectSite && ref.mounted) {
      ref.read(activeServerIdProvider.notifier).select(kLocalOpenListServerId);
    }
  }
}

/// Process-wide Desktop Local OpenList sidecar provider.
final localOpenListProvider =
    NotifierProvider<LocalOpenListNotifier, LocalOpenListState>(
      LocalOpenListNotifier.new,
    );
