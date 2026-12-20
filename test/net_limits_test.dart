import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/net.dart';

void main() {
  late HttpServer server;
  late String base;
  late Directory tmp;

  Future<void> send(HttpResponse r, {required int bytes, required int times}) async {
    r.bufferOutput = false;
    r.headers.contentType = ContentType('image', 'jpeg');
    try {
      for (var i = 0; i < times; i++) {
        r.add(List.filled(bytes, 0));
        await r.flush();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await r.close();
    } on Object {
      // The client gave up on it.
    }
  }

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('net_limits');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((r) => switch (r.uri.path) {
          '/trickle' => send(r.response, bytes: 10, times: 100),
          '/steady' => send(r.response, bytes: 2048, times: 50),
          _ => send(r.response, bytes: 2048, times: 3),
        });
  });

  tearDown(() async {
    await server.close(force: true);
    await tmp.delete(recursive: true);
  });

  test('an update download that only trickles in fails and leaves no file', () async {
    final into = File('${tmp.path}/hon.apk');
    await expectLater(
        Net().download(Uri.parse('$base/trickle'), into, maxBytes: 1 << 20, stall: const Duration(milliseconds: 300)),
        throwsA(isA<NetException>()));
    expect(tmp.listSync(), isEmpty);
  });

  test('a page for a source that keeps arriving fails past its limit in all; the same address for nobody does not', () async {
    final net = Net()..sourceAnswer = const Duration(milliseconds: 400);
    await expectLater(
        net.get(Uri.parse('$base/steady'), source: 'site', maxRetries: 0),
        throwsA(isA<NetException>().having((e) => e.message, 'message', contains('took too long to arrive'))));
    expect((await net.get(Uri.parse('$base/steady'), maxRetries: 0)).bytes, hasLength(2048 * 50));
    expect((await net.get(Uri.parse('$base/quick'), source: 'site', maxRetries: 0)).bytes, hasLength(2048 * 3));
  });
}
