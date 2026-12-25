import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Phase of an OS-originated external drag-and-drop operation over the desktop
/// window.
enum ExternalDropPhase {
  /// Cursor entered the window carrying file/folder items.
  enter,

  /// Cursor moved inside the window carrying file/folder items.
  update,

  /// Cursor left the window or the drag was cancelled.
  leave,

  /// User released the drop onto the window.
  drop,
}

/// Snapshot emitted by native desktop runners on `com.orbis.orbis/window_control`.
class ExternalDropEvent {
  /// Creates an external drop event.
  const ExternalDropEvent({
    required this.phase,
    this.position,
    this.rawUris = const <String>[],
  });

  /// Current drag phase.
  final ExternalDropPhase phase;

  /// Logical Flutter window coordinates (when supplied by the native runner).
  final Offset? position;

  /// Raw URI strings received on [ExternalDropPhase.drop].
  final List<String> rawUris;
}

/// Result of parsing raw external drop URI payloads into verified local host
/// filesystem paths.
class ParsedExternalDropUris {
  /// Creates a parse result.
  const ParsedExternalDropUris({
    required this.paths,
    required this.rejectedCount,
  });

  /// Deduplicated host filesystem paths extracted from valid `file://` URIs.
  final List<String> paths;

  /// Count of non-empty entries rejected due to unsupported schemes, remote
  /// hosts, NUL bytes, or malformed percent-encoding.
  final int rejectedCount;
}

/// Strictly parses OS drag-and-drop `text/uri-list` / `file://` URI strings
/// into local host paths.
///
/// Security invariants:
/// - Accepts ONLY `file://` URIs (strictly rejects `gvfs://`, `mtp://`,
///   `smb://`, `http://`, `https://`, `ftp://`, `content://`, and bare paths
///   without the `file://` scheme).
/// - Rejects any entry containing NUL (`\0`) bytes or malformed percent-escapes.
/// - Decodes UTF-8 percent-encoding (including CJK and spaces), normalizes
///   `file://localhost/...`, Windows drive URIs (`file:///C:/...` -> `C:\...`),
///   and Windows UNC URIs (`file://server/share/...` -> `\\server\share\...`).
ParsedExternalDropUris parseExternalDropUris(
  Iterable<String> rawUris, {
  bool? isWindowsOverride,
}) {
  final isWindows = isWindowsOverride ?? (!kIsWeb && Platform.isWindows);
  final seen = <String>{};
  final paths = <String>[];
  var rejected = 0;

  for (final chunk in rawUris) {
    final lines = chunk.replaceAll('\r\n', '\n').split('\n');
    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final parsed = _parseSingleFileUri(line, isWindows: isWindows);
      if (parsed == null) {
        rejected += 1;
        continue;
      }
      if (seen.add(parsed)) {
        paths.add(parsed);
      }
    }
  }

  return ParsedExternalDropUris(
    paths: List<String>.unmodifiable(paths),
    rejectedCount: rejected,
  );
}

