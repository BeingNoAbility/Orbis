import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/app.dart';
import 'package:orbis/core/bridge/rust_core_repository.dart';
import 'package:orbis/core/platform/android_platform_bridge.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/src/rust/frb_generated.dart';
import 'package:path_provider/path_provider.dart';

/// Boots the native core, then runs the UI.
///
/// `media_kit` (`libmpv`) is initialized lazily in `MediaKitBackend` on first
/// playback so pure file-browsing launches stay fast and lean on desktop RAM.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();

  final supportDirectory = await getApplicationSupportDirectory();
  final dataDir = '${supportDirectory.path}/orbis';
  await const RustCoreRepository().initCore(dataDir);
  final isAndroidTv = await AndroidPlatformBridge.isAndroidTv();
  final preloadedSettings = await FileSettingsStorage().read();

  runApp(
    ProviderScope(
      overrides: [
        nativeAndroidTvProvider.overrideWithValue(isAndroidTv),
        if (preloadedSettings != null)
          initialAppSettingsProvider.overrideWithValue(preloadedSettings),
      ],
      child: const OrbisApp(),
    ),
  );
}
