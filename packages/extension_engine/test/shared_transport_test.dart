import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:extension_engine/extension_engine.dart';
import 'package:test/test.dart';

Transport dart() => DartTransport();

Future<void> postFrom((Transport Function(), String, SendPort) a) async {
  final (make, url, reply) = a;
  final c = make();
  final r = await c.send('POST', Uri.parse(url), const {}, utf8.encode('héllo'), const Duration(seconds: 5));
  reply.send(await utf8.decodeStream(r.body));
  c.close();
}

/// Tells [closed] when the shared isolate closes it.
class Watched implements Transport {
  final SendPort closed;
  final _inner = DartTransport();
  Watched(this.closed);
  @override
  Future<TransportResponse> send(String method, Uri uri, Map<String, String> headers, List<int>? body, Duration timeout) =>
      _inner.send(method, uri, headers, body, timeout);
  @override
  void close() {
    _inner.close();
    closed.send('closed');
  }
}

Transport Function() watching(SendPort closed) => () => Watched(closed);

/// Throws on the shared isolate, outside any request.
class Exploding implements Transport {
  @override
  Future<TransportResponse> send(String method, Uri uri, Map<String, String> headers, List<int>? body, Duration timeout) {
    Timer.run(() => throw StateError('boom'));
    return Completer<TransportResponse>().future;
  }

  @override
  void close() {}
}

void main() {
  keepTimerWaiting();
  late HttpServer server;
  late String base;
  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((r) async {
      final res = r.response;
      switch (r.uri.path) {
        case '/big':
          res.headers.set('x-a', 'one');
          for (var i = 0; i < 64; i++) {
            res.add(List.filled(16 << 10, i));
            await res.flush();
          }
        case '/echo':
          res.write('${r.method} ${await utf8.decodeStream(r)}');
        case '/slow':
          await Future<void>.delayed(const Duration(seconds: 2));
      }
      await res.close();
    });
  });
  tearDownAll(() => server.close(force: true));

  test('requests from several isolates go through one transport, bodies both ways', () async {
    final shared = await SharedTransport.start(dart);
    addTearDown(shared.close);
    final make = shared.factory;
    final t = make();
    final r = await t.send('GET', Uri.parse('$base/big'), const {}, null, const Duration(seconds: 5));
    expect(r.status, 200);
    expect(r.header('x-a'), 'one');
    final bytes = await r.body.fold<List<int>>([], (a, b) => a..addAll(b));
    expect(bytes, hasLength(64 << 14));
    expect(bytes.last, 63);

    final answer = ReceivePort();
    await Isolate.spawn(postFrom, (make, '$base/echo', answer.sendPort));
    final posted = await answer.first;
    expect(posted, 'POST héllo');
    t.close();
  });

  test('failures, timeouts and a body given up halfway', () async {
    final shared = await SharedTransport.start(dart, idle: const Duration(milliseconds: 50));
    addTearDown(shared.close);
    final t = shared.factory();
    addTearDown(t.close);
    final dead = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = dead.port;
    await dead.close();
    await expectLater(t.send('GET', Uri.parse('http://127.0.0.1:$port/'), const {}, null, const Duration(seconds: 5)),
        throwsA(isA<TransportException>().having((e) => e.code, 'code', 'network')));
    await expectLater(t.send('GET', Uri.parse('$base/slow'), const {}, null, const Duration(milliseconds: 200)),
        throwsA(isA<TransportException>().having((e) => e.code, 'code', 'timeout')));

    final r = await t.send('GET', Uri.parse('$base/big'), const {}, null, const Duration(seconds: 5));
    await r.body.first;
    // Given up after one chunk; the next request still works, also after the transport idled.
    final again = await t.send('POST', Uri.parse('$base/echo'), const {}, [104, 105], const Duration(seconds: 5));
    expect(await utf8.decodeStream(again.body), 'POST hi');
    shared.factory().close();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final third = await t.send('GET', Uri.parse('$base/echo'), const {}, null, const Duration(seconds: 5));
    expect(await utf8.decodeStream(third.body), 'GET ');
  });

  test('the transport closes once idle, also when its clients went away without saying so', () async {
    final closed = ReceivePort();
    final shared = await SharedTransport.start(watching(closed.sendPort), idle: const Duration(milliseconds: 50));
    addTearDown(shared.close);
    final r = await shared.factory().send('GET', Uri.parse('$base/echo'), const {}, null, const Duration(seconds: 5));
    await r.body.drain<void>();
    expect(await closed.first.timeout(const Duration(seconds: 2)), 'closed');
  });

  test('Hon is told when the shared isolate dies', () async {
    final died = Completer<void>();
    final shared = await SharedTransport.start(Exploding.new, onDied: died.complete);
    addTearDown(shared.close);
    unawaited(shared.factory().send('GET', Uri.parse('$base/echo'), const {}, null, const Duration(seconds: 5)).then((_) {}, onError: (_) {}));
    await died.future.timeout(const Duration(seconds: 2));
  });
}
