import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/player/player_backend.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/features/preview/media3_backend.dart';
import 'package:orbis/features/preview/media_kit_backend.dart';

/// Resolves whether the player should instantiate AndroidX Media3 rather than `libmpv`.
///
/// On Android (TV, Phone, and Tablet), Orbis unifies onto the single complete
/// Media3 + NextLib engine. Desktop/iOS use `libmpv`.
bool shouldUseMedia3Backend({
  required PlayerEnginePreference preference,
  required bool isAndroidTv,
  bool? isAndroid,
}) {
  final android = isAndroid ?? (!kIsWeb && Platform.isAndroid);
  if (android || isAndroidTv) return true;
  return preference == PlayerEnginePreference.media3;
}

/// Decides whether to select AndroidX Media3 or `libmpv` for a given media file.
bool resolveSmartUseMedia3({
  required PlayerEnginePreference preference,
  required bool isAndroidTv,
  bool? isAndroid,
  String fileName = '',
  bool hasAssSidecar = false,
}) {
  final android = isAndroid ?? (!kIsWeb && Platform.isAndroid);
  if (android || isAndroidTv) return true;
  return preference == PlayerEnginePreference.media3;
}

/// Optional smart engine factory override (`useMedia3 -> PlayerBackend`) for
/// deterministic engine routing & live HUD hot-switch tests.
final smartPlayerBackendFactoryProvider =
    Provider<PlayerBackend Function(bool useMedia3)?>((ref) => null);

/// Handoff delay between disposing the previous backend and opening the new one
/// during Android engine hot-switching so MediaCodec/OMX HAL releases cleanly.
///
/// Tests may override this provider to [Duration.zero].
final engineHotSwitchDelayProvider = Provider<Duration>(
  (ref) => (!kIsWeb && Platform.isAndroid)
      ? const Duration(milliseconds: 200)
      : Duration.zero,
);

/// Internal default factory provider used to detect whether a test overrode
/// [playerBackendFactoryProvider].
final defaultPlayerBackendFactoryProvider = Provider<PlayerBackendFactory>((
  ref,
) {
  final pref = ref.watch(playerEnginePreferenceProvider);
  final isAndroidTv = ref.watch(nativeAndroidTvProvider);
  final codepage = ref.watch(subtitleCodepageProvider);
  final font = ref.watch(subtitleFontProvider);
  final engineConfig = ref.watch(
    appSettingsProvider.select((s) => s.playerEngineConfig),
  );
  if (shouldUseMedia3Backend(preference: pref, isAndroidTv: isAndroidTv)) {
    return () => Media3Backend(engineConfig: engineConfig);
  }
  return () => MediaKitBackend(
    subtitleCodepage: codepage.mpvValue,
    subtitleFont: font,
    engineConfig: engineConfig,
  );
});

/// Creates the media player backend according to [playerEnginePreferenceProvider]
/// and the persisted [PlayerEngineConfig] tunables in [appSettingsProvider].
final playerBackendFactoryProvider = Provider<PlayerBackendFactory>(
  (ref) => ref.watch(defaultPlayerBackendFactoryProvider),
);
