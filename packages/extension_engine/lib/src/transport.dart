import 'dart:async';
import 'dart:io';

/// One HTTP request, redirects not followed: callers check each hop themselves. The default
/// is Dart's own client; an app can give its platform's (Cronet on Android), which sites tell
/// apart from Dart's less often.
abstract class Transport {
  /// Throws [TransportException]. [headers] are lowercase names.
  Future<TransportResponse> send(String method, Uri uri, Map<String, String> headers, List<int>? body, Duration timeout);

  void close();
}

class TransportResponse {
  final int status;

  /// Lowercase names; a repeated header keeps each value.
  final Map<String, List<String>> headers;
  final Stream<List<int>> body;
  TransportResponse(this.status, this.headers, this.body);

  /// Repeated values joined with ", ".
  String? header(String name) => headers[name]?.join(', ');

  ContentType? get contentType {
    final v = header('content-type');
    if (v == null) return null;
    try {
      return ContentType.parse(v);
    } on FormatException {
      return null;
    }
  }

  Future<void> drain() => body.drain<void>().catchError((_) {});
}

class TransportException implements Exception {
  /// `timeout` or `network`.
  final String code;
  final String message;
  TransportException(this.code, this.message);
  @override
  String toString() => message;
}

/// Dart's `HttpClient`: [proxy] (`host:port`) and extra CAs ([trustedCertificates], PEM) work
/// only here.
class DartTransport implements Transport {
  final HttpClient _client;

  /// [environmentProxy]: without [proxy], the one in the environment (`https_proxy`…).
  DartTransport({String? proxy, List<int>? trustedCertificates, bool environmentProxy = false, int? maxPerHost})
      : _client = HttpClient(
            context: trustedCertificates == null || trustedCertificates.isEmpty
                ? null
                : (SecurityContext(withTrustedRoots: true)..setTrustedCertificatesBytes(trustedCertificates)))
          ..userAgent = null
          ..autoUncompress = true
          ..connectionTimeout = const Duration(seconds: 20) {
    if (proxy != null && proxy.isNotEmpty) {
      _client.findProxy = (_) => 'PROXY $proxy';
    } else if (environmentProxy) {
      _client.findProxy = HttpClient.findProxyFromEnvironment;
    }
    if (maxPerHost != null) _client.maxConnectionsPerHost = maxPerHost;
  }

  @override
  Future<TransportResponse> send(String method, Uri uri, Map<String, String> headers, List<int>? body, Duration timeout) async {
    try {
      final req = await _client.openUrl(method, uri).timeout(timeout);
      req.followRedirects = false;
      headers.forEach(req.headers.set);
      if (body != null) {
        req.contentLength = body.length;
        req.add(body);
      }
      final res = await req.close().timeout(timeout);
      final out = <String, List<String>>{};
      res.headers.forEach((name, values) => out[name] = values);
      return TransportResponse(res.statusCode, out, res.handleError((Object e) {
        throw e is HttpException ? TransportException('network', e.message) : e;
      }, test: (e) => e is HttpException));
    } on TimeoutException {
      throw TransportException('timeout', '${uri.host} did not answer in ${timeout.inSeconds} s');
    } on SocketException catch (e) {
      throw TransportException('network', 'Could not reach ${uri.host}: ${e.osError?.message ?? e.message}');
    } on HandshakeException catch (e) {
      // The OS error says why: untrusted or expired certificate, name mismatch.
      final why = e.osError?.message.trim().replaceFirst(RegExp(r'\s*\([^()]*\.cc:\d+\)$'), '');
      throw TransportException('network', 'Secure connection to ${uri.host} failed: ${e.message}${why == null || why.isEmpty ? '' : ' ($why)'}');
    } on HttpException catch (e) {
      throw TransportException('network', '${uri.host}: ${e.message}');
    }
  }

  @override
  void close() => _client.close(force: true);
}
