import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:extension_engine/extension_engine.dart';
import 'package:test/test.dart';

/// Answers from [routes] by URL; records what was sent.
class FakeTransport implements Transport {
  final Map<String, TransportResponse Function()> routes;
  final sent = <({String method, Uri uri, Map<String, String> headers, List<int>? body})>[];
  FakeTransport(this.routes);

  @override
  Future<TransportResponse> send(String method, Uri uri, Map<String, String> headers, List<int>? body, Duration timeout) async {
    sent.add((method: method, uri: uri, headers: headers, body: body));
    final r = routes['$uri'];
    if (r == null) return TransportResponse(404, const {}, const Stream.empty());
    return r();
  }

  @override
  void close() {}
}

TransportResponse moved(String to, [int status = 302]) => TransportResponse(status, {'location': [to]}, const Stream.empty());
/// Never ends; [on] tells whether someone still listens.
TransportResponse endless(void Function(bool) on, {int status = 200, Map<String, List<String>> headers = const {}}) {
  final c = StreamController<List<int>>(onListen: () => on(true), onCancel: () => on(false));
  c.add([1]);
  return TransportResponse(status, headers, c.stream);
}

TransportResponse ok(String body) => TransportResponse(200, const {}, Stream.value(utf8.encode(body)));

Matcher fails(String code) => throwsA(isA<TransportException>().having((e) => e.code, 'code', code));

