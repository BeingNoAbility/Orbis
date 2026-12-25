import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/app_settings_state.dart';
import 'package:orbis/core/providers/atomic_json_store.dart';

/// Persistence abstraction for [AppSettingsState].
abstract interface class SettingsStorage {
  /// Reads persisted settings if present.
  Future<AppSettingsState?> read();

  /// Writes updated settings.
  Future<void> write(AppSettingsState state);
}

/// Atomic JSON settings file under OS app-support directory with single-slot
/// coalesced serialized writes and unique temp files.
class FileSettingsStorage implements SettingsStorage {
  /// Optionally reuses a pre-resolved [supportDirectory] to avoid redundant
  /// platform-channel lookups at startup.
  FileSettingsStorage({this.supportDirectory})
    : _store = AtomicJsonStore<AppSettingsState>(
        fileName: 'orbis_settings.json',
        encode: (state) => state.toJsonString(),
        decode: AppSettingsState.fromJsonString,
        supportDirectory: supportDirectory,
      );

  /// Optional pre-resolved application support directory.
  final Directory? supportDirectory;

  final AtomicJsonStore<AppSettingsState> _store;

  @override
  Future<AppSettingsState?> read() => _store.read();

  @override
  Future<void> write(AppSettingsState state) => _store.write(state);
}

/// In-memory settings storage for deterministic widget tests.
class MemorySettingsStorage implements SettingsStorage {
  AppSettingsState? _stored;

  /// Synchronous snapshot used by [AppSettingsNotifier] during test bootstrap.
  AppSettingsState? get cachedValue => _stored;

  @override
  Future<AppSettingsState?> read() async => _stored;

  @override
  Future<void> write(AppSettingsState state) async {
    _stored = state;
  }
}

/// Active settings persistence backend.
final settingsStorageProvider = Provider<SettingsStorage>(
  (ref) => FileSettingsStorage(),
);

/// Optional pre-loaded settings injected by `main()` before `runApp()` to avoid
/// a first-frame theme or onboarding flash on cold launch.
final initialAppSettingsProvider = Provider<AppSettingsState?>((ref) => null);
