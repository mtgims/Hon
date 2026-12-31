import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:qjs/qjs.dart' show keepTimerWaiting;

import 'transport.dart';

/// One [Transport] on an isolate of its own, used by every extension isolate. A platform client
/// (Cronet, URLSession) then has one engine, one set of threads and one connection pool for all
/// extensions, instead of one per extension running.
class SharedTransport {
  final Isolate _isolate;
  final SendPort _port;
  final Future<void> _exited;
  bool _closed = false;
  SharedTransport._(this._isolate, this._port, this._exited);

  /// [make] runs on the shared isolate, so it must be sendable (top-level or static). The
  /// transport is closed after [idle] with no request and made again for the next. [onDied] is
  /// called if the isolate ends without [close]: its clients get no answers any more.
  static Future<SharedTransport> start(Transport Function() make,
      {Duration idle = const Duration(seconds: 30), void Function()? onDied}) async {
    final ready = ReceivePort(), exit = ReceivePort();
    final Isolate iso;
    try {
      iso = await Isolate.spawn(_serve, (ready.sendPort, make, idle.inMilliseconds), onExit: exit.sendPort, debugName: 'transport');
    } catch (_) {
      ready.close();
      exit.close();
      rethrow;
    }
    final port = await ready.first as SendPort;
    final exited = exit.first.whenComplete(exit.close);
    final shared = SharedTransport._(iso, port, exited);
    unawaited(exited.then((_) {
      if (!shared._closed) onDied?.call();
    }));
    return shared;
  }

  /// For [NetConfig.platform]: each call is a client of this transport, from any isolate.
  Transport Function() get factory {
    final port = _port;
    return () => _Client(port);
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _port.send(const ['quit']);
    await _exited.timeout(const Duration(seconds: 5), onTimeout: () => _isolate.kill(priority: Isolate.immediate));
  }
}

class _Client implements Transport {
  final SendPort _server;
  bool _closed = false;

  _Client(this._server);

  @override
  Future<TransportResponse> send(String method, Uri uri, Map<String, String> headers, List<int>? body, Duration timeout) {
    if (_closed) throw StateError('Transport closed');
    final port = ReceivePort();
    final head = Completer<TransportResponse>();
    var ended = false;
    late final StreamController<List<int>> out;
    out = StreamController<List<int>>(onCancel: () {
      if (!ended) _server.send(['cancel', port.sendPort]);
      port.close();
    });
    port.listen((m) {
      final l = m as List;
      switch (l[0]) {
        case 'head':
          head.complete(TransportResponse(l[1] as int, {
            for (final e in (l[2] as Map).entries) '${e.key}': [for (final v in e.value as List) '$v'],
          }, out.stream));
        case 'data':
          out.add((l[1] as TransferableTypedData).materialize().asUint8List());
        case 'end':
          ended = true;
          port.close();
          unawaited(out.close());
        case 'error':
          ended = true;
          port.close();
          final e = TransportException(l[1] as String, l[2] as String);
          if (!head.isCompleted) {
            head.completeError(e);
          } else {
            out.addError(e);
            unawaited(out.close());
          }
      }
    });
    _server.send([
      'send',
      port.sendPort,
      method,
      uri.toString(),
      headers,
      body == null ? null : TransferableTypedData.fromList([body is Uint8List ? body : Uint8List.fromList(body)]),
      timeout.inMilliseconds,
    ]);
    return head.future;
  }

  @override
  void close() => _closed = true;
}

// Clients can't be counted: an extension's isolate may be killed without closing its client.
// So the transport closes once no request has been running for a while.
void _serve((SendPort, Transport Function(), int) boot) {
  keepTimerWaiting();
  final (ready, make, idleMs) = boot;
  final inbox = ReceivePort();
  Transport? transport;
  Timer? idle;
  final running = <SendPort, StreamSubscription<List<int>>>{};
  // Asked and not answered yet, and of those the ones the client gave up on meanwhile.
  final waiting = <SendPort>{}, cancelled = <SendPort>{};

  void settled() {
    idle?.cancel();
    if (running.isNotEmpty || waiting.isNotEmpty) return;
    idle = Timer(Duration(milliseconds: idleMs), () {
      transport?.close();
      transport = null;
    });
  }

  void fail(SendPort reply, Object e) => reply.send(['error', e is TransportException ? e.code : 'network', '$e']);

  void send(List<Object?> m) {
    final [_, reply as SendPort, method as String, url as String, headers as Map, body as TransferableTypedData?, ms as int] = m;
    idle?.cancel();
    final Future<TransportResponse> answer;
    try {
      answer = (transport ??= make()).send(method, Uri.parse(url), headers.cast(), body?.materialize().asUint8List(), Duration(milliseconds: ms));
    } catch (e) {
      fail(reply, e);
      settled();
      return;
    }
    waiting.add(reply);
    answer.then((res) {
      waiting.remove(reply);
      if (cancelled.remove(reply)) {
        unawaited(res.drain().whenComplete(settled));
        return;
      }
      reply.send(['head', res.status, res.headers]);
      running[reply] = res.body.listen(
        (chunk) => reply.send(['data', TransferableTypedData.fromList([chunk is Uint8List ? chunk : Uint8List.fromList(chunk)])]),
        onError: (Object e) {
          running.remove(reply);
          fail(reply, e);
          settled();
        },
        onDone: () {
          running.remove(reply);
          reply.send(const ['end']);
          settled();
        },
        cancelOnError: true,
      );
    }, onError: (Object e) {
      waiting.remove(reply);
      cancelled.remove(reply);
      fail(reply, e);
      settled();
    });
  }

  inbox.listen((m) {
    final l = m as List;
    switch (l[0]) {
      case 'send':
        send(l);
      case 'cancel':
        final sub = running.remove(l[1]);
        if (sub != null) {
          unawaited(sub.cancel());
          settled();
        } else if (waiting.contains(l[1])) {
          cancelled.add(l[1] as SendPort);
        }
      case 'quit':
        idle?.cancel();
        for (final s in running.values) {
          unawaited(s.cancel());
        }
        transport?.close();
        inbox.close();
        Isolate.exit();
    }
  });
  ready.send(inbox.sendPort);
}
