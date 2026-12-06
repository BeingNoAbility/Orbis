import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Abstraction for storing sensitive server credentials in the OS keychain
/// (Windows Credential Manager/DPAPI, Android Keystore, macOS/iOS Keychain,
/// Linux Secret Service / `libsecret`).
abstract interface class SecretStore {
  /// Stores the password for [serverId].
  Future<void> writePassword(String serverId, String password);

  /// Reads the stored password for [serverId], or `null` if absent.
  Future<String?> readPassword(String serverId);

  /// Deletes the stored password for [serverId].
  Future<void> deletePassword(String serverId);

  /// Whether secrets written via [writePassword] survive app restarts.
  ///
  /// Returns `false` only when running on a headless Linux desktop without an
  /// active `libsecret` keyring daemon and falling back to session RAM.
  bool get isPersistent;

  /// Human-readable backend status shown in Settings.
  String get backendLabel;
}

/// Real OS keychain vault powered by `flutter_secure_storage` with a safe
/// session-memory fallback when running on headless hosts without a keyring.
class PlatformKeychainSecretStore implements SecretStore {
  /// Creates the store.
  PlatformKeychainSecretStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage(),
      _nativeAvailable = !_isUnmockedFlutterTest(storage);

  static const String _keyPrefix = 'orbis.server.';
  static const String _keySuffix = '.password';
  static const Duration _nativeTimeout = Duration(seconds: 4);

  final FlutterSecureStorage _storage;
  final Map<String, String> _fallback = <String, String>{};
  bool _nativeAvailable;

  static bool _isUnmockedFlutterTest(FlutterSecureStorage? customStorage) {
    if (customStorage != null || kIsWeb) return false;
    return Platform.environment.containsKey('FLUTTER_TEST');
  }

  static String _keyFor(String serverId) => '$_keyPrefix$serverId$_keySuffix';

  @override
  bool get isPersistent => _nativeAvailable;

  @override
  String get backendLabel => _nativeAvailable
      ? 'OS Keychain (Hardware-backed)'
      : 'Session Memory Vault (Keychain fallback)';

  @override
  Future<void> writePassword(String serverId, String password) async {
    _fallback[serverId] = password;
    if (!_nativeAvailable) return;
    try {
      await _storage
          .write(key: _keyFor(serverId), value: password)
          .timeout(_nativeTimeout);
    } on MissingPluginException {
      _nativeAvailable = false;
    } on PlatformException {
      _nativeAvailable = false;
    } catch (_) {
      _nativeAvailable = false;
    }
  }

  @override
  Future<String?> readPassword(String serverId) async {
    if (_nativeAvailable) {
      try {
        final value = await _storage
            .read(key: _keyFor(serverId))
            .timeout(_nativeTimeout);
        if (value != null) {
          _fallback[serverId] = value;
          return value;
        }
      } on MissingPluginException {
        _nativeAvailable = false;
      } on PlatformException {
        _nativeAvailable = false;
      } catch (_) {
        _nativeAvailable = false;
      }
    }
    return _fallback[serverId];
  }

  @override
  Future<void> deletePassword(String serverId) async {
    _fallback.remove(serverId);
    if (!_nativeAvailable) return;
    try {
      await _storage.delete(key: _keyFor(serverId)).timeout(_nativeTimeout);
    } on MissingPluginException {
      _nativeAvailable = false;
    } on PlatformException {
      _nativeAvailable = false;
    } catch (_) {
      _nativeAvailable = false;
    }
  }
}

/// Pure in-memory implementation for headless widget and unit tests.
class MemorySecretStore implements SecretStore {
  final Map<String, String> _secrets = <String, String>{};

  @override
  bool get isPersistent => true;

  @override
  String get backendLabel => 'OS Keychain (Test Vault)';

  @override
  Future<void> writePassword(String serverId, String password) async {
    _secrets[serverId] = password;
  }

  @override
  Future<String?> readPassword(String serverId) async => _secrets[serverId];

  @override
  Future<void> deletePassword(String serverId) async {
    _secrets.remove(serverId);
  }
}
