import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:orbis/core/l10n/error_formatter.dart';

/// Reads at most [maxBytes] bytes of [uri] over plain HTTP.
///
/// The URL always points at the loopback proxy, so no TLS handling is needed.
class IoHttpReader {
  static const Duration _kTimeout = Duration(seconds: 15);

  /// Performs the request and returns the (possibly truncated) body.
  static Future<List<int>> read(Uri uri, {required int maxBytes}) async {
    final client = HttpClient()
      ..connectionTimeout = _kTimeout
      ..idleTimeout = _kTimeout
      ..autoUncompress = false;
    try {
      final request = await client.getUrl(uri).timeout(_kTimeout);
      if (maxBytes > 0) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-${maxBytes - 1}');
      }
      final response = await request.close().timeout(_kTimeout);
      if (response.statusCode == HttpStatus.requestedRangeNotSatisfiable) {
        await response.drain<void>().timeout(_kTimeout);
        return const <int>[];
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final rawCode = response.headers.value('x-orbis-error-code')?.trim();
        await response.drain<void>().timeout(_kTimeout);
        throw ProxyHttpException(
          statusCode: response.statusCode,
          errorCode: (rawCode != null && rawCode.isNotEmpty) ? rawCode : null,
        );
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(
        _kTimeout,
        onTimeout: (sink) {
          sink.addError(TimeoutException('Timed out reading preview stream'));
          sink.close();
        },
      )) {
        builder.add(chunk);
        if (builder.length >= maxBytes) break;
      }
      final bytes = builder.takeBytes();
      return bytes.length > maxBytes ? bytes.sublist(0, maxBytes) : bytes;
    } finally {
      client.close(force: true);
    }
  }
}
