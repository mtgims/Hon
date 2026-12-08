import 'dart:async';
import 'dart:io';

import 'package:cronet_http/cronet_http.dart';
import 'package:extension_engine/extension_engine.dart';
import 'package:http/http.dart' as http;

/// Android's Cronet, Chrome's network code, for HTTPS. Sites behind Cloudflare turn away
/// Dart's own client more often (BaeToon's images, 2026-12) and let Chrome's through. Built
/// embedded (`--dart-define=cronetHttpNoPlay=true`), so it doesn't need Google Play services.
///
/// A top-level function, so each extension's isolate makes its own.
Transport cronetTransport() => CronetTransport();

class CronetTransport implements Transport {
  static CronetEngine? _engine;
  final http.Client _client;

  // One engine per isolate: it holds the connection pool. Cookies stay with the callers.
  CronetTransport()
      : _client = CronetClient.fromCronetEngine(
            _engine ??= CronetEngine.build(cacheMode: CacheMode.disabled, enableBrotli: true, enableHttp2: true, enableQuic: true));

  @override
  Future<TransportResponse> send(String method, Uri uri, Map<String, String> headers, List<int>? body, Duration timeout) async {
    final req = http.Request(method, uri)
      ..followRedirects = false
      ..headers.addAll(headers);
    if (body != null) req.bodyBytes = body;
    try {
      final res = await _client.send(req).timeout(timeout);
      return TransportResponse(res.statusCode, {
        for (final e in res.headersSplitValues.entries) e.key.toLowerCase(): e.value,
      }, res.stream.handleError((Object e) => throw TransportException('network', '${uri.host}: ${_why(e)}'), test: (e) => e is http.ClientException));
    } on TimeoutException {
      throw TransportException('timeout', '${uri.host} did not answer in ${timeout.inSeconds} s');
    } on http.ClientException catch (e) {
      throw TransportException('network', 'Could not reach ${uri.host}: ${_why(e)}');
    }
  }

  /// "net::ERR_NAME_NOT_RESOLVED" out of Cronet's long message.
  static String _why(Object e) {
    final s = e is http.ClientException ? e.message : '$e';
    return RegExp(r'net::(ERR_[A-Z_]+)').firstMatch(s)?.group(1) ?? s;
  }

  @override
  void close() => _client.close();
}

/// Where Cronet can be used: Android, unless turned off in Settings › Network.
bool cronetUsable(bool enabled) => enabled && Platform.isAndroid;
