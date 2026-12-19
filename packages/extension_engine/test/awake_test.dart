import 'dart:async';
import 'dart:io' show sleep;
import 'dart:typed_data';

import 'package:extension_engine/extension_engine.dart';
import 'package:test/test.dart';

// sleep() holds the isolate the way Android's freezer holds a backgrounded app: the wall clock
// runs on, and no timer fires until it lets go.
void freeze(Duration d) => sleep(d);

void main() {
  test('a limit gives up once its time has passed, not before', () async {
    final sw = Stopwatch()..start();
    await expectLater(Awake.within(Completer<void>().future, const Duration(milliseconds: 300)), throwsA(isA<TimeoutException>()));
    expect(sw.elapsedMilliseconds, inInclusiveRange(300, 600));
    expect(await Awake.within(Future.value(1), const Duration(seconds: 1)), 1);
    expect(await Awake.within(Completer<int>().future, const Duration(milliseconds: 100), onTimeout: () => 2), 2);
  });

  test('an answer that comes just after a freeze is still in time', () async {
    final answer = Completer<String>();
    final waiting = Awake.within(answer.future, const Duration(milliseconds: 1500));
    final wall = Completer<String>().future.timeout(const Duration(milliseconds: 1500));
    unawaited(wall.catchError((Object _) => 'timed out'));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    freeze(const Duration(seconds: 3));
    Timer(const Duration(milliseconds: 200), () => answer.complete('here'));
    expect(await waiting, 'here');
    await expectLater(wall, throwsA(isA<TimeoutException>()), reason: 'the wall clock counted the freeze');
  });

  test('a periodic timer never catches up after a freeze', () async {
    var fired = 0;
    final t = Awake.periodic(const Duration(milliseconds: 200), () => fired++);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    freeze(const Duration(seconds: 3));
    await Future<void>.delayed(const Duration(milliseconds: 150));
    t.cancel();
    expect(fired, lessThanOrEqualTo(1), reason: 'a freeze counts one tick, wherever it falls');
    expect(t.isActive, isFalse);
  });

  test('a stream fails when nothing arrives in its window, and not because of a freeze', () async {
    final quiet = StreamController<int>();
    await expectLater(Awake.stalls(quiet.stream, const Duration(milliseconds: 200)).toList(), throwsA(isA<TimeoutException>()));
    await quiet.close();

    final later = StreamController<int>();
    final read = Awake.stalls(later.stream, const Duration(milliseconds: 1500)).toList();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    freeze(const Duration(seconds: 3));
    Timer(const Duration(milliseconds: 200), () {
      later.add(1);
      later.close();
    });
    expect(await read, [1]);
  });

  test('a body read survives a freeze in the middle of it', () async {
    final body = StreamController<List<int>>();
    final res = TransportResponse(200, const {}, body.stream);
    final read = res.readAll(1 << 20, stall: const Duration(milliseconds: 1500), atLeast: 1);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    freeze(const Duration(seconds: 3));
    Timer(const Duration(milliseconds: 200), () {
      body.add(Uint8List(10));
      body.close();
    });
    expect(await read, hasLength(10));
  });

  test('nothing keeps ticking once every wait is over', () {
    // A ticker left running holds a widget test open, and one made under a test's fake clock
    // would never tick in the next test.
    final made = <Timer>[];
    runZoned(() {
      final a = Awake.timer(const Duration(seconds: 1)), b = Awake.timer(const Duration(seconds: 2), () {});
      a.cancel();
      expect(made.single.isActive, isTrue, reason: 'b still waits');
      b.cancel();
      expect(made.single.isActive, isFalse);
      Awake.timer(const Duration(seconds: 1)).cancel();
      expect(made, hasLength(2), reason: 'a new wait starts a new ticker');
      expect(made.last.isActive, isFalse);
    }, zoneSpecification: ZoneSpecification(createPeriodicTimer: (self, parent, zone, every, f) {
      final t = parent.createPeriodicTimer(zone, every, f);
      made.add(t);
      return t;
    }));
  });
}