void main() {
  keepTimerWaiting();
  test('a connection the system closed is a network failure', () async {
    // As HttpClient.openUrl throws it on Android, once Hon was out of sight for a while.
    final t = HttpOverrides.runZoned(DartTransport.new, createHttpClient: (_) => _Closed());
    await expectLater(t.send('GET', Uri.parse('https://site.test/a'), {}, null, const Duration(seconds: 5)),
        throwsA(isA<TransportException>().having((e) => (e.code, e.message), 'code and message', ('network', 'Could not reach site.test: Connection reset by peer'))));
  });

  test('a body nobody wants is let go of when it never ends, or is long', () async {
    var listening = false;
    await endless((on) => listening = on).drain(within: const Duration(milliseconds: 100)).timeout(const Duration(seconds: 3));
    expect(listening, isFalse);

    var read = 0;
    final long = TransportResponse(200, const {}, Stream.fromIterable([for (var i = 0; i < 1000; i++) List.filled(1024, 0)]).map((c) {
      read++;
      return c;
    }));
    await long.drain();
    expect(read, lessThan(100));
  });

  test("a redirect whose own body never ends is still followed", () async {
    final t = FakeTransport({
      'https://a.test/': () => endless((_) {}, status: 302, headers: const {'location': ['https://a.test/there']}),
      'https://a.test/there': () => ok('here'),
    });
    final (u, res) = await sendFollowing(t, 'GET', Uri.parse('https://a.test/'), (_) => {}, timeout: const Duration(seconds: 1)).timeout(const Duration(seconds: 10));
    expect((u.path, res.status), ('/there', 200));
  });

  const wait = Duration(seconds: 5);
  Map<String, String> none(Uri _) => {};

  group('following redirects', () {
    test('a redirect from https to http is refused, unless allowed', () async {
      final t = FakeTransport({'https://a.test/x': () => moved('http://a.test/x'), 'http://a.test/x': () => ok('hi')});
      await expectLater(sendFollowing(t, 'GET', Uri.parse('https://a.test/x'), none, timeout: wait), fails('insecureRedirect'));
      expect(t.sent, hasLength(1), reason: 'nothing is asked of the http address');
      final (at, res) = await sendFollowing(t, 'GET', Uri.parse('https://a.test/x'), none, timeout: wait, allowInsecure: true);
      expect(at, Uri.parse('http://a.test/x'));
      expect(res.status, 200);
    });

    test('a redirect from http to https, or relative, is followed', () async {
      final t = FakeTransport({'http://a.test/x': () => moved('https://a.test/x'), 'https://a.test/x': () => moved('/y'), 'https://a.test/y': () => ok('hi')});
      final (at, res) = await sendFollowing(t, 'GET', Uri.parse('http://a.test/x'), none, timeout: wait);
      expect(at, Uri.parse('https://a.test/y'));
      expect(utf8.decode(await res.readAll(100, stall: wait)), 'hi');
    });

    test('stops after the most redirects allowed, and a redirect without a location fails', () async {
      final loop = FakeTransport({'https://a.test/x': () => moved('/x')});
      await expectLater(sendFollowing(loop, 'GET', Uri.parse('https://a.test/x'), none, timeout: wait, maxRedirects: 3), fails('tooManyRedirects'));
      expect(loop.sent, hasLength(4));
      final bare = FakeTransport({'https://a.test/x': () => TransportResponse(301, const {}, const Stream.empty())});
      await expectLater(sendFollowing(bare, 'GET', Uri.parse('https://a.test/x'), none, timeout: wait), fails('noLocation'));
    });

    test('with no redirects allowed, the redirect itself is the answer', () async {
      final t = FakeTransport({'https://a.test/x': () => moved('http://elsewhere.test/')});
      final (at, res) = await sendFollowing(t, 'GET', Uri.parse('https://a.test/x'), none, timeout: wait, maxRedirects: 0);
      expect((at, res.status), (Uri.parse('https://a.test/x'), 302));
    });

    test("each hop gets its own headers, and a 303 after a POST is a GET without the body", () async {
      final t = FakeTransport({'https://a.test/post': () => moved('https://b.test/done', 303), 'https://b.test/done': () => ok('done')});
      await sendFollowing(t, 'POST', Uri.parse('https://a.test/post'), (u) => {'host-was': u.host, 'content-type': 'application/json'},
          body: utf8.encode('{}'), timeout: wait);
      expect([for (final s in t.sent) (s.method, s.headers['host-was'], s.body != null, s.headers.containsKey('content-type'))],
          [('POST', 'a.test', true, true), ('GET', 'b.test', false, false)]);
    });
  });

  group('reading a body', () {
    test('past the limit fails', () async {
      final res = TransportResponse(200, const {}, Stream.fromIterable([Uint8List(600), Uint8List(600)]));
      await expectLater(res.readAll(1000, stall: wait), fails('tooLarge'));
    });

    test('a body that stops arriving fails', () async {
      final never = StreamController<List<int>>();
      final res = TransportResponse(200, const {}, never.stream);
      await expectLater(res.readAll(1000, stall: const Duration(milliseconds: 50)), fails('timeout'));
      await never.close();
    });

    Stream<List<int>> every(Duration gap, int bytes, int times) async* {
      for (var i = 0; i < times; i++) {
        await Future<void>.delayed(gap);
        yield Uint8List(bytes);
      }
    }

    test('a body that only trickles in fails; one that keeps arriving does not', () async {
      const stall = Duration(milliseconds: 100), gap = Duration(milliseconds: 20);
      final trickle = TransportResponse(200, const {}, every(gap, 10, 1000));
      await expectLater(trickle.readAll(1 << 20, stall: stall), fails('timeout'));
      final steady = TransportResponse(200, const {}, every(gap, 600, 20));
      expect(await steady.readAll(1 << 20, stall: stall), hasLength(12000), reason: 'longer than a stall in all, never slow');
    });

    test('a body that keeps arriving fails once it takes longer than its limit in all', () async {
      const stall = Duration(milliseconds: 100), gap = Duration(milliseconds: 20);
      final long = TransportResponse(200, const {}, every(gap, 600, 50));
      await expectLater(long.readAll(1 << 20, stall: stall, within: const Duration(milliseconds: 300)), fails('tooSlow'));
      final short = TransportResponse(200, const {}, every(gap, 600, 5));
      expect(await short.readAll(1 << 20, stall: stall, within: const Duration(seconds: 2)), hasLength(3000));
    });

    test('only the start is read, and the rest is let go', () async {
      var stopped = false;
      final whole = StreamController<List<int>>(onCancel: () => stopped = true);
      for (var i = 0; i < 5; i++) {
        whole.add(List.filled(1000, i));
      }
      final start = await TransportResponse(200, const {}, whole.stream).readStart(2500, stall: wait);
      expect(start, [...List.filled(1000, 0), ...List.filled(1000, 1), ...List.filled(500, 2)]);
      expect(stopped, isTrue);
      final atOnce = TransportResponse(200, const {}, Stream.value(Uint8List(3000000)));
      expect(await atOnce.readStart(2500, stall: wait), hasLength(2500), reason: 'all of it in one piece');
      expect(utf8.decode(await ok('hi').readStart(2500, stall: wait)), 'hi', reason: 'a file shorter than that is all of it');
      final never = StreamController<List<int>>();
      await expectLater(TransportResponse(200, const {}, never.stream).readStart(10, stall: const Duration(milliseconds: 50)), fails('timeout'));
      await never.close();
    });

    test('read as it arrives, a trickle fails the same way', () async {
      const stall = Duration(milliseconds: 100), gap = Duration(milliseconds: 20);
      final trickle = TransportResponse(200, const {}, every(gap, 10, 1000));
      await expectLater(trickle.arriving(stall: stall).drain<void>(), fails('timeout'));
    });
  });
}

class _Closed implements HttpClient {
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async => throw const OSError('Connection reset by peer', 104);
  @override
  dynamic noSuchMethod(Invocation i) => null;
}
