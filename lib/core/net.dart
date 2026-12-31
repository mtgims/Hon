import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:extension_engine/extension_engine.dart';
import 'l10n.dart';
import 'work.dart';

class NetException implements Exception {
  final String message;
  final int status;
  NetException(this.message, [this.status = 0]);
  @override
  String toString() => message;
}

/// What an answer of [status] means for the reader, to go after what was asked for and a colon.
String whyStatus(int status) => switch (status) {
      401 => tr('the site wants you signed in ({status})', {'status': status}),
      404 || 410 => tr('gone from the site ({status})', {'status': status}),
      429 => tr('the site asks to slow down ({status})', {'status': status}),
      >= 400 && < 500 => tr('the site refuses it ({status})', {'status': status}),
      >= 500 => tr('the site has trouble, try again later ({status})', {'status': status}),
      _ => tr('the site sent an unexpected answer ({status})', {'status': status}),
    };

/// A site asked for no requests until [until], too long to wait out: nothing was sent.
class AskedToWait extends NetException {
  final DateTime until;
  AskedToWait(String host, this.until)
      : super(tr('{host} asks to wait {n} min', {'host': host, 'n': SiteWait.minutes(until.difference(DateTime.now()))}), 429);
}

/// The site turned this network away, as many do with VPNs' addresses: asking again won't help.
class NetworkRefused extends NetException {
  NetworkRefused() : super(tr('The site refuses this network: try without a VPN, or another one'), 403);
}

/// Holds the app's own requests to a source's sites (page images, covers, downloads) to the rate
/// limits its extension marks `images` and to the Retry-After those sites send.
abstract interface class SiteGate {
  /// Fails with [SlotDropped] once [wanted] turns false, and with [SiteWait] while the site asked
  /// for a long wait; nothing was counted then.
  Future<void> slot(String source, Uri u, {bool later = false, bool Function()? wanted});
  void retryAfter(String source, String host, Duration wait);
}

class Resp {
  final int status;
  final Uint8List bytes;
  final String contentType;
  final Uri uri;
  Resp(this.status, this.bytes, this.contentType, this.uri);
  String get text => utf8.decode(bytes, allowMalformed: true);

  /// Why it isn't a picture; null when it may be one.
  NetException? get noImage => status == 429
      ? NetException(tr('{host} asks to slow down', {'host': uri.host}), status)
      : status == 403 && isBlockPage(status, text)
          ? NetworkRefused()
          : status >= 400
              ? NetException(whyStatus(status), status)
              : bytes.isEmpty
                  ? NetException(tr('the server sent nothing'), status)
                  : null;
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

  /// How long the answer to a request for a source (a page image, a cover) may take to arrive
  /// in all. Past it the request fails and the caller's retry asks the source again, which may
  /// name a mirror. Waits at the [gate] don't count.
  Duration sourceAnswer = const Duration(minutes: 5);

  /// The most [send] reads of one answer: past it the request fails instead of filling memory.
  int maxBytes = 64 << 20;

  /// Recomputed on every redirect hop, so credentials never reach a third-party host.
  Map<String, String> Function(Uri) authHeaders = (_) => {};

  /// The platform's client for HTTPS (Cronet on Android, URLSession on iOS and macOS), when no proxy is set.
  Transport Function()? platform;

  /// Without one, or without a source, a request waits only for its own Retry-After, a minute at
  /// most.
  SiteGate? gate;
  Transport? _transport;

  Transport get _http {
    final dart = DartTransport(proxy: proxy.isEmpty ? null : proxy, environmentProxy: proxy.isEmpty, maxPerHost: 8);
    final make = platform;
    return _transport ??= make == null || proxy.isNotEmpty ? dart : RoutedTransport(make(), dart);
  }

  Future<WebSocket> socket(Uri uri) => openSocket(uri, proxy: proxy);

  /// Drops pooled connections after the proxy or the client changes.
  void reset() {
    _transport?.close();
    _transport = null;
  }

  Map<String, String> _headers(Uri u, Map<String, String> extra) =>
      {if (userAgent.isNotEmpty) 'user-agent': userAgent, ...authHeaders(u), ...extra};