String? _parseSingleFileUri(String rawLine, {required bool isWindows}) {
  if (rawLine.contains('\u0000')) return null;
  if (!_hasValidPercentEncoding(rawLine)) return null;
  final colonIdx = rawLine.indexOf(':');
  if (colonIdx <= 0) return null;
  final scheme = rawLine.substring(0, colonIdx).toLowerCase();
  if (scheme != 'file') return null;
  if (!rawLine.substring(colonIdx + 1).startsWith('//')) return null;

  final Uri uri;
  try {
    uri = Uri.parse(rawLine);
  } on FormatException {
    return null;
  }
  if (uri.scheme.toLowerCase() != 'file') return null;

  final host = uri.host;
  final isLocalHost = host.isEmpty || host.toLowerCase() == 'localhost';
  if (!isLocalHost && !isWindows) {
    return null;
  }

  final String decodedPath;
  try {
    decodedPath = Uri.decodeComponent(uri.path);
  } on ArgumentError {
    return null;
  }
  if (decodedPath.isEmpty || decodedPath.contains('\u0000')) return null;

  if (isWindows) {
    if (!isLocalHost) {
      final uncTail = decodedPath.replaceAll('/', r'\');
      if (uncTail.isEmpty || uncTail == r'\') return null;
      return '\\\\$host$uncTail';
    }
    var winPath = decodedPath;
    if (winPath.length >= 3 &&
        winPath.startsWith('/') &&
        _isAsciiLetter(winPath.codeUnitAt(1)) &&
        winPath[2] == ':') {
      winPath = winPath.substring(1);
    }
    if (winPath.isEmpty) return null;
    return winPath.replaceAll('/', r'\');
  }

  if (!decodedPath.startsWith('/')) return null;
  return decodedPath;
}

bool _hasValidPercentEncoding(String input) {
  for (var i = 0; i < input.length; i++) {
    if (input.codeUnitAt(i) == 0x25) {
      if (i + 2 >= input.length ||
          !_isHexDigit(input.codeUnitAt(i + 1)) ||
          !_isHexDigit(input.codeUnitAt(i + 2))) {
        return false;
      }
      i += 2;
    }
  }
  return true;
}

bool _isHexDigit(int c) =>
    (c >= 0x30 && c <= 0x39) ||
    (c >= 0x41 && c <= 0x46) ||
    (c >= 0x61 && c <= 0x66);

bool _isAsciiLetter(int codeUnit) =>
    (codeUnit >= 0x41 && codeUnit <= 0x5A) ||
    (codeUnit >= 0x61 && codeUnit <= 0x7A);

/// Listener callback for [DesktopExternalDropBridge].
typedef ExternalDropEventListener = void Function(ExternalDropEvent event);

/// Bridges OS external file/folder drag-in events from the Windows (`IDropTarget`),
/// macOS (`NSDraggingDestination`), and Linux (`gtk_drag_dest_set`) desktop
/// runners on `com.orbis.orbis/window_control`.
abstract final class DesktopExternalDropBridge {
  static const MethodChannel _channel = MethodChannel(
    'com.orbis.orbis/window_control',
  );

  static final Set<ExternalDropEventListener> _listeners =
      <ExternalDropEventListener>{};
  static bool _handlerRegistered = false;

  /// Registers [listener] to receive external drag-and-drop events and attaches
  /// the native MethodChannel callback lazily on first subscriber.
  static void addListener(ExternalDropEventListener listener) {
    _listeners.add(listener);
    if (!_handlerRegistered) {
      _handlerRegistered = true;
      _channel.setMethodCallHandler(_handleMethodCall);
    }
  }

  /// Unregisters [listener] and clears the channel handler when no listeners
  /// remain.
  static void removeListener(ExternalDropEventListener listener) {
    _listeners.remove(listener);
    if (_listeners.isEmpty && _handlerRegistered) {
      _handlerRegistered = false;
      _channel.setMethodCallHandler(null);
    }
  }

  /// Dispatches a synthetic [event] to all registered listeners in tests.
  @visibleForTesting
  static void debugDispatch(ExternalDropEvent event) {
    final snapshot = _listeners.toList(growable: false);
    for (final listener in snapshot) {
      listener(event);
    }
  }

  static Future<Object?> _handleMethodCall(MethodCall call) async {
    final event = decodeNativeMethodCall(call);
    if (event == null) {
      throw MissingPluginException(
        'Unhandled window_control callback: ${call.method}',
      );
    }
    final snapshot = _listeners.toList(growable: false);
    for (final listener in snapshot) {
      listener(event);
    }
    return null;
  }

  /// Decodes a native runner MethodChannel invocation into an
  /// [ExternalDropEvent], or returns `null` for unrecognized method names.
  @visibleForTesting
  static ExternalDropEvent? decodeNativeMethodCall(MethodCall call) {
    switch (call.method) {
      case 'onExternalDragEnter':
        return ExternalDropEvent(
          phase: ExternalDropPhase.enter,
          position: _decodeOffset(call.arguments),
        );
      case 'onExternalDragUpdate':
        return ExternalDropEvent(
          phase: ExternalDropPhase.update,
          position: _decodeOffset(call.arguments),
        );
      case 'onExternalDragLeave':
        return const ExternalDropEvent(phase: ExternalDropPhase.leave);
      case 'onExternalDrop':
        return ExternalDropEvent(
          phase: ExternalDropPhase.drop,
          position: _decodeOffset(call.arguments),
          rawUris: _decodeUris(call.arguments),
        );
      default:
        return null;
    }
  }

  static Offset? _decodeOffset(Object? rawArgs) {
    if (rawArgs is! Map<Object?, Object?>) return null;
    final x = rawArgs['x'];
    final y = rawArgs['y'];
    if (x is num && y is num) {
      return Offset(x.toDouble(), y.toDouble());
    }
    return null;
  }

  static List<String> _decodeUris(Object? rawArgs) {
    if (rawArgs is! Map<Object?, Object?>) return const <String>[];
    final rawList = rawArgs['uris'];
    if (rawList is! List<Object?>) return const <String>[];
    return rawList.whereType<String>().toList(growable: false);
  }
}
