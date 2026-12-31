import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:extension_engine/extension_engine.dart';
import 'package:test/test.dart';

/// Run with [Isolate.spawnUri], so in an isolate group of its own.
void main(List<String> args, SendPort ready) => serveExtensions((ready, FakePlatform.new));

Future<SendPort> openApart() async {
  final ready = ReceivePort();
  await Isolate.spawnUri(Uri.base.resolve('test/support/apart.dart'), const [], ready.sendPort);
  return await ready.first as SendPort;
}

/// [suite] with its extensions' engines beside the test, then in a heap of their own.
void inBothHomes(void Function(Future<ExtensionHome?> Function() home) suite) {
  keepTimerWaiting();
  group('beside the app', () => suite(() async => null));
  group('in a heap of their own', () {
    late final ExtensionHome home;
    setUpAll(() async => home = ExtensionHome(await openApart()));
    tearDownAll(() => expect(home.lost, isFalse));
    suite(() async => home);
  });
}

/// Answers with when it was asked, or on /page with what it was asked. /die ends its isolate.
class FakePlatform implements Transport {
  @override
  Future<TransportResponse> send(String method, Uri uri, Map<String, String> headers, List<int>? body, Duration timeout) {
    if (uri.path == '/die') {
      Timer.run(() => throw StateError('the client died'));
      return Completer<TransportResponse>().future;
    }
    final text = uri.path == '/page' ? 'platform $method ${uri.path}, set-cookie kept' : '${DateTime.now().microsecondsSinceEpoch}';
    return Future.value(TransportResponse(200, {'content-type': ['text/plain'], 'set-cookie': ['a=1']}, Stream.value(utf8.encode(text))));
  }

  @override
  void close() {}
}