  /// [maxRetries] 0 when the caller tries again itself. With [source], each hop waits for the
  /// [gate] ([later] when nobody looks at it yet). Once [stop] stops, a request still waiting
  /// at the gate never goes; one already sent ends where it is (waiting for the answer, reading
  /// it) once the work is dropped, while a paused one may arrive and be kept. Throws [Stopped].
  Future<Resp> get(Uri uri,
          {String? source, bool later = false, Stop? stop, bool follow = true, int maxRetries = -1, Map<String, String> headers = const {}}) =>
      send('GET', uri, source: source, later: later, stop: stop, follow: follow, maxRetries: maxRetries, headers: headers);

  /// [get], but only the first [bytes] bytes or a little more: the rest isn't asked for, nor
  /// read when the site sends it anyway. One try.
  Future<Resp> getStart(Uri uri, int bytes, {String? source, Stop? stop}) =>
      send('GET', uri, source: source, stop: stop, maxRetries: 0, headers: {'range': 'bytes=0-${bytes - 1}'}, start: bytes);

  Future<Resp> send(String method, Uri uri,
      {Object? jsonBody,
      String? source,
      bool later = false,
      Stop? stop,
      bool follow = true,
      int maxRetries = -1,
      Map<String, String> headers = const {},
      int? start}) async {
    final tries = maxRetries < 0 ? retries : maxRetries;
    final g = gate;
    final site = g == null || source == null ? null : (source: source, gate: g, later: later, wanted: stop == null ? null : () => !stop.stopped);
    Future<void> pause(Duration d) => stop == null ? Future.delayed(d) : stop.wait(d);
    for (var attempt = 0;; attempt++) {
      stop?.check();
      try {
        final (r, wait) = await _once(method, uri, jsonBody, follow, site, source == null ? null : sourceAnswer, headers, stop?.dropped, start);
        if (wait != null && attempt < tries) {
          // With a gate, the next try waits there.
          if (site == null) {
            if (wait > const Duration(minutes: 1)) throw AskedToWait(r.uri.host, DateTime.now().add(wait));
            await pause(wait);
          }
          continue;
        }
        if (r.status >= 500 && attempt < tries && method == 'GET') {
          await pause(Duration(seconds: 1 << attempt));
          continue;
        }
        return r;
      } on Stopped {
        rethrow;
      } on SlotDropped {
        throw Stopped(stop?.reason ?? StopReason.gone);
      } on SiteWait catch (e) {
        throw AskedToWait(e.host, e.until);
      } on Exception catch (e) {
        if (e is NetException) rethrow;
        if (attempt >= tries || method != 'GET') {
          throw NetException('${uri.host}: ${_short(e)}');
        }
        await pause(Duration(seconds: 1 << attempt));
      }
    }
  }

  /// Without site credentials. Fails on an https to http redirect, past [maxBytes], or when less
  /// than 1 KB arrives in a [stall], leaving no partial file. [progress] gets (received, total),
  /// total 0 if unknown.
  Future<void> download(Uri uri, File into,
      {required int maxBytes, Duration stall = const Duration(seconds: 60), void Function(int done, int total)? progress}) async {
    final part = File('${into.path}.part');
    IOSink? sink;
    try {
      final res = await _plainGet(uri);
      if (res.status != 200) {
        await res.drain();
        throw NetException('${uri.host}: ${whyStatus(res.status)}', res.status);
      }
      final length = int.tryParse(res.header('content-length') ?? '') ?? 0;
      final total = length > 0 ? length : 0;
      if (total > maxBytes) throw NetException(tr('{host}: the file is larger than expected', {'host': uri.host}));
      await into.parent.create(recursive: true);
      sink = part.openWrite();
      var done = 0;
      await for (final chunk in res.arriving(stall: stall)) {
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
        throw NetException('${uri.host}: ${whyStatus(res.status)}', res.status);
      }
      return await _read(res, uri, maxBytes);
    } on Exception catch (e) {
      if (e is NetException) rethrow;
      throw NetException('${uri.host}: ${_short(e)}');
    }
  }

