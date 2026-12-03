import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/core/bridge/rust_core_repository.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/features/preview/media_kit_backend.dart';
import 'package:orbis/features/preview/player_backend.dart';

/// The bridge to the Rust core.
///
/// Overridden in tests with a pure in-memory fake, which is what keeps
/// `flutter test` free of any native library.
final coreRepositoryProvider = Provider<CoreRepository>(
  (ref) => const RustCoreRepository(),
);

/// Forces a specific shell regardless of the real window size.
///
/// `null` (the default) means "derive it from the platform and viewport".
final formFactorOverrideProvider = Provider<AppFormFactor?>((ref) => null);

/// Creates the media player backend.
///
/// Overridden in tests so no `libmpv` handle is ever opened headlessly.
final playerBackendFactoryProvider = Provider<PlayerBackendFactory>(
  (ref) => createMediaKitBackend,
);
