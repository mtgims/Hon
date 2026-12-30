import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'awake.dart';
import 'client_hints.dart';

/// One HTTP request, redirects not followed: callers check each hop themselves. The default
/// is Dart's own client; an app can give its platform's (Cronet on Android), which sites tell
/// apart from Dart's less often.
abstract class Transport {
  /// Throws [TransportException]. [headers] are lowercase names. A transport sends a Chromium
  /// User-Agent's browser hints with it ([withClientHints]), as that browser would.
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

  /// Reads a body nobody wants to its end, so its connection can serve the next request. One that
  /// is long, or still arriving after [within], is let go of instead.
  Future<void> drain({Duration within = const Duration(seconds: 5)}) async {
    var left = 64 << 10;
    try {
      await for (final chunk in arriving(stall: within, within: within)) {
        if ((left -= chunk.length) < 0) break;
      }
    } catch (_) {
      // Unwanted, so how it ends doesn't matter.
    }
  }

  /// Lets go of the body unread: the transport stops downloading it.
  Future<void> cancel() => body.listen(null, onError: (_) {}).cancel();

  /// The body as it arrives. Fails with [TransportException] `timeout` when less than
  /// [atLeast] bytes arrive in a [stall]: a site trickling a few bytes now and then would
  /// otherwise keep the read, and whoever waits on it, going for good. With [within], also
  /// `tooSlow` once the whole body takes longer than that.
  Stream<List<int>> arriving({required Duration stall, int atLeast = minArriving, Duration? within}) {
    late final StreamController<List<int>> out;
    StreamSubscription<List<int>>? sub;
    AwakeTimer? window, whole;
    void stopTimers() {
      window?.cancel();
      whole?.cancel();
    }

    void fail(Object e, [StackTrace? st]) {
      if (out.isClosed) return;
      stopTimers();
      unawaited(sub?.cancel());
      out.addError(e, st);
      unawaited(out.close());
    }

    out = StreamController<List<int>>(
      onListen: () {
        var arrived = 0;
        window = Awake.periodic(stall, () {
          if (arrived < atLeast) fail(TransportException('timeout', 'The response stopped arriving'));
          arrived = 0;
        });
        if (within != null) {
          whole = Awake.timer(within, () => fail(TransportException('tooSlow', 'The response took longer than ${_time(within)}')));
        }
        sub = body.listen((chunk) {
          arrived += chunk.length;
          out.add(chunk);
        }, onError: fail, onDone: () {
          stopTimers();
          unawaited(out.close());
        }, cancelOnError: true);
      },
      onCancel: () {
        stopTimers();
        return sub?.cancel();
      },
    );
    return out.stream;
  }

  /// The whole body, under the rules of [arriving]. Throws [TransportException] `tooLarge`
  /// past [max] bytes.
  Future<Uint8List> readAll(int max, {required Duration stall, int atLeast = minArriving, Duration? within}) async {
    final out = BytesBuilder(copy: false);
    await for (final chunk in arriving(stall: stall, atLeast: atLeast, within: within)) {
      out.add(chunk);
      if (out.length > max) throw TransportException('tooLarge', 'The response is larger than ${_size(max)}');
    }
    return out.takeBytes();
  }

  /// The body's first [bytes] bytes, or all of a shorter one, under the rules of [arriving], and
  /// then lets go of the rest: a server that ignores a `Range` sends the whole file otherwise, and
  /// one piece of it can be megabytes.
  Future<Uint8List> readStart(int bytes, {required Duration stall, int atLeast = minArriving, Duration? within}) async {
    final out = BytesBuilder(copy: false);
    await for (final chunk in arriving(stall: stall, atLeast: atLeast, within: within)) {
      final left = bytes - out.length;
      out.add(chunk.length > left ? chunk.sublist(0, left) : chunk);
      if (out.length >= bytes) break;
    }
    return out.takeBytes();
  }