  Future<TransportResponse> _plainGet(Uri uri) async =>
      (await sendFollowing(_http, 'GET', uri, (_) => {if (userAgent.isNotEmpty) 'user-agent': userAgent}, timeout: timeout, maxRedirects: 8)).$2;

  Future<Uint8List> _read(TransportResponse res, Uri uri, int max, {Duration? within, Stop? stop, int? start}) async {
    final body = stop == null ? res : TransportResponse(res.status, res.headers, _cut(res.body, stop));
    try {
      return await (start == null ? body.readAll(max, stall: timeout, within: within) : body.readStart(start, stall: timeout, within: within));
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
        TransportException(code: 'tooSlow') => tr('took too long to arrive'),
        TransportException(code: 'timeout') => tr('timed out'),
        TransportException() => e.message,
        SocketException() => e.osError?.message ?? e.message,
        HandshakeException() => tr('TLS handshake failed'),
        _ => '$e',
      };

  /// The answer, and how long a 429 asks to wait.
  Future<(Resp, Duration?)> _once(String method, Uri uri, Object? body, bool follow,
      ({String source, SiteGate gate, bool later, bool Function()? wanted})? site, Duration? within, Map<String, String> extra, Stop? stop, int? start) async {
    try {
      final (u, res) = await _unless(stop, sendFollowing(
          _http,
          method,
          uri,
          (u) => {..._headers(u, extra), if (body != null) 'content-type': 'application/json; charset=utf-8'},
          body: body == null ? null : utf8.encode(jsonEncode(body)), // some APIs ignore chunked bodies
          timeout: timeout,
          maxRedirects: follow ? 5 : 0,
          // Sites move images to plain http; credentials only go to https (Extensions.headersFor).
          allowInsecure: true,
          before: site == null ? null : (u) => site.gate.slot(site.source, u, later: site.later, wanted: site.wanted)), (late) => late.$2.cancel());
      final wait = res.status == 429 ? retryAfter(res.header('retry-after')) ?? const Duration(seconds: 15) : null;
      if (wait != null) site?.gate.retryAfter(site.source, u.host, wait);
      final r = Resp(res.status, await _read(res, u, maxBytes, within: within, stop: stop, start: start), res.contentType?.mimeType ?? '', u);
      return (r, wait);
    } on TransportException catch (e) {
      if (e.code case 'tooManyRedirects' || 'noLocation') throw NetException('${uri.host}: ${_short(e)}');
      rethrow;
    }
  }

  /// [f]'s value, or [Stopped] as soon as [stop] stops; what [f] brings after that is handed to
  /// [late], to let go of.
  static Future<T> _unless<T>(Stop? stop, Future<T> f, void Function(T) late) {
    if (stop == null) return f;
    stop.check();
    final out = Completer<T>();
    final off = stop.onStop(() {
      if (!out.isCompleted) out.completeError(Stopped(stop.reason!));
    });
    f.then((v) {
      off();
      out.isCompleted ? late(v) : out.complete(v);
    }, onError: (Object e, StackTrace st) {
      off();
      if (!out.isCompleted) out.completeError(e, st);
    });
    return out.future;
  }

  /// [body], ended with [Stopped] once [stop] stops; the transport's read is cancelled then, so
  /// the rest isn't downloaded.
  static Stream<List<int>> _cut(Stream<List<int>> body, Stop stop) {
    late final StreamController<List<int>> out;
    StreamSubscription<List<int>>? sub;
    void Function()? off;
    out = StreamController<List<int>>(
      onListen: () {
        sub = body.listen(out.add, onError: out.addError, onDone: () {
          off?.call();
          unawaited(out.close());
        });
        off = stop.onStop(() {
          unawaited(sub?.cancel());
          if (out.isClosed) return;
          out.addError(Stopped(stop.reason!));
          unawaited(out.close());
        });
      },
      onPause: () => sub?.pause(),
      onResume: () => sub?.resume(),
      onCancel: () {
        off?.call();
        return sub?.cancel();
      },
    );
    return out.stream;
  }
}
