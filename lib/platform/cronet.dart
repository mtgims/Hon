import 'dart:async';
import 'dart:io';

import 'package:cronet_http/cronet_http.dart';
import 'package:extension_engine/extension_engine.dart';
import '../core/l10n.dart';
import 'urlsession.dart';
import 'package:http/http.dart' as http;

/// Android's Cronet, Chrome's network code, for HTTPS. Sites behind Cloudflare turn away
/// Dart's own client more often and let Chrome's through. Built
/// embedded (`--dart-define=cronetHttpNoPlay=true`), so it doesn't need Google Play services.
///
/// A top-level function, so the isolate that runs it (see [SharedTransport]) can make it.
Transport cronetTransport() => CronetTransport();

class CronetTransport implements Transport {
  static CronetEngine? _engine;
  static int _users = 0;
  final http.Client _client;
  bool _closed = false;

  // One engine per isolate: it holds the connection pool. Cookies stay with the callers.
  // Extensions share one isolate for it, so there is one engine for all of them.
  // No QUIC: on some networks, requests to a site already asked stall with it.
  CronetTransport()
      : _client = CronetClient.fromCronetEngine(
            _engine ??= CronetEngine.build(cacheMode: CacheMode.disabled, enableBrotli: true, enableHttp2: true, enableQuic: false)) {
    _users++;
  }

  @override
  Future<TransportResponse> send(String method, Uri uri, Map<String, String> headers, List<int>? body, Duration timeout) async {
    final req = http.Request(method, uri)
      ..followRedirects = false
      ..headers.addAll(withClientHints(uri, headers));
    if (body != null) req.bodyBytes = body;
    try {
      final res = await Awake.within(_client.send(req), timeout);
      return TransportResponse(res.statusCode, {
        for (final e in res.headersSplitValues.entries) e.key.toLowerCase(): e.value,
      }, res.stream.handleError((Object e) => throw TransportException('network', '${uri.host}: ${_why(e)}'), test: (e) => e is http.ClientException));
    } on TimeoutException {
      throw TransportException('timeout', tr('{host} did not answer in {s} s', {'host': uri.host, 's': timeout.inSeconds}));
    } on http.ClientException catch (e) {
      throw TransportException('network', tr('Could not reach {host}: {error}', {'host': uri.host, 'error': _why(e)}));
    }
  }

  /// "net::ERR_NAME_NOT_RESOLVED" out of Cronet's long message.
  static String _why(Object e) {
    final s = e is http.ClientException ? e.message : '$e';
    return RegExp(r'net::(ERR_[A-Z_]+)').firstMatch(s)?.group(1) ?? s;
  }

  /// The last one shuts the engine down: its threads outlive the isolate otherwise, one more
  /// each time an extension goes idle and starts again.
  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _client.close();
    if (--_users > 0) return;
    final e = _engine;
    _engine = null;
    try {
      e?.close();
    } catch (_) {
      // Requests still running: Cronet won't shut down, and the isolate is going anyway.
    }
  }
}

/// The platform's own client, unless turned off in Settings › Network: Cronet on Android,
/// URLSession on iOS and macOS. Elsewhere Dart's.
Transport Function()? platformTransport(bool enabled) => !enabled
    ? null
    : Platform.isAndroid
        ? cronetTransport
        : Platform.isIOS || Platform.isMacOS
            ? urlSessionTransport
            : null;
