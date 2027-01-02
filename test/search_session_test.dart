import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart' hide Retry;
import 'package:hon/core/app.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/core/compare_session.dart';
import 'package:hon/core/copies.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/search_session.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/versions.dart';
import 'package:hon/core/work.dart';
import 'package:hon/sources/source.dart';

import 'best_versions_test.dart' show SeriesSource, SiteLike, SlowSource, series, upTo;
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

/// Answers once [answer] opens, with series pages once [page] opens; counts the series and
/// sample pages asked for.
class HeldPages extends SeriesSource {
  HeldPages(super.id, super.name, super.full, {bool answered = false, bool paged = false}) {
    if (answered) answer.complete();
    if (paged) page.complete();
  }
  final answer = Completer<void>(), page = Completer<void>();
  final samples = <String>[];
  var searches = 0;

  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async {
    searches++;
    await answer.future;
    return super.search(q, cursor: cursor, stop: stop);
  }

  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    details.add(g.id);
    await page.future;
    return full.firstWhere((f) => f.id == g.id);
  }

  @override
  Future<Gallery> chapter(Gallery series, String chapterId) async {
    samples.add(chapterId);
    return Gallery(source: id, id: '${series.id}/$chapterId', title: series.title);
  }
}

/// Its sample pages load once [sample] opens.
class SamplesHeld extends HeldPages {
  SamplesHeld(String id, List<Gallery> full) : super(id, id, full, answered: true, paged: true);
  final sample = Completer<void>();
  @override
  Future<Gallery> chapter(Gallery series, String chapterId) async {
    samples.add(chapterId);
    await sample.future;
    return Gallery(source: id, id: '${series.id}/$chapterId', title: series.title);
  }
}

/// Waits on its site's browser check, as an extension does, until the test passes it.
class AtCheck extends FeedSource {
  AtCheck(String id) : super(id, id);
  final passed = Completer<void>();
  final _told = <void Function()>[];
  @override
  void Function() onCheck(void Function() f) {
    _told.add(f);
    return () => _told.remove(f);
  }

  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async {
    await null;
    for (final f in [..._told]) {
      f();
    }
    await passed.future;
    return ResultPage([g(id, '1', '$id found')]);
  }
}

/// Fails or answers, as the test says, and notes when it was asked.
class Failing extends FeedSource {
  Failing(String id, this.order, {this.fails = false}) : super(id, id);
  final List<String> order;
  bool fails;
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async {
    order.add(id);
    if (fails) throw SourceException('$id did not answer', source: id);
    return ResultPage([]);
  }
}

/// Counts reads of its title: filtering and matching a result read it.
class Counted extends Gallery {
  Counted(String source, String id, String title) : super(source: source, id: id, title: title, pages: 3);
  static var reads = 0;
  @override
  String get title {
    reads++;
    return super.title;
  }
}

/// Notes each series page asked for in [opened], and answers once [gate] opens.
class PagesNoted extends SiteLike {
  PagesNoted(String id, List<Gallery> pages, this.opened, {super.loose}) : super(id, id, pages);
  final List<String> opened;
  final gate = Completer<void>();
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    opened.add('$id/${g.id}');
    await gate.future;
    return super.detail(g, stop: stop);
  }
}

/// Counts reads of its chapters.
class CountedChapters extends Gallery {
  CountedChapters(String source, String title, this._all) : super(source: source, id: source, title: title, kind: 'series');
  final List<Chapter> _all;
  static var reads = 0;
  @override
  List<Chapter> get chapters {
    reads++;
    return _all;
  }
}

/// Counts reads of a copy's names: matching it against the title's names reads them.
class CountedFacts extends CopyFacts {
  CountedFacts(super.g);
  static var reads = 0;
  @override
  Map<String, bool> get names {
    reads++;
    return super.names;
  }
}

/// Finds nothing by the words typed, and never answers a search by another name.
class _StuckByName extends FeedSource {
  _StuckByName(String id) : super(id, id);
  final byName = <String>[];
  var _first = true;
  @override
  List<String> get languages => ['es'];
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async {
    if (_first) {
      _first = false;
      return ResultPage([]);
    }
    byName.add(q.text);
    await Completer<void>().future;
    return ResultPage([]);
  }
}

/// Facts no isolate can be sent, as when the grouping isolate fails.
class Unsendable extends CopyFacts {
  Unsendable(super.g);
  final port = ReceivePort();
}

List<List<String>> sourcesOf(List<VersionGroup> groups) => [for (final gr in groups) [for (final c in gr.copies) c.source]];

