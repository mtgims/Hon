import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:extension_engine/extension_engine.dart';
import 'l10n.dart';

class NetException implements Exception {
  final String message;
  final int status;
  NetException(this.message, [this.status = 0]);
  @override
  String toString() => message;
}

/// Sliding window, so the app stays inside each site's limits.
class RateLimiter {
  final int Function() perMinute;
  final _hits = <DateTime>[];
  Future<void> _chain = Future.value();
  DateTime _blockedUntil = DateTime(0);
  RateLimiter(this.perMinute);

  /// When the held-back request may go; null if nothing waits.
  DateTime? waitingUntil;

  Future<void> _sleep(Duration d) async {
    waitingUntil = DateTime.now().add(d);
    await Future.delayed(d);
    waitingUntil = null;
  }

  void block(Duration d) {
    final t = DateTime.now().add(d);
    if (t.isAfter(_blockedUntil)) _blockedUntil = t;
  }

  Future<void> acquire() => _chain = _chain.then((_) async {
        while (true) {
          final now = DateTime.now();
          if (now.isBefore(_blockedUntil)) {
            await _sleep(_blockedUntil.difference(now));
            continue;
          }
          _hits.removeWhere((h) => now.difference(h).inSeconds >= 60);
          if (_hits.length < perMinute().clamp(1, 100000)) {
            _hits.add(now);
            return;
          }
          await _sleep(const Duration(seconds: 60) - now.difference(_hits.first) + const Duration(milliseconds: 50));
        }
      });
}

class Resp {
  final int status;
  final Uint8List bytes;
  final String contentType;
  final Uri uri;
  Resp(this.status, this.bytes, this.contentType, this.uri);
  String get text => utf8.decode(bytes, allowMalformed: true);
  dynamic get json => jsonDecode(text);
}

/// The platform's own client when [enabled] (Settings › Network), or null for Dart's. A
/// top-level function, so the isolate that shares it between extensions can make it.
typedef PlatformClient = Transport Function()? Function(bool enabled);

Transport Function()? dartClient(bool enabled) => null;

class Net {
  String userAgent = '';
  String proxy = ''; // host:port
  Duration timeout = const Duration(seconds: 30);
  int retries = 3;

  /// The most [send] reads of one answer: past it the request fails instead of filling memory.
  int maxBytes = 64 << 20;

  /// Recomputed on every redirect hop, so credentials never reach a third-party host.
  Map<String, String> Function(Uri) authHeaders = (_) => {};

  /// The platform's client for HTTPS (Cronet on Android, URLSession on iOS and macOS), when no proxy is set.
  Transport Function()? platform;

  final _limiters = <String, RateLimiter>{};
  Transport? _transport;

  Transport get _http {
    final dart = DartTransport(proxy: proxy.isEmpty ? null : proxy, environmentProxy: proxy.isEmpty, maxPerHost: 8);
    final make = platform;
    return _transport ??= make == null || proxy.isNotEmpty ? dart : RoutedTransport(make(), dart);
  }

  /// Drops pooled connections after the proxy or the client changes.
  void reset() {
    _transport?.close();
    _transport = null;
  }

  Map<String, String> _headers(Uri u) => {if (userAgent.isNotEmpty) 'user-agent': userAgent, ...authHeaders(u)};

  /// Longest current wait caused by a rate limit.
  Duration get waiting {
    var d = Duration.zero;
    for (final l in _limiters.values) {
      final w = l.waitingUntil?.difference(DateTime.now()) ?? Duration.zero;
      if (w > d) d = w;
    }
    return d;
  }

  RateLimiter limiter(String name, int Function() perMinute) =>
      _limiters.putIfAbsent(name, () => RateLimiter(perMinute));

  /// [maxRetries] 0 when the caller tries again itself.
  Future<Resp> get(Uri uri, {RateLimiter? limit, bool follow = true, int maxRetries = -1}) =>
      send('GET', uri, limit: limit, follow: follow, maxRetries: maxRetries);

  Future<Resp> send(String method, Uri uri,
      {Object? jsonBody,
      RateLimiter? limit,
      bool follow = true,
      int maxRetries = -1}) async {
    final tries = maxRetries < 0 ? retries : maxRetries;
    for (var attempt = 0;; attempt++) {
      await limit?.acquire();
      try {
        final r = await _once(method, uri, jsonBody, follow, limit);
        if (r.status == 429 && attempt < tries) continue;
        if (r.status >= 500 && attempt < tries && method == 'GET') {
          await Future.delayed(Duration(seconds: 1 << attempt));
          continue;
        }
        return r;
      } on Exception catch (e) {
        if (e is NetException) rethrow;
        if (attempt >= tries || method != 'GET') {
          throw NetException('${uri.host}: ${_short(e)}');
        }
        await Future.delayed(Duration(seconds: 1 << attempt));
      }
    }
  }

