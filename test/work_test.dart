import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart' hide Retry;
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/work.dart';
import 'package:hon/sources/source.dart';

import 'browse_test.dart' show FeedSource;

/// A series whose page arrives in two parts, each when the test says.
class PartsSource extends FeedSource {
  PartsSource() : super('p', 'Parts');
  var loads = 0;
  Stop? given;
  final first = Completer<void>(), rest = Completer<void>();
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) => detailInParts(g, null);
  @override
  Future<Gallery> detailInParts(Gallery g, void Function(Gallery first)? onPart, {Stop? stop}) async {
    loads++;
    given = stop;
    final s = Gallery(source: id, id: g.id, title: g.title, kind: 'series');
    await first.future;
    onPart?.call(s..chapters.add(Chapter(id: '1', title: '', number: 1)));
    await rest.future;
    return s..chapters.add(Chapter(id: '2', title: '', number: 2));
  }

}

/// Searches until the test lets each one answer; counts how many search at once.
class GatedSource extends FeedSource {
  GatedSource(String id, this.gates) : super(id, 'Gated $id');
  final List<Completer<void>> gates;
  static var running = 0, most = 0;
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async {
    running++;
    if (running > most) most = running;
    try {
      final c = Completer<void>();
      gates.add(c);
      await c.future;
      return ResultPage([Gallery(source: id, id: 'g', title: '$name result', pages: 3)]);
    } finally {
      running--;
    }
  }
}

