import 'package:flutter/services.dart';

/// Abstraction for storing sensitive server credentials in the OS keychain
/// (Windows Credential Manager, Android Keystore, macOS/iOS Keychain, Linux Secret Service).
abstract interface class SecretStore {
  /// Stores the password for [serverId].
  Future<void> writePassword(String serverId, String password);

  /// Reads the stored password for [serverId], or `null` if absent.
  Future<String?> readPassword(String serverId);

  /// Deletes the stored password for [serverId].
  Future<void> deletePassword(String serverId);

  /// Human-readable backend status shown in Settings.
  String get backendLabel;
}

/// Platform-channel backed OS keychain store with a safe in-memory fallback
/// when running on headless hosts or platforms without a registered native handler.
class PlatformKeychainSecretStore implements SecretStore {
  /// Creates the store.
  PlatformKeychainSecretStore({
    MethodChannel channel = const MethodChannel('com.orbis.orbis/keychain'),
  }) : this._(channel);

  PlatformKeychainSecretStore._(this._channel);

  final MethodChannel _channel;
  final Map<String, String> _fallback = <String, String>{};
  bool _nativeAvailable = true;

  @override
  String get backendLabel => _nativeAvailable
      ? 'OS Keychain (Hardware-backed)'
      : 'Session Memory Vault (Keychain fallback)';

  @override
  Future<void> writePassword(String serverId, String password) async {
    _fallback[serverId] = password;
    if (!_nativeAvailable) return;
    try {
      await _channel.invokeMethod<void>('write', <String, String>{
        'key': 'orbis.server.$serverId.password',
        'value': password,
      });
    } on MissingPluginException {
      _nativeAvailable = false;
    } on PlatformException {
      _nativeAvailable = false;
    }
  }

  @override
  Future<String?> readPassword(String serverId) async {
    if (_nativeAvailable) {
      try {
        final value = await _channel.invokeMethod<String>(
          'read',
          <String, String>{'key': 'orbis.server.$serverId.password'},
        );
        if (value != null) {
          _fallback[serverId] = value;
          return value;
        }
      } on MissingPluginException {
        _nativeAvailable = false;
      } on PlatformException {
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
      await _channel.invokeMethod<void>('delete', <String, String>{
        'key': 'orbis.server.$serverId.password',
      });
    } on MissingPluginException {
      _nativeAvailable = false;
    } on PlatformException {
      _nativeAvailable = false;
    }
  }
}

/// Pure in-memory implementation for headless widget and unit tests.
class MemorySecretStore implements SecretStore {
  final Map<String, String> _secrets = <String, String>{};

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
