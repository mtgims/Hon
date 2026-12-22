import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/net.dart';
import 'package:hon/core/work.dart';

void main() {
  late ServerSocket server;
  late String base;
  late Completer<void> asked, sending, gone, answer;

  // A raw server: Dart's HttpServer never tells a handler that the client went away.
  Future<void> serve(Socket s, String path) async {
    s.done.catchError((_) {});
    if (path == '/late') await answer.future;
    final chunks = path == '/short' ? 5 : 500;
    s.add('HTTP/1.1 200 OK\r\nContent-Length: ${chunks * 2048}\r\nContent-Type: image/jpeg\r\n\r\n'.codeUnits);
    for (var i = 0; i < chunks && !gone.isCompleted; i++) {
      s.add(List.filled(2048, 0));
      if (!sending.isCompleted) sending.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  setUp(() async {
    asked = Completer();
    sending = Completer();
    gone = Completer();
    answer = Completer();
    server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((s) {
      var started = false;
      void left() => gone.isCompleted ? null : gone.complete();
      s.listen((data) {
        if (started) return;
        started = true;
        if (!asked.isCompleted) asked.complete();
        unawaited(serve(s, String.fromCharCodes(data).split(' ')[1]));
      }, onError: (_) => left(), onDone: left);
    });
  });

  tearDown(() => server.close());

  Future<bool> within(Future<void> f, int ms) => Future.any([f.then((_) => true), Future.delayed(Duration(milliseconds: ms), () => false)]);

  test('a request dropped while its answer arrives ends at once, and the site stops sending', () async {
    final stop = Stop();
    final got = Net().get(Uri.parse('$base/endless'), stop: stop);
    await sending.future;
    stop.stop();
    final sw = Stopwatch()..start();
    await expectLater(got, throwsA(isA<Stopped>()));
    expect(sw.elapsedMilliseconds, lessThan(300));
    expect(await within(gone.future, 2000), isTrue, reason: 'the connection was let go');
  });

  test('a request dropped before its answer comes ends at once, and the late answer is let go unread', () async {
    final stop = Stop();
    final got = Net().get(Uri.parse('$base/late'), stop: stop);
    await asked.future;
    stop.stop();
    final sw = Stopwatch()..start();
    await expectLater(got, throwsA(isA<Stopped>()));
    expect(sw.elapsedMilliseconds, lessThan(300));
    answer.complete();
    expect(await within(gone.future, 2000), isTrue, reason: 'the late answer was not read to its end');
  });

  test('a request already sent when its work is paused still arrives, to be kept', () async {
    final stop = Stop();
    final got = Net().get(Uri.parse('$base/short'), stop: stop);
    await sending.future;
    stop.stop(StopReason.paused);
    final r = await got;
    expect(r.status, 200);
    expect(r.bytes.length, 5 * 2048);
  });

  test('a paused request is let go once its work is removed', () async {
    final stop = Stop();
    final got = Net().get(Uri.parse('$base/endless'), stop: stop);
    await sending.future;
    stop.stop(StopReason.paused);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    stop.stop(StopReason.removed);
    await expectLater(got, throwsA(isA<Stopped>()));
    expect(await within(gone.future, 2000), isTrue);
  });

  test('a request stopped before it starts never reaches the site', () async {
    final stop = Stop()..stop();
    await expectLater(Net().get(Uri.parse('$base/short'), stop: stop), throwsA(isA<Stopped>()));
    expect(await within(asked.future, 300), isFalse);
  });
}