void main() {
  test('a limit ends with the work it belongs to', () async {
    final stop = Stop(), never = Completer<int>();
    final f = stop.within(never.future, const Duration(minutes: 1));
    stop.stop(StopReason.removed);
    await expectLater(f, throwsA(isA<Stopped>().having((e) => e.reason, 'reason', StopReason.removed)));
    expect(await Stop().within(never.future, const Duration(milliseconds: 100), onTimeout: () => 7), 7);
    expect(await Stop().within(Future.value(3), const Duration(minutes: 1)), 3);
    // Time Hon held the work back itself doesn't count, up to as long again.
    var held = Duration.zero;
    final slow = Future<int>.delayed(const Duration(milliseconds: 500), () => 5);
    Timer(const Duration(milliseconds: 100), () => held = const Duration(milliseconds: 280));
    expect(await Stop().within(slow, const Duration(milliseconds: 300), held: () => held, onTimeout: () => 7), 5);
    final took = Stopwatch()..start();
    expect(await Stop().within(never.future, const Duration(milliseconds: 200), held: () => took.elapsed * 3, onTimeout: () => 7), 7);
    expect(took.elapsedMilliseconds, inInclusiveRange(400, 900));
  });

  group('Stop', () {
    test('what waits for a stop is taken off alone, though the same is waited with twice', () {
      final stop = Stop();
      var told = 0;
      void f() => told++;
      final off = stop.onStop(f);
      stop.onStop(f);
      off();
      off();
      stop.stop();
      expect(told, 1);
    });

    test('a step that comes back after the stop throws, with the reason it was stopped for', () async {
      final stop = Stop(), wait = Completer<int>();
      final step = stop.step(wait.future);
      stop.stop(StopReason.paused);
      wait.complete(1);
      await expectLater(step, throwsA(isA<Stopped>().having((s) => s.reason, 'reason', StopReason.paused)));
    });

    test('the first reason given wins', () {
      final stop = Stop()
        ..stop(StopReason.removed)
        ..stop(StopReason.paused);
      expect(stop.reason, StopReason.removed);
    });
  });

  group('Stop, children and waits', () {
    test('removed replaces an earlier reason, in the children too', () {
      final stop = Stop(), child = stop.child();
      stop.stop(StopReason.paused);
      expect(child.reason, StopReason.paused);
      stop.stop(StopReason.removed);
      expect((stop.reason, child.reason), (StopReason.removed, StopReason.removed));
    });

    test('stopping a child leaves its parent going; a child of a stopped one starts stopped', () {
      final stop = Stop(), child = stop.child();
      child.stop();
      expect(stop.stopped, isFalse);
      stop.stop(StopReason.paused);
      expect(stop.child().reason, StopReason.paused);
    });

    test('dropped stops when the work is removed or gone, even after a pause, but not for the pause', () {
      final paused = Stop(), gone = Stop();
      final d = paused.dropped;
      paused.stop(StopReason.paused);
      expect(d.stopped, isFalse);
      paused.stop(StopReason.removed);
      expect(d.reason, StopReason.removed);
      gone.stop();
      expect(gone.dropped.reason, StopReason.gone, reason: 'asked for after it stopped');
      expect((Stop()..stop(StopReason.paused)).dropped.stopped, isFalse);
    });

    test('a wait ends as soon as it is stopped', () async {
      final stop = Stop(), clock = Stopwatch()..start();
      final wait = stop.wait(const Duration(hours: 1));
      await pumpEventQueue();
      stop.stop(StopReason.paused);
      await expectLater(wait, throwsA(isA<Stopped>()));
      expect(clock.elapsed, lessThan(const Duration(seconds: 5)));
    });
  });

  group('Retry', () {
    test('tries as often as it is told, the first try counted, telling each which it is', () async {
      final seen = <int>[];
      final retry = Retry(3, wait: (_) => Duration.zero);
      await expectLater(retry.run<void>((n) async {
        seen.add(n);
        throw SourceException('down');
      }), throwsA(isA<SourceException>()));
      expect(seen, [0, 1, 2]);
      expect(await retry.run((n) async => n == 0 ? throw SourceException('once') : n), 1);
    });

    test('a stop is never tried again, and neither is an error it is told to leave', () async {
      var n = 0;
      final retry = Retry(5, wait: (_) => Duration.zero, when: (e) => e is! FormatException);
      await expectLater(retry.run<void>((_) async {
        n++;
        throw const Stopped(StopReason.removed);
      }), throwsA(isA<Stopped>()));
      await expectLater(retry.run<void>((_) async {
        n++;
        throw const FormatException('bad');
      }), throwsFormatException);
      expect(n, 2);
    });

    test('waits double from a second up to half a minute', () {
      expect([for (var i = 0; i < 8; i++) Retry.doubling(i).inSeconds], [1, 2, 4, 8, 16, 30, 30, 30]);
    });
  });

  group('Pool', () {
    test('runs at most its limit at once, the rest in the order they came', () async {
      final pool = Pool(2), order = <int>[], gates = [for (var i = 0; i < 5; i++) Completer<void>()];
      var running = 0, most = 0;
      final jobs = [
        for (var i = 0; i < 5; i++)
          pool.run(() async {
            order.add(i);
            running++;
            most = running > most ? running : most;
            await gates[i].future;
            running--;
          }),
      ];
      await pumpEventQueue();
      expect(order, [0, 1]);
      gates[1].complete();
      await pumpEventQueue();
      expect(order, [0, 1, 2]);
      for (final g in gates) {
        if (!g.isCompleted) g.complete();
      }
      await Future.wait(jobs);
      expect(order, [0, 1, 2, 3, 4]);
      expect(most, 2);
    });

    test('newest first: the last job asked for starts as soon as a place frees', () async {
      final pool = Pool(1, newestFirst: true), order = <int>[], gates = [for (var i = 0; i < 4; i++) Completer<void>()];
      final jobs = <Future<void>>[];
      for (var i = 0; i < 4; i++) {
        jobs.add(pool.run(() async {
          order.add(i);
          await gates[i].future;
        }));
        await pumpEventQueue();
      }
      expect(order, [0]);
      gates[0].complete();
      await pumpEventQueue();
      expect(order, [0, 3]);
      for (final g in gates) {
        if (!g.isCompleted) g.complete();
      }
      await Future.wait(jobs);
      expect(order, [0, 3, 2, 1]);
    });

    test('newest first: jobs asked for together keep their order, ahead of those asked before', () async {
      final pool = Pool(1, newestFirst: true), order = <String>[], hold = Completer<void>();
      Future<void> job(String name) => pool.run(() async {
            order.add(name);
            if (name == 'held') await hold.future;
          });
      final jobs = [job('held')];
      await pumpEventQueue();
      jobs.addAll([job('a1'), job('a2'), job('a3')]);
      await pumpEventQueue();
      jobs.addAll([job('b1'), job('b2'), job('b3')]);
      await pumpEventQueue();
      hold.complete();
      await Future.wait(jobs);
      expect(order, ['held', 'b1', 'b2', 'b3', 'a1', 'a2', 'a3']);
    });

    test('newest first: a job stopped while it waits leaves the order of the others as it was', () async {
      final pool = Pool(1, newestFirst: true), order = <String>[], hold = Completer<void>(), stop = Stop();
      Future<void> job(String name, {Stop? s}) => pool.run(() async {
            order.add(name);
            if (name == 'held') await hold.future;
          }, stop: s);
      final jobs = [job('held')];
      await pumpEventQueue();
      final gone = job('a1', s: stop);
      jobs.addAll([job('a2'), job('a3')]);
      stop.stop();
      jobs.add(job('a4'));
      await expectLater(gone, throwsA(isA<Stopped>()));
      hold.complete();
      await Future.wait(jobs);
      expect(order, ['held', 'a2', 'a3', 'a4']);
    });

    test('a job hurried by its key is the next to start', () async {
      final pool = Pool(1, newestFirst: true), order = <String>[], hold = Completer<void>();
      Future<void> job(String name) => pool.run(() async {
            order.add(name);
            if (name == 'held') await hold.future;
          }, apart: {name});
      final jobs = [job('held')];
      await pumpEventQueue();
      jobs.addAll([job('a'), job('b'), job('c')]);
      pool.hurry('b');
      jobs.add(job('d'));
      pool.hurry('nobody');
      hold.complete();
      await Future.wait(jobs);
      expect(order, ['held', 'b', 'a', 'c', 'd']);
    });

    test('a job that lets go of its place frees it once, and still gives its answer', () async {
      final pool = Pool(1), hold = Completer<int>(), second = Completer<void>(), order = <int>[];
      late void Function() free;
      var takenBack = false;
      final first = pool.run(() => hold.future, letGo: (f) {
        free = f;
        return () => takenBack = true;
      });
      final others = [
        for (var i = 2; i < 4; i++)
          pool.run(() async {
            order.add(i);
            if (i == 2) await second.future;
          }),
      ];
      await pumpEventQueue();
      expect(order, isEmpty);
      free();
      free();
      await pumpEventQueue();
      expect(order, [2]);
      hold.complete(7);
      expect(await first, 7);
      expect(takenBack, isTrue);
      await pumpEventQueue();
      expect(order, [2], reason: 'its place was free already');
      second.complete();
      await Future.wait(others);
      expect(pool.running, 0);
    });

    test('a job stopped while it waits never starts, and gives its place to the next', () async {
      final pool = Pool(1), hold = Completer<void>(), stop = Stop();
      final started = <String>[];
      final first = pool.run(() async {
        started.add('first');
        await hold.future;
      });
      final dropped = pool.run(() async => started.add('dropped'), stop: stop);
      final next = pool.run(() async => started.add('next'));
      stop.stop();
      await expectLater(dropped, throwsA(isA<Stopped>()));
      hold.complete();
      await Future.wait([first, next]);
      expect(started, ['first', 'next']);
      expect(pool.running, 0);
    });

    test('jobs whose keys clash never run side by side, and a later job that clashes with none goes first', () async {
      final pool = Pool(3), started = <String>[];
      final gates = {for (final n in ['a', 'b', 'c']) n: Completer<void>()};
      Future<void> job(String n) async {
        started.add(n);
        await gates[n]!.future;
      }

      final jobs = [
        pool.run(() => job('a'), apart: {'cdn.test'}),
        pool.run(() => job('b'), apart: {'b.test', 'cdn.test'}),
        pool.run(() => job('c'), apart: {'c.test'}),
      ];
      await pumpEventQueue();
      expect(started, ['a', 'c']);
      gates['a']!.complete();
      await pumpEventQueue();
      expect(started, ['a', 'c', 'b']);
      gates['b']!.complete();
      gates['c']!.complete();
      await Future.wait(jobs);
      expect(pool.running, 0);
    });

    test('a job waiting for its keys to be free can be stopped', () async {
      final pool = Pool(2), hold = Completer<void>(), stop = Stop();
      final first = pool.run(() => hold.future, apart: {'x'});
      final second = pool.run(() async => fail('started'), apart: {'x'}, stop: stop);
      await pumpEventQueue();
      stop.stop(StopReason.removed);
      await expectLater(second, throwsA(isA<Stopped>().having((s) => s.reason, 'reason', StopReason.removed)));
      hold.complete();
      await first;
      expect((pool.running, pool.waiting), (0, 0));
    });

    test('a job that fails frees its place', () async {
      final pool = Pool(1);
      await expectLater(pool.run<void>(() async => throw StateError('x')), throwsStateError);
      expect(await pool.run(() async => 7), 7);
    });
  });

  group('Turns', () {
    test('a job moved up goes before those that came later, after those that came sooner', () async {
      final turns = Turns(1), stop = Stop(), gate = Completer<void>(), ran = <String>[];
      final jobs = [turns.run('first', 0, () => gate.future, stop: stop)];
      for (final (k, level) in [('a', 1), ('late', 3), ('b', 1), ('late', 3), ('c', 0)]) {
        jobs.add(turns.run(k, level, () async => ran.add('$k${ran.where((r) => r.startsWith(k)).length}'), stop: stop));
      }
      turns.raise('late', 1);
      turns.raise('c', 2);
      turns.raise('nobody', 0);
      gate.complete();
      await Future.wait(jobs);
      expect(ran, ['c0', 'a0', 'late0', 'b0', 'late1']);
    });

    late List<String> order;
    late Map<String, Completer<void>> gates;
    final stop = Stop();
    setUp(() => (order, gates) = ([], {}));
    Future<void> job(Turns t, String name, int level, {Stop? own}) => t.run(name, level, () {
          order.add(name);
          return (gates[name] = Completer<void>()).future;
        }, stop: own ?? stop);

    test('the most wanted waiting job starts next, and one raised goes before the others', () async {
      final t = Turns(1);
      final jobs = [job(t, 'first', 3), job(t, 'late', 3), job(t, 'later', 3), job(t, 'some', 2), job(t, 'wanted', 0)];
      await pumpEventQueue();
      expect(order, ['first']);
      t.raise('later', 1);
      t.raise('wanted', 2);
      for (final next in ['wanted', 'later', 'some', 'late']) {
        gates[order.last]!.complete();
        await pumpEventQueue();
        expect(order.last, next);
      }
      gates['late']!.complete();
      await Future.wait(jobs);
    });

    test('a slow job gives its place to the next, as many as may, and takes none back when it ends', () async {
      final t = Turns(2, patience: const Duration(milliseconds: 20), spare: 1);
      final jobs = [for (final n in ['a', 'b', 'c', 'd', 'e']) job(t, n, 0)];
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(order, ['a', 'b', 'c'], reason: 'only one may go on without a place');
      gates['a']!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(order, ['a', 'b', 'c', 'd'], reason: "a's end lets b, slow too, give up its place");
      gates['b']!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(order, ['a', 'b', 'c', 'd', 'e']);
      for (final n in ['c', 'd', 'e']) {
        gates[n]!.complete();
      }
      await Future.wait(jobs);
      final more = [for (final n in ['x', 'y', 'z']) job(t, n, 0)];
      await pumpEventQueue();
      expect(order.sublist(5), ['x', 'y'], reason: 'the limit holds again');
      for (final n in ['x', 'y', 'z']) {
        gates[n]?.complete();
        await pumpEventQueue();
      }
      await Future.wait(more);
    });

    test('a lower limit holds new jobs back but for the most wanted, and a higher one starts them', () async {
      final t = Turns(3);
      final jobs = [for (final n in ['a', 'b', 'c']) job(t, n, 2)];
      t.setLimit(1, urgent: 4);
      jobs.addAll([job(t, 'other', 2), job(t, 'title', 0)]);
      await pumpEventQueue();
      expect(order, ['a', 'b', 'c', 'title']);
      t.setLimit(5);
      await pumpEventQueue();
      expect(order.last, 'other');
      for (final g in gates.values) {
        g.complete();
      }
      await Future.wait(jobs);
    });

    test('one stopped as its turn comes never runs either, and its place is free again', () async {
      final t = Turns(1), own = Stop();
      final gone = expectLater(job(t, 'gone', 0, own: own), throwsA(isA<Stopped>()));
      own.stop();
      await gone;
      final next = job(t, 'next', 0);
      await pumpEventQueue();
      expect(order, ['next']);
      gates['next']!.complete();
      await next;
    });

    test('one stopped while it waits never runs, and the next goes on', () async {
      final t = Turns(1), own = Stop();
      final first = job(t, 'first', 0), gone = expectLater(job(t, 'gone', 0, own: own), throwsA(isA<Stopped>())), last = job(t, 'last', 0);
      await pumpEventQueue();
      own.stop();
      await gone;
      gates['first']!.complete();
      await pumpEventQueue();
      expect(order, ['first', 'last']);
      gates['last']!.complete();
      await Future.wait([first, last]);
    });
  });

  group('Shared', () {
    test('callers asking while a load is on its way get the one answer', () async {
      final shared = Shared<String, int>(keep: Duration.zero), gate = Completer<void>();
      var loads = 0;
      Future<int> load() async {
        loads++;
        await gate.future;
        return 42;
      }

      final a = shared.get('k', load), b = shared.get('k', load);
      gate.complete();
      expect(await Future.wait([a, b]), [42, 42]);
      expect(loads, 1);
      expect(shared.known('k'), isNull, reason: 'kept for no time');
    });

    test('answers are kept for as long as asked, failures not at all', () async {
      var now = DateTime(2026, 12, 16, 12);
      final shared = Shared<String, int>(keep: const Duration(minutes: 10), now: () => now);
      var loads = 0;
      expect(await shared.get('k', () async => ++loads), 1);
      now = now.add(const Duration(minutes: 9));
      expect(await shared.get('k', () async => ++loads), 1);
      expect(await shared.get('k', () async => ++loads, fresh: true), 2);
      now = now.add(const Duration(minutes: 11));
      expect(shared.known('k'), isNull);
      await expectLater(shared.get('bad', () async => throw StateError('x')), throwsStateError);
      expect(await shared.get('bad', () async => 5), 5);
    });

    test('a load that fails at once is tried again next time', () async {
      final shared = Shared<String, int>();
      await expectLater(shared.get('k', () => throw StateError('x')), throwsStateError);
      expect(await shared.get('k', () async => 3), 3);
    });
  });

  group('with an app', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('hon-work');
      app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
    });
    tearDown(() => dir.delete(recursive: true));

    test('a series page asked for twice is given up only once both who asked have stopped', () async {
      final src = PartsSource(), g = Gallery(source: 'p', id: 's', title: 'S', kind: 'series');
      final page = Stop(), read = Stop();
      final a = app.series.get(src, g, stop: page), b = app.series.get(src, g, stop: read);
      page.stop();
      expect(src.given!.stopped, isFalse, reason: 'Read still wants it');
      read.stop();
      expect(src.given!.stopped, isTrue);
      src.first.complete();
      src.rest.complete();
      await Future.wait([a, b]);

      final kept = PartsSource();
      final c = app.series.get(kept, g, stop: Stop()..stop()), d = app.series.get(kept, g);
      expect(kept.given!.stopped, isFalse, reason: 'a caller without a stop always wants it');
      kept.first.complete();
      kept.rest.complete();
      await Future.wait([c, d]);
    });

    test('a series page asked for twice while it loads is fetched once, its first part reaching both', () async {
      final src = PartsSource(), g = Gallery(source: 'p', id: 's', title: 'S', kind: 'series');
      final parts = <String>[];
      final a = app.series.get(src, g, onPart: (first) => parts.add('a ${first.chapters.length}'));
      final b = app.series.get(src, g, onPart: (first) => parts.add('b ${first.chapters.length}'));
      src.first.complete();
      await pumpEventQueue();
      expect(parts, ['a 1', 'b 1']);
      src.rest.complete();
      final pages = await Future.wait([a, b]);
      expect(src.loads, 1);
      expect(pages[0].chapters.length, 2);
      expect(app.series.known(g.seriesKey)?.chapters.length, 2, reason: 'what comes next in the reader');
    });

    test('a series page seen recently is given again without a request when the caller allows it', () async {
      final src = PartsSource(), g = Gallery(source: 'p', id: 's', title: 'S', kind: 'series');
      final first = app.series.get(src, g);
      src.first.complete();
      src.rest.complete();
      await first;
      expect((await app.series.get(src, g, within: const Duration(minutes: 10))).chapters.length, 2);
      expect(src.loads, 1, reason: 'seen a moment ago');
      final again = app.series.get(src, g);
      expect(src.loads, 2, reason: 'a caller that names no window always asks the site');
      await again;
    });
  });

  group('Batch', () {
    test('changes within the window are worked out once, after it', () async {
      var runs = 0;
      final b = Batch(const Duration(milliseconds: 40), () => runs++);
      b.mark();
      b.mark();
      expect(runs, 0);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(runs, 1);
      b.mark();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(runs, 2);
    });

    test('a change made while working runs it again once done, not inside itself', () {
      final calls = <String>[];
      late final Batch b;
      var first = true;
      b = Batch(Duration.zero, () {
        calls.add('start');
        if (first) {
          first = false;
          b.mark();
        }
        calls.add('end');
      });
      b.mark();
      expect(calls, ['start', 'end', 'start', 'end']);
    });

    test('closed, nothing more is worked out', () async {
      var runs = 0;
      final b = Batch(const Duration(milliseconds: 20), () => runs++);
      b.mark();
      b.close();
      b.mark();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(runs, 0);
    });
  });
}