  /// Bytes a body must bring in each stall window: 1 KB in 15 s is about 70 bytes a second.
  static const minArriving = 1024;

  static String _size(int n) => n >= 1 << 20 ? '${n >> 20} MB' : '${n >> 10} KB';

  static String _time(Duration d) => d.inMinutes >= 1 ? '${d.inMinutes} min' : '${d.inSeconds} s';
}

const _redirects = {301, 302, 303, 307, 308};

/// [method] on [uri] through [t], following redirects here instead of in a client, so every
/// hop gets its own [headers] and the same checks: at most [maxRedirects] (0 returns the
/// redirect itself), never from https to http unless [allowInsecure], and a POST turned into a
/// GET where browsers do. Each hop first waits for [before], when given (a rate limit). Returns
/// where it ended and the answer there.
///
/// Throws [TransportException]: `tooManyRedirects`, `noLocation`, `insecureRedirect`, or the
/// transport's own.
Future<(Uri, TransportResponse)> sendFollowing(Transport t, String method, Uri uri, Map<String, String> Function(Uri) headers,
    {List<int>? body, required Duration timeout, int maxRedirects = 5, bool allowInsecure = false, Future<void> Function(Uri)? before}) async {
  var u = uri;
  for (var hop = 0;; hop++) {
    await before?.call(u);
    final sent = headers(u);
    if (body == null) sent.remove('content-type');
    final res = await t.send(method, u, sent, body, timeout);
    if (maxRedirects == 0 || !_redirects.contains(res.status)) return (u, res);
    await res.drain();
    if (hop == maxRedirects) throw TransportException('tooManyRedirects', '${uri.host}: too many redirects');
    final loc = res.header('location');
    if (loc == null) throw TransportException('noLocation', '${u.host}: redirect without a location');
    final next = u.resolve(loc);
    if (u.isScheme('https') && !next.isScheme('https') && !allowInsecure) {
      throw TransportException('insecureRedirect', '${u.host}: redirected to an insecure address');
    }
    if ((res.status == 303 && method != 'HEAD') || ((res.status == 301 || res.status == 302) && method == 'POST')) {
      method = 'GET';
      body = null;
    }
    u = next;
  }
}

class TransportException implements Exception {
  /// `timeout` or `network` from a transport; [TransportResponse.arriving] and [sendFollowing]
  /// add their own.
  final String code;
  final String message;
  TransportException(this.code, this.message);
  @override
  String toString() => message;
}

/// A WebSocket to [uri], through the proxy a [DartTransport] would use.
Future<WebSocket> openSocket(Uri uri, {String? proxy}) async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..findProxy = proxy == null || proxy.isEmpty ? HttpClient.findProxyFromEnvironment : (_) => 'PROXY $proxy';
  try {
    return await WebSocket.connect('$uri', customClient: client);
  } finally {
    client.close();
  }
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
      final req = await Awake.within(_client.openUrl(method, uri), timeout);
      req.followRedirects = false;
      withClientHints(uri, headers).forEach(req.headers.set);
      if (body != null) {
        req.contentLength = body.length;
        req.add(body);
      }
      final res = await Awake.within(req.close(), timeout);
      final out = <String, List<String>>{};
      res.headers.forEach((name, values) => out[name] = values);
      return TransportResponse(res.statusCode, out, res.handleError((Object e) {
        throw e is HttpException ? TransportException('network', e.message) : e;
      }, test: (e) => e is HttpException));
    } on TimeoutException {
      throw TransportException('timeout', '${uri.host} did not answer in ${timeout.inSeconds} s');
    } on SocketException catch (e) {
      throw TransportException('network', 'Could not reach ${uri.host}: ${e.osError?.message ?? e.message}');
    } on OSError catch (e) {
      // HttpClient lets some through as they are: a connection the system closed while it was away.
      throw TransportException('network', 'Could not reach ${uri.host}: ${e.message}');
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
