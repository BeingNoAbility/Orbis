import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Callback invoked when Android delivers a warm-start inbound share batch.
typedef InboundShareBatchCallback = FutureOr<void> Function(List<String> paths);

/// Abstract bridge for Android inbound `ACTION_SEND` / `ACTION_SEND_MULTIPLE`
/// shared-file staging so coordinators can be tested deterministically without
/// live Android platform channels.
abstract interface class InboundShareBridge {
  /// Drains any cold-start shared file paths staged before Flutter hydrated.
  Future<List<String>> takePendingSharedFiles();

  /// Registers (or clears when `null`) the callback for warm-start share
  /// deliveries pushed from `MainActivity.onNewIntent`.
  void setSharedFilesListener(InboundShareBatchCallback? listener);
}

/// Production Android [InboundShareBridge] wired to `com.orbis.orbis/native_file`.
class PlatformInboundShareBridge implements InboundShareBridge {
  /// Creates the platform inbound-share bridge.
  PlatformInboundShareBridge({this.isAndroidOverride});

  static const MethodChannel _channel = MethodChannel(
    'com.orbis.orbis/native_file',
  );

  /// Optional Android host override for deterministic unit tests.
  final bool? isAndroidOverride;
  InboundShareBatchCallback? _listener;

  bool get _isAndroid => isAndroidOverride ?? (!kIsWeb && Platform.isAndroid);

  @override
  Future<List<String>> takePendingSharedFiles() async {
    if (!_isAndroid) return const <String>[];
    try {
      final raw = await _channel.invokeMethod<List<Object?>>(
        'takePendingSharedFiles',
      );
      return sanitizeInboundPaths(raw);
    } on MissingPluginException {
      return const <String>[];
    } on PlatformException catch (error) {
      if (kDebugMode) {
        debugPrint('InboundShareBridge.takePendingSharedFiles: $error');
      }
      return const <String>[];
    }
  }

  @override
  void setSharedFilesListener(InboundShareBatchCallback? listener) {
    _listener = listener;
    if (!_isAndroid) return;
    if (listener == null) {
      _channel.setMethodCallHandler(null);
      return;
    }
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'onSharedFilesReceived') {
        throw MissingPluginException(
          'Unhandled native_file callback: ${call.method}',
        );
      }
      final activeListener = _listener;
      if (activeListener == null) {
        throw PlatformException(
          code: 'NO_LISTENER',
          message: 'No inbound share listener attached',
        );
      }
      final paths = sanitizeInboundPaths(call.arguments);
      if (paths.isNotEmpty) {
        await activeListener(paths);
      }
      return null;
    });
  }

  /// Normalizes, trims, and deduplicates incoming path lists from native code.
  static List<String> sanitizeInboundPaths(Object? raw) {
    if (raw is! List<Object?>) return const <String>[];
    final seen = <String>{};
    final out = <String>[];
    for (final item in raw) {
      if (item is! String) continue;
      final trimmed = item.trim();
      if (trimmed.isEmpty || trimmed.contains('\u0000')) continue;
      if (seen.add(trimmed)) {
        out.add(trimmed);
      }
    }
    return List<String>.unmodifiable(out);
  }
}

/// Shared provider exposing the active [InboundShareBridge] (overridable in tests).
final inboundShareBridgeProvider = Provider<InboundShareBridge>(
  (ref) => PlatformInboundShareBridge(),
);
