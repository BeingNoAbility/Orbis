import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Atomic disk-backed JSON file store under the OS app-support directory with
/// single-slot coalesced serialized writes and unique temporary files.
class AtomicJsonStore<T extends Object> {
  /// Creates an atomic JSON store for [fileName].
  AtomicJsonStore({
    required this.fileName,
    required this.encode,
    required this.decode,
    this.supportDirectory,
  });

  /// File name inside the OS application support directory.
  final String fileName;

  /// Serializes a state snapshot to JSON text.
  final String Function(T value) encode;

  /// Deserializes JSON text into a state snapshot.
  final T Function(String raw) decode;

  /// Optional pre-resolved application support directory to avoid redundant
  /// platform-channel lookups at startup.
  final Directory? supportDirectory;

  T? _pendingWrite;
  Future<void>? _drainFuture;
  int _writeSeq = 0;

  Future<File> _file() async {
    final dir = supportDirectory ?? await getApplicationSupportDirectory();
    return File(p.join(dir.path, fileName));
  }

  /// Reads and decodes the persisted file if present, returning `null` when
  /// the file does not exist, platform directories are unavailable (e.g.
  /// headless widget tests), or the JSON content is corrupt.
  ///
  /// Rethrows [FileSystemException] when an existing file fails to read (e.g.
  /// transient OS lock or permission error) so hydration barriers refuse to
  /// overwrite persisted user data with defaults.
  Future<T?> read() async {
    final File file;
    try {
      file = await _file();
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
    if (!await file.exists()) return null;
    final raw = await file.readAsString();
    try {
      return decode(raw);
    } on FormatException catch (error) {
      debugPrint('AtomicJsonStore($fileName) corrupt JSON ignored: $error');
      return null;
    } on TypeError catch (error) {
      debugPrint('AtomicJsonStore($fileName) schema mismatch ignored: $error');
      return null;
    }
  }

  /// Enqueues [value] for serialized atomic persistence, coalescing rapid
  /// updates so only the newest snapshot is written next.
  Future<void> write(T value) {
    _pendingWrite = value;
    _drainFuture ??= _drainWrites();
    return _drainFuture!;
  }

  Future<void> _drainWrites() async {
    try {
      while (_pendingWrite != null) {
        final next = _pendingWrite!;
        _pendingWrite = null;
        await _writeAtomic(next);
      }
    } finally {
      _drainFuture = null;
      if (_pendingWrite != null) {
        _drainFuture = _drainWrites();
      }
    }
  }

  Future<void> _writeAtomic(T value) async {
    File? tmp;
    try {
      final file = await _file();
      await file.parent.create(recursive: true);
      final seq = _writeSeq++;
      tmp = File(
        '${file.path}.${DateTime.now().microsecondsSinceEpoch}.$seq.tmp',
      );
      await tmp.writeAsString(encode(value), flush: true);
      await tmp.rename(file.path);
    } on MissingPluginException {
      return;
    } on Object catch (error) {
      debugPrint('AtomicJsonStore($fileName) write failed: $error');
      if (tmp != null) {
        try {
          if (await tmp.exists()) await tmp.delete();
        } on FileSystemException catch (cleanupError) {
          debugPrint('AtomicJsonStore($fileName) tmp cleanup: $cleanupError');
        }
      }
    }
  }
}
