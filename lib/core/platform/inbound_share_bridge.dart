import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Callback invoked when Android delivers a warm-start inbound share batch.
typedef InboundShareBatchCallback = FutureOr<void> Function(List<String> paths);

/// Callback invoked when Android reports a non-fatal inbound share notice
/// (e.g. `INSUFFICIENT_STORAGE` or `UNSUPPORTED_TEXT_ONLY`).
typedef InboundShareNoticeCallback = void Function(String code);

/// Abstract bridge for Android inbound `ACTION_SEND` / `ACTION_SEND_MULTIPLE`
/// shared-file staging so coordinators can be tested deterministically without
/// live Android platform channels.
abstract interface class InboundShareBridge {
  /// Drains any cold-start shared file paths staged before Flutter hydrated.
  Future<List<String>> takePendingSharedFiles();

  /// Drains any cold-start inbound share notice code (if any).
  Future<String?> takePendingShareNotice();

  /// Registers (or clears when `null`) the callback for warm-start share
  /// deliveries pushed from `MainActivity.onNewIntent`.
  void setSharedFilesListener(InboundShareBatchCallback? listener);

  /// Registers (or clears when `null`) the callback for non-fatal inbound
  /// share notices pushed from Android.
  void setShareNoticeListener(InboundShareNoticeCallback? listener);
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
  InboundShareNoticeCallback? _noticeListener;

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
  Future<String?> takePendingShareNotice() async {
    if (!_isAndroid) return null;
    try {
      final raw = await _channel.invokeMethod<String>('takePendingShareNotice');
      final trimmed = raw?.trim();
      return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      if (kDebugMode) {
        debugPrint('InboundShareBridge.takePendingShareNotice: $error');
      }
      return null;
    }
  }

  @override
  void setSharedFilesListener(InboundShareBatchCallback? listener) {
    _listener = listener;
    _syncMethodCallHandler();
  }

  @override
  void setShareNoticeListener(InboundShareNoticeCallback? listener) {
    _noticeListener = listener;
    _syncMethodCallHandler();
  }

  void _syncMethodCallHandler() {
    if (!_isAndroid) return;
    if (_listener == null && _noticeListener == null) {
      _channel.setMethodCallHandler(null);
      return;
    }
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onSharedFilesReceived') {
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
      }
      if (call.method == 'onInboundShareNotice') {
        final noticeListener = _noticeListener;
        if (noticeListener == null) {
          throw PlatformException(
            code: 'NO_LISTENER',
            message: 'No inbound share notice listener attached',
          );
        }
        if (call.arguments is String) {
          final code = (call.arguments as String).trim();
          if (code.isNotEmpty) {
            noticeListener(code);
          }
        }
        return null;
      }
      throw MissingPluginException(
        'Unhandled native_file callback: ${call.method}',
      );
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