void main() {
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp();
    app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
  });
  tearDown(() => dir.delete(recursive: true));

  SearchSession session(List<Source> sources, {Duration batch = Duration.zero, int? atOnce}) =>
      SearchSession(sources, SearchQuery(text: 'x'), settings: app.settings, library: app.library, batch: batch, atOnce: atOnce);

  test("a source waiting on its site's browser check leaves its turn to the next, and its answer still comes", () async {
    final a = AtCheck('a'), b = ListSource('b', [g('b', '1', 'x')]);
    b.gate.complete();
    final s = session([a, b], atOnce: 1)..start();
    addTearDown(s.dispose);
    await pumpEventQueue();
    expect(s.answer('b')?.items, hasLength(1));
    expect(s.answer('a'), isNull);
    expect(s.done, isFalse);
    a.passed.complete();
    await pumpEventQueue();
    expect(s.answer('a')?.items.single.title, 'a found');
    expect(s.done, isTrue);
  });

  test('sources whose last search failed are asked last, until one works', () async {
    final asked = <String>[], a = Failing('a', asked, fails: true), b = Failing('b', asked), c = Failing('c', asked);
    Future<List<String>> search() async {
      asked.clear();
      final s = SearchSession([a, b, c], SearchQuery(text: 'x'), settings: app.settings, library: app.library, copies: app.copies, batch: Duration.zero, away: false)..start();
      await pumpEventQueue();
      expect(s.done, isTrue);
      s.dispose();
      return [...asked];
    }

    expect(await search(), ['a', 'b', 'c']);
    a.fails = false;
    expect(await search(), ['b', 'c', 'a']);
    expect(await search(), ['a', 'b', 'c']);
  });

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
    final s = session(sources, atOnce: 2)..start();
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
    s.show(row.key, RowOpen.all);
    expect(s.row(row.key)!.open, RowOpen.all);
    expect(told, {SearchSession.statusPart: 1, SearchSession.rowPart(row.key): 1});
    s.dispose();
  });

  test('a session closed with sources still waiting asks none of them and tells nothing more', () async {
    final held = <Completer<void>>[];
    final sources = [for (var i = 0; i < 4; i++) HeldSource('s$i', held)];
    final s = session(sources, batch: const Duration(milliseconds: 100), atOnce: 2)..start();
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
    app.copies.atOnce = 1;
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

  SearchSession best(List<Source> sources, String text) => SearchSession(sources, SearchQuery(text: text),
      settings: app.settings, library: app.library, copies: app.copies, batch: Duration.zero, away: false);

  List<(String, int)> ranked(SearchSession s, String key) => [for (final (c, st) in s.row(key)!.compared!.ranked) (c.source, st.chapters)];

  test('answers in any order give the rows and rankings of the copies in so far', () async {
    app.settings.set('versions.quality', false);
    app.settings.set('versions.byLanguage', false);
    final a = HeldPages('a', 'A', [series('a', 'Solo Leveling', numbers: upTo(10))], paged: true);
    final b = HeldPages('b', 'B', [series('b', 'Solo Leveling', numbers: upTo(12)), series('b', 'Tower of God', numbers: upTo(5))], paged: true);
    final c = HeldPages('c', 'C', [series('c', 'Solo Leveling', numbers: upTo(8))], paged: true);
    app.sources
      ..clear()
      ..addAll({'a': a, 'b': b, 'c': c});
    final s = best([a, b, c], 'Solo Leveling')..start();
    a.answer.complete();
    await pumpEventQueue();
    expect([for (final x in s.answer('a')!.shown) x.title], ['Solo Leveling']);
    expect(s.bestRows, isEmpty, reason: 'one copy is no comparison');
    c.answer.complete();
    await pumpEventQueue();
    expect(s.bestRows.length, 1);
    expect(s.row(s.bestRows.single)!.copies.map((x) => x.source), ['a', 'c']);
    expect(ranked(s, s.bestRows.single), [('a', 10), ('c', 8)]);
    expect(s.status, BestStatus.comparing, reason: 'B is still searching');
    b.answer.complete();
    await pumpEventQueue();
    expect([for (final x in s.answer('b')!.shown) x.title], ['Solo Leveling', 'Tower of God']);
    expect(s.bestRows.length, 1, reason: 'Tower of God is on one source only');
    expect(s.row(s.bestRows.single)!.copies.map((x) => x.source), ['a', 'b', 'c']);
    expect(ranked(s, s.bestRows.single), [('b', 12), ('a', 10), ('c', 8)]);
    expect(s.status, isNull);
    s.dispose();
  });

  test('titles are listed once with all their copies, the closest to the words first', () async {
    app.settings.set('versions.quality', false);
    app.settings.set('versions.byLanguage', false);
    final a = HeldPages('a', 'A', [series('a', 'Tower of God'), series('a', 'Solo Leveling')], answered: true, paged: true);
    final b = HeldPages('b', 'B', [series('b', 'Solo Leveling')], paged: true);
    app.sources
      ..clear()
      ..addAll({'a': a, 'b': b});
    final s = best([a, b], 'solo leveling')..start()..listTitles();
    await pumpEventQueue();
    List<(String, String)> listed() => [for (final t in s.titles) (t.head.title, ([for (final c in t.copies) c.source]..sort()).join())];
    expect(listed(), [('Solo Leveling', 'a'), ('Tower of God', 'a')]);
    expect((s.answered, s.failed.length), (1, 0));
    final shown = s.titles.first.head;
    b.answer.complete();
    await pumpEventQueue();
    expect(listed(), [('Solo Leveling', 'ab'), ('Tower of God', 'a')]);
    expect(s.titleWith(shown)?.key, s.titles.first.key, reason: 'still found by the copy shown before');
    s.dispose();
  });

  test('the title searched for comes first, though another is on more sources', () async {
    app.settings.set('versions.quality', false);
    final all = [
      for (final id in ['a', 'b', 'c'])
        HeldPages(id, id, [series(id, 'Vinland Saga'), if (id != 'c') series(id, 'Latna Saga')], answered: true, paged: true),
    ];
    app.sources
      ..clear()
      ..addAll({for (final s in all) s.id: s});
    final s = best(all, 'latina saga')..start();
    await pumpEventQueue();
    expect([for (final k in s.bestRows) s.row(k)!.head.title], ['Latna Saga', 'Vinland Saga']);
    s.dispose();
  });

  test('a title listed again further down a source\'s results joins its row once its page is in', () async {
    app.settings.set('versions.quality', false);
    app.copies.depth = 1;
    Gallery latna(String source, String id, String title, String alt) =>
        Gallery(source: source, id: id, title: title, titleAlt: alt, kind: 'series', tags: [Tag.parse('author:SoonQ')],
            chapters: [for (final n in upTo(20)) Chapter(id: '$n', title: '', number: n)]);
    final all = [
      HeldPages('a', 'a', [latna('a', '1', 'Latna Saga', 'Sword King'), latna('a', '2', 'Sword King', 'Latna Saga')], answered: true, paged: true),
      HeldPages('b', 'b', [latna('b', '1', 'Latna Saga', '')], answered: true, paged: true),
      HeldPages('c', 'c', [latna('c', '1', 'Sword King', '')], answered: true, paged: true),
    ];
    app.sources
      ..clear()
      ..addAll({for (final s in all) s.id: s});
    final s = best(all, 'latna saga')..start();
    await pumpEventQueue();
    expect([for (final k in s.bestRows) s.row(k)!.copies.map((x) => x.source).toList()], [['a', 'b', 'c']]);
    s.dispose();
  });

  test('a later answer reads nothing of the results that came before it', () async {
    app.settings.rules = [BlRule(field: BlField.title, match: BlMatch.contains, pattern: 'hidden')];
    final early = ListSource('a', [for (var i = 0; i < 3; i++) Counted('a', '$i', 'Early title $i')]);
    final later = [ListSource('b', [g('b', '1', 'Later one')]), ListSource('c', [g('c', '1', 'Later two')])];
    app.sources
      ..clear()
      ..addAll({for (final x in [early, ...later]) x.id: x});
    final s = best([early, ...later], 'Early title')..start();
    early.gate.complete();
    await pumpEventQueue();
    expect(s.answer('a')!.shown.length, 3);
    Counted.reads = 0;
    for (final l in later) {
      l.gate.complete();
      await pumpEventQueue();
    }
    expect(s.answer('c')!.shown.length, 1);
    expect(Counted.reads, 0, reason: 'filtered and matched once, when they came in');
    s.dispose();
  });

  test('a name learned later finds the results that carry it without checking the others again', () async {
    app.sources.clear();
    final seed = series('a', 'Solo Leveling'), korean = series('c', 'Only I Level Up');
    final bridge = series('b', 'Solo Leveling')..names = const [AltName('Only I Level Up', 'en')];
    final others = [for (var i = 0; i < 20; i++) series('d', 'Other title $i')];
    app.sources['a'] = SiteLike('a', 'A', [seed]);
    app.sources['b'] = SiteLike('b', 'B', [bridge]);
    final c = app.sources['c'] = SiteLike('c', 'C', [korean]);
    app.sources['d'] = SiteLike('d', 'D', others);
    final loader = CopyLoader(app.copies);
    addTearDown(loader.dispose);
    loader.fetched[seed.key] = seed;
    final other = NameSearch.search(app.copies, loader, 'Solo Leveling', changed: () {});
    addTearDown(other.stop);
    other.update({'a': [(seed, CopyFacts(seed))]});
    other.update({'d': [for (final x in others) (x, CountedFacts(x))]});
    other.update({'c': [(korean, CopyFacts(korean))]});
    CountedFacts.reads = 0;
    other.update({'b': [(bridge, CopyFacts(bridge))]});
    await pumpEventQueue();
    expect(CountedFacts.reads, 0, reason: "D's results carry none of the names learned");
    expect(c.searched, isEmpty, reason: 'it has the title, under the name B brought in');
  });

  test('answers that come together are learned from before any source is asked by name', () async {
    app.sources.clear();
    final seed = series('a', 'Solo Leveling')..names = const [AltName('Na Honjaman Level Up', 'ko-ro')];
    final other = series('c', 'Only I Level Up');
    final bridge = series('b', 'Solo Leveling')..names = const [AltName('Only I Level Up', 'en')];
    app.sources['a'] = SiteLike('a', 'A', [seed]);
    app.sources['b'] = SiteLike('b', 'B', [bridge]);
    final c = app.sources['c'] = SiteLike('c', 'C', [other]);
    final loader = CopyLoader(app.copies);
    addTearDown(loader.dispose);
    loader.fetched[seed.key] = seed;
    final names = NameSearch.search(app.copies, loader, 'Solo Leveling', changed: () {});
    addTearDown(names.stop);
    names.update({for (final x in [seed, other, bridge]) x.source: [(x, CopyFacts(x))]});
    await pumpEventQueue();
    expect(c.searched, isEmpty, reason: 'B, in the same update, names it as C does');
  });

  test("a copy's pages coming in don't have its chapters counted again", () async {
    final copy = CountedChapters('a', 'Solo Leveling', [for (var i = 1; i <= 120; i++) Chapter(id: '$i', title: 'Chapter $i', number: i.toDouble())]);
    app.sources['a'] = SiteLike('a', 'A', [copy]);
    final loader = CopyLoader(app.copies);
    addTearDown(loader.dispose);
    loader.fetched[copy.key] = copy;
    loader.probed[copy.key] = (px: 0, broken: false, slow: false);
    expect(loader.copy(copy)!.$2!.chapters, 120);
    CountedChapters.reads = 0;
    loader.probed[copy.key] = (px: 1080, broken: false, slow: true);
    final now = loader.copy(copy)!.$2!;
    expect((now.chapters, now.px, now.slow), (120, 1080, true));
    expect(CountedChapters.reads, 0);
  });

  test('a source whose copies change, or go, is grouped anew with the others as they were', () async {
    final grouping = VersionGrouping(changed: () {});
    addTearDown(grouping.dispose);
    List<(Gallery, CopyFacts)> of(String id, List<String> titles) =>
        [for (final (i, t) in titles.indexed) if (Gallery(source: id, id: '$i', title: t, kind: 'series') case final x) (x, CopyFacts(x))];
    Future<List<List<String>>> grouped(List<List<(Gallery, CopyFacts)>> l) async {
      grouping.update(l, const {});
      while (grouping.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      return sourcesOf(grouping.groups);
    }

    final a = of('a', ['Solo Leveling', 'Tower of God']), b = of('b', ['Solo Leveling']), c = of('c', ['Tower of God']);
    expect(await grouped([a, b, c]), [['a', 'b'], ['a', 'c']]);
    expect(await grouped([a, of('b', ['Tower of God']), c]), [['a', 'b', 'c']]);
    expect(await grouped([a, const [], c]), [['a', 'c']]);
    expect(await grouped([a, b]), [['a', 'b']]);
    expect(await grouped([a, b, c]), [['a', 'b'], ['a', 'c']]);
  });

  group('the likely copies first:', () {
    final opened = <String>[];
    setUp(opened.clear);
    SearchSession among(List<Source> sources, String text) {
      app.sources
        ..clear()
        ..addAll({for (final x in sources) x.id: x});
      return best(sources, text)..start();
    }

    test("the title's page goes before others that waited longer, and all are opened in the end", () async {
      app.settings.set('versions.quality', false);
      final many = [
        for (var i = 0; i < 40; i++) PagesNoted('m$i', [series('m$i', 'Other $i', numbers: upTo(3))], opened, loose: true),
      ];
      final late = PagesNoted('z', [series('z', 'Solo Leveling', numbers: upTo(3))], opened);
      final s = among([...many, late], 'Solo Leveling');
      await pumpEventQueue();
      expect(opened.length, lessThan(40), reason: 'not all at once');
      many.first.gate.complete();
      await pumpEventQueue();
      expect(opened.last, 'z/solo-leveling');
      for (final m in many.skip(1)) {
        m.gate.complete();
      }
      late.gate.complete();
      await pumpEventQueue(times: 200);
      expect(opened.toSet(), hasLength(41));
      s.dispose();
    });

    test('a name learned from one copy moves up the page of another that carries it', () async {
      app.settings.set('versions.quality', false);
      final many = [
        for (var i = 0; i < 60; i++) PagesNoted('m$i', [series('m$i', 'Other $i', numbers: upTo(3))], opened, loose: true),
      ];
      final spanish = PagesNoted('s', [series('s', 'Solo Yo Subo de Nivel', numbers: upTo(3))], opened, loose: true);
      final bridge = PagesNoted('b', [series('b', 'Solo Leveling', numbers: upTo(3))..names = const [AltName('Solo Yo Subo de Nivel', 'es')]], opened);
      final s = among([bridge, ...many, spanish], 'Solo Leveling');
      await pumpEventQueue();
      expect(opened, isNot(contains('s/solo-yo-subo-de-nivel')));
      bridge.gate.complete();
      await pumpEventQueue();
      many.first.gate.complete();
      await pumpEventQueue();
      expect(opened.skip(opened.length - 2), contains('s/solo-yo-subo-de-nivel'));
      s.dispose();
    });

    test('fewer pages load while the results are scrolled, the others once they are still', () async {
      app.settings.set('versions.quality', false);
      final s = among([for (var i = 0; i < 60; i++) PagesNoted('m$i', [series('m$i', 'Other $i', numbers: upTo(3))], opened, loose: true)], 'Solo Leveling')
        ..scrolling(true);
      await pumpEventQueue();
      final during = opened.length;
      s.scrolling(false);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(opened, hasLength(during), reason: 'one swipe seldom comes alone');
      await Future<void>.delayed(const Duration(milliseconds: 900));
      expect(opened.length, greaterThan(during * 2));
      s.dispose();
    });

    test('while another page covers the results one source at a time is asked and few pages load, and the rest once they show', () async {
      app.settings.set('versions.quality', false);
      final sites = [for (var i = 0; i < 30; i++) HeldPages('m$i', 'M$i', [series('m$i', 'Solo Leveling', numbers: upTo(3))])];
      app.sources.addAll({for (final x in sites) x.id: x});
      final s = SearchSession(sites, SearchQuery(text: 'Solo Leveling'),
          settings: app.settings, library: app.library, copies: app.copies, atOnce: 10, batch: Duration.zero, away: false)
        ..start();
      await pumpEventQueue();
      int asked() => sites.where((x) => x.searches > 0).length;
      int pages() => sites.fold(0, (n, x) => n + x.details.length);
      expect(asked(), 10);

      s.covered(true);
      for (final x in sites.take(10)) {
        x.answer.complete();
      }
      await pumpEventQueue();
      expect(asked(), 11, reason: 'one at a time once those that ran are in');
      expect(pages(), 2);
      s
        ..scrolling(true)
        ..scrolling(false);
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      expect((asked(), pages()), (11, 2), reason: 'scrolling that ends under the other page changes nothing');

      s.covered(false);
      await pumpEventQueue();
      expect(asked(), 20);
      expect(pages(), 10);
      s.dispose();
    });

    testWidgets('the list is brought up to date less often while the results are scrolled', (t) async {
      app.settings.set('versions.quality', false);
      app.copies.compared = 20;
      Future<int> updates({required bool scrolled}) async {
        final sites = [for (var i = 0; i < 40; i++) HeldPages('s$i', 'S$i', [series('s$i', 'Solo Leveling ${i ~/ 2}', numbers: upTo(3))])];
        app.sources
          ..clear()
          ..addAll({for (final x in sites) x.id: x});
        final s = SearchSession(sites, SearchQuery(text: 'Solo Leveling'),
            settings: app.settings, library: app.library, copies: app.copies, batch: const Duration(milliseconds: 5), away: false)
          ..start();
        if (scrolled) s.scrolling(true);
        var n = 0;
        s.part(SearchSession.bestPart).addListener(() => n++);
        for (final x in sites) {
          x.answer.complete();
          await t.pump(const Duration(milliseconds: 40));
        }
        s.dispose();
        return n;
      }

      expect(await updates(scrolled: true), inInclusiveRange(1, 3));
      expect(await updates(scrolled: false), greaterThanOrEqualTo(5));
    });

    test('a copy whose page alone gives the name searched still gets its row', () async {
      app.settings.set('versions.quality', false);
      final known = PagesNoted('a', [series('a', 'Kumo Desu ga', numbers: upTo(5))], opened)..gate.complete();
      final hidden = PagesNoted('b', [series('b', 'Something Else', alt: 'Kumo Desu ga', numbers: upTo(9))], opened, loose: true)..gate.complete();
      final s = among([known, hidden], 'Kumo Desu ga');
      await pumpEventQueue(times: 100);
      expect([for (final k in s.bestRows) s.row(k)!.copies.map((x) => x.source).toList()], [['a', 'b']]);
      expect(s.row(s.bestRows.single)!.head.source, 'b');
      s.dispose();
    });

    test('only copies whose pages could decide are looked at', () async {
      final full = [for (final id in ['a', 'b']) SamplesHeld(id, [series(id, 'Solo Leveling', numbers: upTo(20))])];
      final short = SamplesHeld('c', [series('c', 'Solo Leveling', numbers: upTo(4))]);
      final s = among([...full, short], 'Solo Leveling');
      await pumpEventQueue(times: 200);
      expect(s.row(s.bestRows.single)!.copies, hasLength(3));
      expect([for (final f in full) f.samples.isNotEmpty], [true, true]);
      expect(short.samples, isEmpty, reason: 'it has fewer chapters, however wide its pages');
      app.settings.set('versions.rank', 'quality');
      await pumpEventQueue(times: 200);
      expect(short.samples, isNotEmpty, reason: 'the widest pages are best now, so any copy could be');
      s.dispose();
      for (final f in [...full, short]) {
        f.sample.complete();
      }
    });
  });

  test('a grouping that fails keeps the groups it had, and the next one groups every copy again', () async {
    final grouping = VersionGrouping(changed: () {});
    addTearDown(grouping.dispose);
    Future<void> settled() async {
      await Future<void>.delayed(Duration.zero);
      while (grouping.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    List<(Gallery, CopyFacts)> of(Gallery x) => [(x, CopyFacts(x))];
    final a = series('a', 'Solo Leveling'), b = series('b', 'Solo Leveling');
    grouping.update([of(a), of(b)], const {});
    await settled();
    expect(sourcesOf(grouping.groups), [['a', 'b']]);
    final bad = series('c', 'Solo Leveling'), facts = Unsendable(bad);
    addTearDown(facts.port.close);
    grouping.update([of(a), of(b), [(bad, facts)]], const {});
    await settled();
    expect(sourcesOf(grouping.groups), [['a', 'b']]);
    grouping.update([of(a), of(b), of(series('c', 'Solo Leveling')), of(series('d', 'Tower of God')), of(series('e', 'Tower of God'))], const {});
    await settled();
    expect(sourcesOf(grouping.groups), [['a', 'b', 'c'], ['d', 'e']]);
  });

  test('closed while a series page loads: it finishes into the cache, no sample page starts, and the next search asks for it no more', () async {
    app.settings.set('versions.byLanguage', false);
    final a = HeldPages('a', 'A', [series('a', 'Solo Leveling', numbers: upTo(10))], answered: true);
    final b = HeldPages('b', 'B', [series('b', 'Solo Leveling', numbers: upTo(12))], answered: true);
    app.sources
      ..clear()
      ..addAll({'a': a, 'b': b});
    final first = best([a, b], 'Solo Leveling')..start();
    await pumpEventQueue();
    expect(a.details, ['solo-leveling']);
    final told = count(first, [SearchSession.bestPart, SearchSession.statusPart, SearchSession.sourcePart('a')]);
    first.dispose();
    a.page.complete();
    b.page.complete();
    await pumpEventQueue();
    expect([...a.samples, ...b.samples], isEmpty, reason: 'nothing starts after the close');
    expect(told, isEmpty);
    final again = best([a, b], 'Solo Leveling')..start();
    await pumpEventQueue();
    expect(a.details, ['solo-leveling'], reason: 'the page from before');
    expect(again.bestRows.length, 1);
    again.dispose();
  });

  test('Best versions turned off mid-search opens no more series pages, and on again picks up every answer', () async {
    app.settings.set('versions.quality', false);
    app.settings.set('versions.byLanguage', false);
    final a = HeldPages('a', 'A', [series('a', 'Solo Leveling', numbers: upTo(10))], paged: true);
    final b = HeldPages('b', 'B', [series('b', 'Solo Leveling', numbers: upTo(12))], paged: true);
    app.sources
      ..clear()
      ..addAll({'a': a, 'b': b});
    final s = best([a, b], 'Solo Leveling')..start();
    a.answer.complete();
    await pumpEventQueue();
    expect(a.details, ['solo-leveling']);
    app.settings.set('versions.show', false);
    b.answer.complete();
    await pumpEventQueue();
    expect(s.answer('b')!.shown.length, 1, reason: 'source rows go on');
    expect(b.details, isEmpty);
    app.settings.set('versions.show', true);
    await pumpEventQueue();
    expect(b.details, ['solo-leveling']);
    expect(ranked(s, s.bestRows.single), [('b', 12), ('a', 10)]);
    s.dispose();
  });

  test('settings changed mid-search change the rows as they would have from the start', () async {
    app.settings.set('versions.quality', false);
    app.settings.set('versions.byLanguage', false);
    final a = HeldPages('a', 'A', [series('a', 'Solo Leveling', numbers: upTo(10)), series('a', 'Tower of God', numbers: upTo(3))],
        answered: true, paged: true);
    final b = HeldPages('b', 'B', [series('b', 'Solo Leveling (Official)', numbers: upTo(12)), series('b', 'Tower of God', numbers: upTo(4))],
        answered: true, paged: true);
    final c = HeldPages('c', 'C', [series('c', 'Solo Leveling', numbers: upTo(8))], answered: true, paged: true);
    app.sources
      ..clear()
      ..addAll({'a': a, 'b': b, 'c': c});
    final s = best([a, b, c], 'Solo Leveling')..start();
    await pumpEventQueue();
    expect(a.details, ['solo-leveling', 'tower-of-god']);
    expect(s.bestRows.length, 2);
    final solo = s.bestRows.first;
    expect(ranked(s, solo), [('b', 12), ('a', 10), ('c', 8)]);

    expect(ranked(s, s.bestRows.last), [('b', 4), ('a', 3)]);

    app.settings.set('versions.avoid', 'b');
    await pumpEventQueue();
    expect(ranked(s, solo), [('a', 10), ('c', 8), ('b', 12)]);
    app.settings.set('versions.avoid', '');

    app.settings.rules = [BlRule(field: BlField.title, match: BlMatch.contains, pattern: 'Official')];
    await pumpEventQueue();
    expect(s.row(solo)!.copies.map((x) => x.source), ['a', 'c']);
    app.settings.rules = [];
    await pumpEventQueue();
    expect(s.row(solo)!.copies.map((x) => x.source), ['a', 'b', 'c']);

    final copies = s.row(solo)!.copies;
    app.settings.versionsApart = {apartKey(copies[0], copies[1]), apartKey(copies[0], copies[2])};
    await pumpEventQueue();
    expect([for (final k in s.bestRows) s.row(k)!.copies.map((x) => x.source).toList()], [['b', 'c'], ['a', 'b']]);
    s.dispose();
  });

  group('a filter on what only a series page says', () {
    Gallery tagged(String source, String id, String title, {String tag = '', String alt = ''}) => Gallery(
        source: source, id: id, title: title, titleAlt: alt, kind: 'series', tags: [if (tag.isNotEmpty) Tag.parse('tag:$tag')],
        chapters: [for (final n in upTo(20)) Chapter(id: '$n', title: '', number: n)]);
    final rule = BlRule(field: BlField.tag, pattern: 'gore');

    List<HeldPages> sites() {
      app.settings.set('versions.quality', false);
      app.copies.depth = 1;
      final all = [
        // B's copy comes second in its results, so its page is opened only once it's in the row.
        HeldPages('a', 'a', [tagged('a', '1', 'Solo Leveling')], answered: true, paged: true),
        HeldPages('b', 'b', [tagged('b', '1', 'Another Title'), tagged('b', '2', 'Solo Leveling', tag: 'gore')], answered: true, paged: true),
        HeldPages('c', 'c', [tagged('c', '1', 'Solo Leveling')], answered: true, paged: true),
      ];
      app.sources
        ..clear()
        ..addAll({for (final s in all) s.id: s});
      return all;
    }

    test('hides a copy further down a source\'s results from Best versions, and shows it again without the filter', () async {
      final all = sites();
      app.settings.rules = [rule];
      final s = best(all, 'Solo Leveling')..start();
      List<String> row() => s.row(s.bestRows.single)!.copies.map((x) => x.source).toList();
      await pumpEventQueue();
      expect(row(), ['a', 'c']);
      app.settings.rules = [];
      await pumpEventQueue();
      expect(row(), ['a', 'b', 'c']);
      app.settings.rules = [rule];
      await pumpEventQueue();
      expect(row(), ['a', 'c'], reason: 'a filter added while the results are up');
      s.dispose();
    });

    test('hides it from Compare sources too, never the title compared itself', () async {
      sites();
      app.settings.rules = [rule];
      final s = CompareSession(tagged('a', '1', 'Solo Leveling'), copies: app.copies, batch: Duration.zero, away: false);
      unawaited(s.start());
      await s.done;
      Set<String> group() => {for (final c in s.group?.copies ?? const <Gallery>[]) c.source};
      expect(group(), {'a', 'c'});
      app.settings.rules = [];
      await pumpEventQueue();
      expect(group(), {'a', 'b', 'c'});
      app.settings.rules = [rule, BlRule(field: BlField.id, pattern: '1')];
      await pumpEventQueue();
      expect(s.group, isNull, reason: 'C is hidden as well');
      expect(s.current.source, 'a');
      s.dispose();
    });
  });

  test('a copy found under another name leaves its row when a filter hides it', () async {
    app.settings.set('versions.quality', false);
    app.settings.set('versions.byLanguage', false);
    final md = SiteLike('md', 'MangaDex', [series('md', 'Solo Leveling', alt: 'Solo Nivelando')..names = const [AltName('Solo Nivelando', 'es')]]);
    final en = SiteLike('en', 'English', [series('en', 'Solo Leveling')]);
    final es = SiteLike('es', 'Spanish', [series('es', 'Solo Nivelando')..tags.add(Tag.parse('tag:gore'))], langs: ['es']);
    app.sources
      ..clear()
      ..addAll({'md': md, 'en': en, 'es': es});
    final s = best([md, en, es], 'Solo Leveling')..start();
    for (var i = 0; i < 5; i++) {
      await pumpEventQueue();
    }
    List<String> row() => s.row(s.bestRows.single)!.copies.map((x) => x.source).toList();
    expect(row(), ['md', 'en', 'es']);
    app.settings.rules = [BlRule(field: BlField.tag, pattern: 'gore')];
    await pumpEventQueue();
    expect(row(), ['md', 'en']);
    s.dispose();
  });

  test('a copy hidden while Compare sources was searching is back once the filter goes', () async {
    app.settings.set('versions.quality', false);
    final mine = series('a', 'Solo Leveling');
    app.sources
      ..clear()
      ..addAll({
        'a': SeriesSource('a', 'a', [mine]),
        'b': SeriesSource('b', 'b', [series('b', 'Solo Leveling')]),
        'c': SeriesSource('c', 'c', [series('c', 'Solo Leveling')..tags.add(Tag.parse('tag:gore'))]),
        'd': SeriesSource('d', 'd', [series('d', 'Solo Leveling (Official)')]),
      });
    app.settings.rules = [BlRule(field: BlField.tag, pattern: 'gore'), BlRule(field: BlField.title, match: BlMatch.contains, pattern: 'Official')];
    final s = CompareSession(mine, copies: app.copies, batch: Duration.zero, away: false);
    unawaited(s.start());
    await s.done;
    Set<String> group() => {for (final c in s.group?.copies ?? const <Gallery>[]) c.source};
    expect(group(), {'a', 'b'});
    app.settings.rules = [];
    await pumpEventQueue();
    expect(group(), {'a', 'b', 'c', 'd'}, reason: 'hidden by its own page, and by its search result');
    s.dispose();
  });

  group('a source that never answers holds up nothing for longer than its time', () {
    Future<void> late() async {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await pumpEventQueue();
    }

    setUp(() {
      app.copies.sourceWithin = const Duration(milliseconds: 200);
      app.settings
        ..set('versions.quality', false)
        ..set('versions.byLanguage', false);
    });

    test('its search: Best versions is done without it, and its answer still joins', () async {
      final slow = HeldPages('c', 'c', [series('c', 'Solo Leveling')], paged: true);
      app.sources
        ..clear()
        ..addAll({for (final id in ['a', 'b']) id: SeriesSource(id, id, [series(id, 'Solo Leveling')]), 'c': slow});
      final s = best([...app.sources.values], 'Solo Leveling')..start();
      await pumpEventQueue();
      expect(s.status, BestStatus.comparing);
      await late();
      expect(s.status, isNull);
      expect(s.done, isFalse, reason: 'its own row still says it searches');
      slow.answer.complete();
      await pumpEventQueue();
      expect(s.row(s.bestRows.single)!.copies.map((c) => c.source), ['a', 'b', 'c']);
      s.dispose();
    });

    test('its search by other names: it gives its place to the next source, and the search ends', () async {
      app.copies.atOnce = 1;
      final md = SiteLike('md', 'MangaDex', [series('md', 'Solo Leveling')..names = const [AltName('Solo Nivelando', 'es')]]);
      final stuck = _StuckByName('stuck');
      final es = SiteLike('es', 'Spanish', [series('es', 'Solo Nivelando')], langs: ['es']);
      app.sources
        ..clear()
        ..addAll({'md': md, 'stuck': stuck, 'es': es});
      final s = best([md, stuck, es], 'Solo Leveling')..start();
      await pumpEventQueue();
      expect(s.status, isNull, reason: 'one copy: no row yet');
      expect(es.searched, ['Solo Leveling']);
      await late();
      expect(stuck.byName, isNotEmpty);
      expect(s.row(s.bestRows.single)!.copies.map((c) => c.source), ['md', 'es']);
      expect(s.status, isNull);
      s.dispose();
    });

    test('its series page: the copy is compared without it, and with it once it comes', () async {
      final slow = SlowSource('b', 'b', [series('b', 'Solo Leveling', numbers: upTo(30))]);
      app.sources
        ..clear()
        ..addAll({'a': SeriesSource('a', 'a', [series('a', 'Solo Leveling', numbers: upTo(20))]), 'b': slow});
      final s = best([...app.sources.values], 'Solo Leveling')..start();
      await late();
      BestRow row() => s.row(s.bestRows.single)!;
      expect(row().compared!.failed.map((c) => c.source), ['b']);
      expect(s.status, isNull);
      slow.gate.complete();
      await pumpEventQueue();
      expect(row().head.source, 'b');
      expect(row().stats!.chapters, 30);
      s.dispose();
    });
  });
}