  /// Without site credentials. Fails on an https to http redirect, past [maxBytes], or with no
  /// data for [stall], leaving no partial file. [progress] gets (received, total), total 0 if unknown.
  Future<void> download(Uri uri, File into,
      {required int maxBytes, Duration stall = const Duration(seconds: 60), void Function(int done, int total)? progress}) async {
    final part = File('${into.path}.part');
    IOSink? sink;
    try {
      final res = await _plainGet(uri);
      if (res.status != 200) {
        await res.drain();
        throw NetException('${uri.host}: HTTP ${res.status}', res.status);
      }
      final length = int.tryParse(res.header('content-length') ?? '') ?? 0;
      final total = length > 0 ? length : 0;
      if (total > maxBytes) throw NetException(tr('{host}: the file is larger than expected', {'host': uri.host}));
      await into.parent.create(recursive: true);
      sink = part.openWrite();
      var done = 0;
      await for (final chunk in res.body.timeout(stall)) {
        done += chunk.length;
        if (done > maxBytes) throw NetException(tr('{host}: the file is larger than expected', {'host': uri.host}));
        sink.add(chunk);
        progress?.call(done, total);
      }
      await sink.close();
      sink = null;
      await part.rename(into.path);
    } on Exception catch (e) {
      await sink?.close().catchError((_) {});
      if (await part.exists()) await part.delete().catchError((_) => part);
      if (e is NetException) rethrow;
      throw NetException('${uri.host}: ${_short(e)}');
    }
  }

  /// Read whole (update manifests); same rules as [download].
  Future<Uint8List> fetchSmall(Uri uri, {int maxBytes = 1 << 20}) async {
    try {
      final res = await _plainGet(uri);
      if (res.status != 200) {
        await res.drain();
        throw NetException('${uri.host}: HTTP ${res.status}', res.status);
      }
      return await _read(res, uri, maxBytes);
    } on Exception catch (e) {
      if (e is NetException) rethrow;
      throw NetException('${uri.host}: ${_short(e)}');
    }
  }

  Future<TransportResponse> _plainGet(Uri uri) async =>
      (await sendFollowing(_http, 'GET', uri, (_) => {if (userAgent.isNotEmpty) 'user-agent': userAgent}, timeout: timeout, maxRedirects: 8)).$2;

  Future<Uint8List> _read(TransportResponse res, Uri uri, int max) async {
    try {
      return await res.readAll(max, stall: timeout);
    } on TransportException catch (e) {
      if (e.code == 'tooLarge') throw NetException(tr('{host}: reply too large', {'host': uri.host}));
      rethrow;
    }
  }

  static String _short(Object e) => switch (e) {
        TimeoutException() => tr('timed out'),
        TransportException(code: 'tooManyRedirects') => tr('too many redirects'),
        TransportException(code: 'noLocation') => tr('redirect without location'),
        TransportException(code: 'insecureRedirect') => tr('redirected to an insecure address'),
        TransportException() => e.message,
        SocketException() => e.osError?.message ?? e.message,
        HandshakeException() => tr('TLS handshake failed'),
        _ => '$e',
      };

  Future<Resp> _once(String method, Uri uri, Object? body, bool follow,
      RateLimiter? limit) async {
    try {
      final (u, res) = await sendFollowing(
          _http,
          method,
          uri,
          (u) => {..._headers(u), if (body != null) 'content-type': 'application/json; charset=utf-8'},
          body: body == null ? null : utf8.encode(jsonEncode(body)), // some APIs ignore chunked bodies
          timeout: timeout,
          maxRedirects: follow ? 5 : 0,
          // Sites move images to plain http; credentials only go to https (Extensions.headersFor).
          allowInsecure: true);
      if (res.status == 429) {
        final s = int.tryParse(res.header('retry-after') ?? '') ?? 15;
        limit?.block(Duration(seconds: s.clamp(1, 300)));
        if (limit == null) await Future.delayed(Duration(seconds: s.clamp(1, 60)));
      }
      return Resp(res.status, await _read(res, u, maxBytes), res.contentType?.mimeType ?? '', u);
    } on TransportException catch (e) {
      if (e.code case 'tooManyRedirects' || 'noLocation') throw NetException('${uri.host}: ${_short(e)}');
      rethrow;
    }
  }
}
