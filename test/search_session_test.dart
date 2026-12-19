import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart' hide Retry;
import 'package:hon/core/app.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/core/compare_session.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/search_session.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/work.dart';
import 'package:hon/sources/source.dart';

import 'best_versions_test.dart' show SeriesSource, series, upTo;
import 'browse_test.dart' show FeedSource, HeldSource;
import 'library_scan_test.dart' show saveSeries;
import 'library_screen_test.dart' as l;
import 'work_test.dart' show GatedSource;

/// Answers with [items] once the test completes its gate.
class ListSource extends FeedSource {
  ListSource(String id, this.items) : super(id, id);
  final List<Gallery> items;
  final gate = Completer<void>();
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async {
    await gate.future;
    return ResultPage(items);
  }
}

Gallery g(String source, String id, String title) => Gallery(source: source, id: id, title: title, pages: 3);

void main() {
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp();
    app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
  });
  tearDown(() => dir.delete(recursive: true));

  SearchSession session(List<Source> sources, {Duration batch = Duration.zero}) =>
      SearchSession(sources, SearchQuery(text: 'x'), settings: app.settings, library: app.library, batch: batch);

  /// How often each part of [s] is told.
  Map<Object, int> count(SearchSession s, Iterable<Object> parts) {
    final told = <Object, int>{};
    for (final p in parts) {
      s.part(p).addListener(() => told[p] = (told[p] ?? 0) + 1);
    }
    return told;
  }

  test('each source shows its own answer, an error, or nothing while it searches; done once all have answered', () async {
    final a = ListSource('a', [g('a', '1', 'Alpha'), g('a', '2', 'Beta')]), b = ListSource('b', []);
    final c = GatedSource('c', []);
    final s = session([a, b, c])..start();
    await pumpEventQueue();
    expect(s.answer('a'), isNull);
    b.gate.complete();
    await pumpEventQueue();
    expect(s.answer('b')?.items, isEmpty);
    expect(s.done, isFalse);
    a.gate.complete();
    c.gates.single.completeError(SourceException('down', source: 'c'));
    await pumpEventQueue();
    expect([for (final x in s.answer('a')!.shown) x.title], ['Alpha', 'Beta']);
    expect(s.answer('c')?.error, isA<SourceException>());
    expect(s.done, isTrue);
    s.dispose();
  });

  test('answers within the batch window are told once per part they changed; a later answer is told again', () async {
    final a = ListSource('a', [g('a', '1', 'Alpha')]), b = ListSource('b', [g('b', '1', 'Beta')]), c = ListSource('c', [g('c', '1', 'Gamma')]);
    final s = session([a, b, c], batch: const Duration(milliseconds: 100))..start();
    final told = count(s, [SearchSession.sourcePart('a'), SearchSession.sourcePart('b'), SearchSession.sourcePart('c'), SearchSession.donePart]);
    await pumpEventQueue();
    a.gate.complete();
    await pumpEventQueue();
    b.gate.complete();
    await pumpEventQueue();
    expect(told, isEmpty, reason: 'nothing before the window ends');
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(told, {SearchSession.sourcePart('a'): 1, SearchSession.sourcePart('b'): 1});
    c.gate.complete();
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(told, {SearchSession.sourcePart('a'): 1, SearchSession.sourcePart('b'): 1, SearchSession.sourcePart('c'): 1, SearchSession.donePart: 1});
    s.dispose();
  });

  test('a new filter hides results as soon as it is set, and only the sources whose rows changed are told', () async {
    final a = ListSource('a', [g('a', '1', 'Alpha'), g('a', '2', 'Beta')]), b = ListSource('b', [g('b', '1', 'Gamma')]);
    final s = session([a, b])..start();
    a.gate.complete();
    b.gate.complete();
    await pumpEventQueue();
    final told = count(s, [SearchSession.sourcePart('a'), SearchSession.sourcePart('b')]);
    app.settings.rules = [BlRule(field: BlField.title, match: BlMatch.contains, pattern: 'beta')];
    expect([for (final x in s.answer('a')!.shown) x.title], ['Alpha']);
    expect(s.answer('a')!.items.length, 2, reason: 'what the site answered stays');
    expect(told, {SearchSession.sourcePart('a'): 1});
    app.settings.rules = [];
    expect(s.answer('a')!.shown.length, 2);
    s.dispose();
  });

  test('with saved titles hidden, a title saved during the search leaves its row', () async {
    final saved = l.series('s1', 'Saved one');
    final a = ListSource('plain', [saved, g('plain', 'other', 'Other')]);
    final s = session([a])..start();
    a.gate.complete();
    await pumpEventQueue();
    app.settings.set('grid.hideSaved', true);
    expect(s.answer('plain')!.shown.length, 2);
    await saveSeries('${dir.path}/lib', saved);
    await app.library.scan();
    expect([for (final x in s.answer('plain')!.shown) x.title], ['Other']);
    s.dispose();
  });

  test('searching every source again after an error waits its turn like the others', () async {
    final held = <Completer<void>>[];
    GatedSource.running = 0;
    GatedSource.most = 0;
    final sources = [for (var i = 0; i < 4; i++) GatedSource('s$i', held)];
    app.settings.set('search.parallel', 2.0);
    final s = session(sources)..start();
    final told = count(s, [for (final x in sources) SearchSession.sourcePart(x.id)]);
    await pumpEventQueue();
    expect(held.length, 2);
    held[0].completeError(SourceException('down', source: 's0'));
    await pumpEventQueue();
    expect(s.answer('s0')?.error, isNotNull);
    s.retry(sources[0]);
    expect(s.answer('s0'), isNull, reason: 'searching again');
    await pumpEventQueue();
    expect(GatedSource.running, 2, reason: 's1 and s2; s0 waits');
    while (held.any((c) => !c.isCompleted)) {
      for (final c in [...held.where((c) => !c.isCompleted)]) {
        c.complete();
      }
      await pumpEventQueue();
    }
    expect(GatedSource.most, 2);
    expect([for (final x in sources) s.answer(x.id)?.items.length], [1, 1, 1, 1]);
    expect(told.values.fold(0, (a, b) => a + b), 6, reason: 'the error, the retry, then each answer');
    s.dispose();
  });

  test("Best versions: the title's row compares the sources that have it, and an answer that changes no row tells no row", () async {
    app.settings.set('versions.quality', false);
    app.settings.set('versions.byLanguage', false);
    final a = SeriesSource('a', 'A', [series('a', 'Solo Leveling', numbers: upTo(10))]);
    final b = SeriesSource('b', 'B', [series('b', 'Solo Leveling', numbers: upTo(12))]);
    final c = ListSource('c', [g('c', '1', 'Something else')]);
    app.sources
      ..clear()
      ..addAll({'a': a, 'b': b, 'c': c});
    final s = SearchSession([a, b, c], SearchQuery(text: 'Solo Leveling'), settings: app.settings, library: app.library, copies: app.copies, batch: Duration.zero, away: false)
      ..start();
    await pumpEventQueue();
    expect(s.bestRows.length, 1);
    final row = s.row(s.bestRows.single)!;
    expect(row.copies.map((x) => x.source), ['a', 'b']);
    expect(row.compared!.ranked.map((x) => (x.$1.source, x.$2.chapters)), [('b', 12), ('a', 10)]);
    expect(s.status, BestStatus.comparing, reason: 'C is still searching');
    final told = count(s, [SearchSession.bestPart, SearchSession.rowPart(row.key), SearchSession.statusPart]);
    c.gate.complete();
    await pumpEventQueue();
    expect(told, {SearchSession.statusPart: 1}, reason: "C's answer only ends the waiting");
    expect(s.status, isNull);
    s.toggle(row.key);
    expect(s.row(row.key)!.open, isTrue);
    expect(told, {SearchSession.statusPart: 1, SearchSession.rowPart(row.key): 1});
    s.dispose();
  });

  test('a session closed with sources still waiting asks none of them and tells nothing more', () async {
    final held = <Completer<void>>[];
    final sources = [for (var i = 0; i < 4; i++) HeldSource('s$i', held)];
    app.settings.set('search.parallel', 2.0);
    final s = session(sources, batch: const Duration(milliseconds: 100))..start();
    await pumpEventQueue();
    held[0].complete();
    await pumpEventQueue();
    final told = count(s, [for (final x in sources) SearchSession.sourcePart(x.id), SearchSession.donePart]);
    s.dispose();
    held[1].complete();
    app.settings.rules = [BlRule(field: BlField.title, match: BlMatch.contains, pattern: 'held')];
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(held.length, 3, reason: 's2 took s0\'s turn before the close; s3 never asked');
    expect(s.answer('s1'), isNull, reason: 'answers after the stop dropped');
    expect(told, isEmpty, reason: 'the pending batch is dropped too');
  });

  test('Compare sources closed while a source searches asks no other and tells nothing more', () async {
    app.settings.set('versions.quality', false);
    app.settings.set('search.parallel', 1.0);
    final held = <Completer<void>>[];
    final mine = SeriesSource('a', 'A', [series('a', 'Solo Leveling', numbers: upTo(10))]);
    app.sources
      ..clear()
      ..addAll({'a': mine, 'b': HeldSource('b', held), 'c': HeldSource('c', held)});
    final s = CompareSession(series('a', 'Solo Leveling'), copies: app.copies, batch: Duration.zero, away: false);
    var told = 0;
    s.addListener(() => told++);
    unawaited(s.start());
    await pumpEventQueue();
    expect(s.started, isTrue);
    expect(held.length, 1, reason: 'one source at a time');
    told = 0;
    s.dispose();
    held.single.complete();
    await pumpEventQueue();
    expect(held.length, 1, reason: 'the other source is never asked');
    expect(told, 0);
  });
}
