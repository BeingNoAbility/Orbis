import 'dart:io';
import 'dart:typed_data';

/// Reads at most [maxBytes] bytes of [uri] over plain HTTP.
///
/// The URL always points at the loopback proxy, so no TLS handling is needed.
class IoHttpReader {
  /// Performs the request and returns the (possibly truncated) body.
  static Future<List<int>> read(Uri uri, {required int maxBytes}) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final request = await client.getUrl(uri);
      if (maxBytes > 0) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-${maxBytes - 1}');
      }
      final response = await request.close();
      if (response.statusCode == HttpStatus.requestedRangeNotSatisfiable) {
        await response.drain<void>();
        return const <int>[];
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.drain<void>();
        throw HttpException(
          'HTTP ${response.statusCode} while reading $uri',
          uri: uri,
        );
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response) {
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
