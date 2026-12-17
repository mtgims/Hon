import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart' hide Retry;
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/search.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/work.dart';
import 'package:hon/sources/source.dart';

import 'browse_test.dart' show FeedSource, HeldSource;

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
  group('Stop', () {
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

    test('searching every source again after an error waits its turn like the others', () async {
      final held = <Completer<void>>[];
      GatedSource.running = 0;
      GatedSource.most = 0;
      final sources = [for (var i = 0; i < 4; i++) GatedSource('s$i', held)];
      var answers = 0;
      final search = SourceSearch(sources, SearchQuery(text: 'x'), parallel: 2, changed: () => answers++)..start();
      await pumpEventQueue();
      expect(held.length, 2);
      held[0].completeError(SourceException('down', source: 's0'));
      await pumpEventQueue();
      expect(search.results['s0']?.error, isNotNull);
      search.retry(sources[0]);
      await pumpEventQueue();
      expect(GatedSource.running, 2, reason: 's1 and s2; s0 waits');
      while (held.any((c) => !c.isCompleted)) {
        for (final c in [...held.where((c) => !c.isCompleted)]) {
          c.complete();
        }
        await pumpEventQueue();
      }
      expect(GatedSource.most, 2);
      expect([for (final s in sources) search.results[s.id]?.items.length], [1, 1, 1, 1]);
      expect(answers, 5);
    });

    test('a search stopped with sources still waiting asks none of them', () async {
      final held = <Completer<void>>[];
      final sources = [for (var i = 0; i < 4; i++) HeldSource('s$i', held)];
      final search = SourceSearch(sources, SearchQuery(text: 'x'), parallel: 2, changed: () {})..start();
      await pumpEventQueue();
      search.stop();
      for (final c in [...held]) {
        c.complete();
      }
      await pumpEventQueue();
      expect(held.length, 2, reason: 's2 and s3 never asked');
      expect(search.results.values.whereType<Object>(), isEmpty, reason: 'answers after the stop dropped');
    });
  });
}
