import 'dart:async';

import 'package:cupertino_http/cupertino_http.dart';
import 'package:extension_engine/extension_engine.dart';
import 'package:http/http.dart' as http;

import '../core/l10n.dart';

/// Apple's URLSession for HTTPS on iOS and macOS, for the same reason as Cronet on Android:
/// Cloudflare rules that turn away Dart's own client (BaeToon's and Manga Ball's images)
/// let Apple's through.
///
/// A top-level function, so each extension's isolate makes its own.
Transport urlSessionTransport() => UrlSessionTransport();

class UrlSessionTransport implements Transport {
  static URLSessionConfiguration? _config;
  final http.Client _client;

  // Cookies and caching stay with Hon: the session neither keeps nor sends either.
  UrlSessionTransport()
      : _client = CupertinoClient.fromSessionConfiguration(_config ??= URLSessionConfiguration.ephemeralSessionConfiguration()
          ..cache = null
          ..httpShouldSetCookies = false
          ..httpCookieAcceptPolicy = NSHTTPCookieAcceptPolicy.NSHTTPCookieAcceptPolicyNever
          ..requestCachePolicy = NSURLRequestCachePolicy.NSURLRequestReloadIgnoringLocalCacheData);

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

  /// "The Internet connection appears to be offline." out of NSError's long description.
  static String _why(Object e) {
    final s = e is http.ClientException ? e.message : '$e';
    return RegExp(r'NSLocalizedDescription=([^,}]+)').firstMatch(s)?.group(1)?.trim() ?? s;
  }

  @override
  void close() => _client.close();
}
