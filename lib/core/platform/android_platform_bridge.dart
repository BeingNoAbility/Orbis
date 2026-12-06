import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Bridge to Android-specific host capabilities implemented in `MainActivity.kt`:
/// - `TransferForegroundService` (`dataSync` foreground notification for screen-off transfers)
/// - Native Android TV (`UI_MODE_TYPE_TELEVISION` / `android.software.leanback`) detection
abstract final class AndroidPlatformBridge {
  static const MethodChannel _channel = MethodChannel(
    'com.orbis.orbis/transfer_service',
  );

  static bool? _cachedIsTv;

  /// Updates (or starts) the Android `dataSync` foreground notification while
  /// transfers are active. Safe no-op on non-Android hosts.
  static Future<void> updateTransferNotification({
    required String title,
    required int activeCount,
    required int progress,
  }) async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('update', <String, Object>{
        'title': title,
        'activeCount': activeCount,
        'progress': progress,
      });
    } on MissingPluginException {
      // Ignore in unit/widget tests.
    } catch (_) {
      // Non-fatal if background restriction blocks notification updates.
    }
  }

  /// Stops the Android `dataSync` foreground notification once all transfers finish.
  static Future<void> stopTransferNotification() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('stop');
    } on MissingPluginException {
      // Ignore in unit/widget tests.
    } catch (_) {
      // Non-fatal.
    }
  }

  /// Returns `true` when running on an Android TV / Leanback device.
  static Future<bool> isAndroidTv() async {
    if (kIsWeb || !Platform.isAndroid) return false;
    final cached = _cachedIsTv;
    if (cached != null) return cached;
    try {
      final result = await _channel.invokeMethod<bool>('isAndroidTv');
      _cachedIsTv = result ?? false;
      return _cachedIsTv!;
    } on MissingPluginException {
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Returns `true` if full local storage management (`MANAGE_EXTERNAL_STORAGE`
  /// on Android 11+, or legacy read/write permissions on Android 10-) is granted.
  /// Always returns `true` on Desktop platforms.
  static Future<bool> hasAllFilesPermission() async {
    if (kIsWeb || !Platform.isAndroid) return true;
    try {
      return await _channel.invokeMethod<bool>('hasAllFilesPermission') ??
          false;
    } on MissingPluginException {
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Opens Android's "All Files Access" settings page (or requests legacy storage
  /// permissions on Android 10-) and returns the resulting authorization state.
  static Future<bool> requestAllFilesPermission() async {
    if (kIsWeb || !Platform.isAndroid) return true;
    try {
      return await _channel.invokeMethod<bool>('requestAllFilesPermission') ??
          false;
    } on MissingPluginException {
      return true;
    } catch (_) {
      return false;
    }
  }
}
