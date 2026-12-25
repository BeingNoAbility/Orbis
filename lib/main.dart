import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/app.dart';
import 'package:orbis/core/bridge/rust_core_repository.dart';
import 'package:orbis/core/platform/android_platform_bridge.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/src/rust/frb_generated.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path_provider/path_provider.dart';

/// Boots the native core, hydrates vault key + local roots + settings off the
/// UI thread, then runs the app.
///
/// `media_kit` (`libmpv`) is initialized lazily in `MediaKitBackend` on first
/// playback so pure file-browsing launches stay fast and lean on desktop RAM.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final (_, supportDirectory, isAndroidTv) = await (
    RustLib.init(),
    getApplicationSupportDirectory(),
    AndroidPlatformBridge.isAndroidTv(),
  ).wait;

  final imageCache = PaintingBinding.instance.imageCache;
  if (isAndroidTv) {
    imageCache.maximumSize = 120;
    imageCache.maximumSizeBytes = 40 * 1024 * 1024;
  } else if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
    imageCache.maximumSize = 200;
    imageCache.maximumSizeBytes = 64 * 1024 * 1024;
  } else {
    imageCache.maximumSize = 400;
    imageCache.maximumSizeBytes = 128 * 1024 * 1024;
  }

  final dataDir = '${supportDirectory.path}/orbis';
  final coreRepository = const RustCoreRepository();
  final secretStore = PlatformKeychainSecretStore();
  final settingsStorage = FileSettingsStorage(
    supportDirectory: supportDirectory,
  );
  final libraryStorage = FileLibraryStorage(supportDirectory: supportDirectory);

  // Initialize Rust AppCore before invoking vault-key or local-root FFI calls.
  await coreRepository.initCore(dataDir);

  final (preloadedLocalRoots, _, preloadedSettings, preloadedLibrary) = await (
    coreRepository.listLocalRoots().catchError(
      (Object _) => const <LocalRootEntry>[],
    ),
    hydrateFolderVaultKey(repository: coreRepository, secretStore: secretStore),
    settingsStorage.read().catchError((Object _) => null),
    libraryStorage.read().catchError((Object _) => null),
  ).wait;

  runApp(
    ProviderScope(
      overrides: [
        nativeAndroidTvProvider.overrideWithValue(isAndroidTv),
        secretStoreProvider.overrideWithValue(secretStore),
        initialLocalRootsProvider.overrideWithValue(preloadedLocalRoots),
        settingsStorageProvider.overrideWithValue(settingsStorage),
        libraryStorageProvider.overrideWithValue(libraryStorage),
        if (preloadedSettings != null)
          initialAppSettingsProvider.overrideWithValue(preloadedSettings),
        if (preloadedLibrary != null)
          initialLibraryStateProvider.overrideWithValue(preloadedLibrary),
      ],
      child: const OrbisApp(),
    ),
  );
}
