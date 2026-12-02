import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

class NetException implements Exception {
  final String message;
  final int status;
  NetException(this.message, [this.status = 0]);
  @override
  String toString() => message;
}

/// Sliding-window limiter so the app stays inside each site's limits.
class RateLimiter {
  final int Function() perMinute;
  final _hits = <DateTime>[];
  Future<void> _chain = Future.value();
  DateTime _blockedUntil = DateTime(0);
  RateLimiter(this.perMinute);

  /// When the request now held back may go out; null if nothing is waiting.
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

class Net {
  String userAgent = '';
  String proxy = ''; // host:port
  Duration timeout = const Duration(seconds: 30);
  int retries = 3;

  /// Per-host auth headers; recomputed on every redirect hop so credentials
  /// never reach a third-party host.
  Map<String, String> Function(Uri) authHeaders = (_) => {};

  final _limiters = <String, RateLimiter>{};
  HttpClient? _client;

  HttpClient get _http {
    final c = _client ??= HttpClient()..maxConnectionsPerHost = 8;
    c.connectionTimeout = timeout;
    c.userAgent = userAgent;
    c.findProxy =
        (u) => proxy.isEmpty ? HttpClient.findProxyFromEnvironment(u) : 'PROXY $proxy';
    return c;
  }

  /// Call after the proxy changes so pooled direct connections are dropped.
  void reset() {
    _client?.close();
    _client = null;
  }

  /// Longest current wait caused by a request limit.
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

  Future<Resp> get(Uri uri, {RateLimiter? limit, bool follow = true}) =>
      send('GET', uri, limit: limit, follow: follow);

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

  /// Downloads [uri] to [into] without site credentials. Fails on an https to
  /// http redirect, more than [maxBytes], or no data for [stall], and leaves no
  /// partial file behind. [progress] gets (received, total); total is 0 if unknown.
  Future<void> download(Uri uri, File into,
      {required int maxBytes, Duration stall = const Duration(seconds: 60), void Function(int done, int total)? progress}) async {
    final part = File('${into.path}.part');
    IOSink? sink;
    try {
      final res = await _plainGet(uri);
      if (res.statusCode != 200) {
        await res.drain<void>().catchError((_) {});
        throw NetException('${uri.host}: HTTP ${res.statusCode}', res.statusCode);
      }
      final total = res.contentLength > 0 ? res.contentLength : 0;
      if (total > maxBytes) throw NetException('${uri.host}: the file is larger than expected');
      await into.parent.create(recursive: true);
      sink = part.openWrite();
      var done = 0;
      await for (final chunk in res.timeout(stall)) {
        done += chunk.length;
        if (done > maxBytes) throw NetException('${uri.host}: the file is larger than expected');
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

  /// A small file, read whole (update manifests). Same rules as [download].
  Future<Uint8List> fetchSmall(Uri uri, {int maxBytes = 1 << 20}) async {
    try {
      final res = await _plainGet(uri);
      if (res.statusCode != 200) {
        await res.drain<void>().catchError((_) {});
        throw NetException('${uri.host}: HTTP ${res.statusCode}', res.statusCode);
      }
      final b = BytesBuilder(copy: false);
      await for (final chunk in res.timeout(timeout)) {
        b.add(chunk);
        if (b.length > maxBytes) throw NetException('${uri.host}: reply too large');
      }
      return b.takeBytes();
    } on Exception catch (e) {
      if (e is NetException) rethrow;
      throw NetException('${uri.host}: ${_short(e)}');
    }
  }

  Future<HttpClientResponse> _plainGet(Uri uri) async {
    var u = uri;
    for (var hop = 0; hop < 8; hop++) {
      final req = await _http.getUrl(u).timeout(timeout);
      req.followRedirects = false;
      final res = await req.close().timeout(timeout);
      if (!const {301, 302, 303, 307, 308}.contains(res.statusCode)) return res;
      final loc = res.headers.value('location');
      await res.drain<void>().catchError((_) {});
      if (loc == null) throw NetException('${u.host}: redirect without location');
      final next = u.resolve(loc);
      if (u.scheme == 'https' && next.scheme != 'https') throw NetException('${u.host}: redirected to an insecure address');
      u = next;
    }
    throw NetException('${uri.host}: too many redirects');
  }

  static String _short(Object e) => switch (e) {
        TimeoutException() => 'timed out',
        SocketException() => e.osError?.message ?? e.message,
        HandshakeException() => 'TLS handshake failed',
        _ => '$e',
      };

  Future<Resp> _once(String method, Uri uri, Object? body, bool follow,
      RateLimiter? limit) async {
    var u = uri;
    for (var hop = 0; hop < 6; hop++) {
      final req = await _http.openUrl(method, u).timeout(timeout);
      req.followRedirects = false;
      authHeaders(u).forEach(req.headers.set);
      if (body != null) {
        req.headers.contentType = ContentType.json;
        final data = utf8.encode(jsonEncode(body));
        req.contentLength = data.length; // some APIs ignore chunked bodies
        req.add(data);
      }
      final res = await req.close().timeout(timeout);
      if (res.statusCode == 429) {
        final s = int.tryParse(res.headers.value('retry-after') ?? '') ?? 15;
        limit?.block(Duration(seconds: s.clamp(1, 300)));
        if (limit == null) await Future.delayed(Duration(seconds: s.clamp(1, 60)));
      }
      if (follow && const {301, 302, 303, 307, 308}.contains(res.statusCode)) {
        final loc = res.headers.value('location');
        await res.drain<void>();
        if (loc == null) throw NetException('${u.host}: redirect without location');
        u = u.resolve(loc);
        continue;
      }
      final b = BytesBuilder(copy: false);
      await for (final chunk in res.timeout(timeout)) {
        b.add(chunk);
      }
      return Resp(res.statusCode, b.takeBytes(),
          res.headers.contentType?.mimeType ?? '', u);
    }
    throw NetException('${uri.host}: too many redirects');
  }
}
