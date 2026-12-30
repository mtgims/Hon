import 'dart:async';
import 'dart:io';

import 'package:extension_engine/extension_engine.dart' show RateLimit, SiteLimits;
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/chapter_filter.dart';
import 'package:hon/core/copies.dart';
import 'package:hon/core/library_move.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/reading_mode.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/versions.dart';
import 'package:hon/core/work.dart';
import 'package:hon/sources/source.dart';

import 'ui_audit_test.dart' show Mirror;
import 'best_versions_test.dart' show series, upTo;

/// A site: a search gives main titles only, a series page the rest.
class Site extends Source {
  Site(this.id, this.pages, {this.languages = const []});
  @override
  final List<String> languages;
  @override
  final String id;
  final List<Gallery> pages;
  final searched = <String>[], opened = <String>[];

  /// Searches wait for it; those [down] throw.
  Completer<void>? gate;
  bool down = false;
  var busy = 0, most = 0;

  @override
  String get name => id.toUpperCase();
  @override
  bool get signedIn => true;
  @override
  bool get hasFavorites => false;
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async {
    searched.add(q.text);
    if (++busy > most) most = busy;
    try {
      await (gate?.future ?? Future<void>.delayed(Duration.zero));
      stop?.check();
      if (down) throw SourceException('HTTP 503');
      final k = titleKey(q.text);
      return ResultPage([
        for (final g in pages)
          if (titleKeys(g).any((t) => t.contains(k))) Gallery(source: id, id: g.id, title: g.title, kind: g.kind),
      ]);
    } finally {
      busy--;
    }
  }

  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    opened.add(g.id);
    return pages.firstWhere((p) => p.id == g.id);
  }

  @override
  Gallery? parseLink(String s) => null;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// Its series pages never come.
class StuckPage extends Site {
  StuckPage(super.id, super.pages);
  Stop? stop;
  @override
  Future<Gallery> detailInParts(Gallery g, void Function(Gallery first)? onPart, {Stop? stop}) {
    this.stop = stop;
    return Completer<Gallery>().future;
  }
}

Gallery by(String author, Gallery g) => Gallery(source: g.source, id: g.id, title: g.title, titleAlt: g.titleAlt, kind: g.kind, chapters: g.chapters, tags: [Tag.parse('author:$author')]);

void main() {
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hon-move');
    app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
    app.settings.set('versions.quality', false);
  });
  tearDown(() async {
    app.endMove();
    await app.flush();
    dir.deleteSync(recursive: true);
  });

  Future<void> done(LibraryMove m) async {
    while (m.searching) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
  }

  /// [titles] compared on [sites], until there's nothing more to look for or it paused.
  Future<LibraryMove> looked(List<Gallery> titles, List<Site> sites, {bool leave = false}) async {
    for (final s in sites) {
      app.sources[s.id] = s;
    }
    app.shelf.addAll(titles);
    final m = app.moveLibrary([for (final g in titles) app.shelf[g.seriesKey]!.gallery], leave: leave);
    await done(m);
    return m;
  }

  List<String> ids(LibraryMove m, MoveState s) => [for (final k in m.group(s)) m.title(k).gallery.id]..sort();

  test('each title goes where it is best, and one that is best where it is stays', () async {
    final mine = [series('a', 'One', numbers: upTo(5)), series('a', 'Two', numbers: upTo(5)), series('a', 'Three', numbers: upTo(5)), series('a', 'Four', numbers: upTo(5))];
    final m = await looked(mine, [
      Site('a', mine),
      Site('b', [series('b', 'One', numbers: upTo(9)), series('b', 'Two', numbers: upTo(6)), series('b', 'Three', numbers: upTo(4))]),
      Site('c', [series('c', 'One', numbers: upTo(7)), series('c', 'Two', numbers: upTo(8))]),
    ]);
    expect([for (final k in ['a:one', 'a:two']) m.title(k).to!.source], ['b', 'c']);
    expect(ids(m, MoveState.ready), ['one', 'two']);
    expect(ids(m, MoveState.best), ['four', 'three']);
    expect([m.title('a:three').alone, m.title('a:four').alone], [false, true]);
    expect((m.title('a:one').mine.chapters, m.title('a:one').stats.chapters), (5, 9));
    expect(await m.move(), 2);
    expect(app.shelf.entries.keys.toSet(), {'b:one', 'c:two', 'a:three', 'a:four'});
  });

  test("a copy with the same chapters and only a newer date isn't worth a move", () async {
    final mine = series('a', 'Tower', numbers: upTo(5), last: DateTime.utc(2026));
    final m = await looked([mine], [Site('a', [mine]), Site('b', [series('b', 'Tower', numbers: upTo(5), last: DateTime.utc(2026, 2))])]);
    expect(ids(m, MoveState.best), ['tower']);
  });

  test('a title only goes to a copy in its own language, and other sources are never asked', () async {
    final mine = series('a', 'Tower', numbers: upTo(5), lang: 'es');
    final english = Site('b', [series('b', 'Tower', numbers: upTo(50))], languages: ['en']);
    final both = Site('c', [
      Gallery(source: 'c', id: 'tower', title: 'Tower', kind: 'series', chapters: [
        ...series('c', 'Tower', numbers: upTo(40)).chapters,
        ...series('c', 'Tower', numbers: upTo(3), lang: 'es').chapters,
      ]),
    ], languages: ['en', 'es']);
    final silent = Site('d', [series('d', 'Tower', numbers: upTo(60))]);
    final m = await looked([mine], [Site('a', [mine]), english, both, silent, Site('e', [series('e', 'Tower', numbers: upTo(9), lang: 'es')])]);
    expect(m.title('a:tower').to!.source, 'e');
    expect(english.searched, isEmpty);
    expect(m.title('a:tower').stats.chapters, 9);
  });

  test('sorts titles into certain, doubtful and missing, and ticks only the certain', () async {
    final shorter = series('a', 'Shorter there', numbers: upTo(9));
    final m = await looked([
      series('a', 'Same', numbers: upTo(5)),
      shorter,
      by('Ito', series('a', 'Namesake', numbers: upTo(3))),
      series('a', 'Nowhere', numbers: upTo(3)),
      Gallery(source: 'a', id: 'single', title: 'Same', pages: 20),
    ], [
      Site('b', [
        series('b', 'Same', numbers: upTo(6)),
        series('b', 'Shorter there', numbers: upTo(4)),
        Gallery(source: 'b', id: 'namesake', title: 'Namesake', titleAlt: 'Other', kind: 'series', chapters: series('b', 'x', numbers: upTo(3)).chapters),
        Gallery(source: 'b', id: 'namesake-2', title: 'Namesake', kind: 'series', chapters: series('b', 'x', numbers: upTo(3)).chapters),
      ]),
    ]);
    expect(ids(m, MoveState.ready), ['same']);
    expect(ids(m, MoveState.check), ['namesake', 'shorter-there']);
    expect(ids(m, MoveState.missing), ['nowhere', 'single'], reason: 'a gallery never becomes a series');
    expect(m.title(shorter.seriesKey).doubts, {MoveDoubt.fewer});
    expect((m.title(shorter.seriesKey).mine.chapters, m.title(shorter.seriesKey).stats.chapters), (9, 4));
    expect(m.title('a:namesake').doubts, {MoveDoubt.several});
    expect(m.chosen, 1);
  });

  test("a title whose own source doesn't open it goes elsewhere, saying so; leaving the source, it doesn't say it", () async {
    final mine = series('a', 'Tower', numbers: upTo(5));
    final there = Site('b', [series('b', 'Tower', numbers: upTo(5))]);
    final m = await looked([mine], [Site('a', const []), there]);
    expect([ids(m, MoveState.ready), m.title('a:tower').doubts, m.chosen], [['tower'], {MoveDoubt.silent}, 1]);
    app.moveLibrary([mine], leave: true);
    await done(m);
    expect([ids(m, MoveState.ready), m.title('a:tower').doubts, m.total], [['tower'], isEmpty, 1]);
  });

  test("a copy whose pages don't load is never moved to unasked", () async {
    app.settings.set('versions.quality', true);
    final m = await looked([series('a', 'Tower', numbers: upTo(5))], [Site('b', [series('b', 'Tower', numbers: upTo(9))])]);
    expect([m.title('a:tower').doubts, m.chosen], [{MoveDoubt.broken}, 0]);
  });

  test('a title known there by another name is found through its page', () async {
    final site = Site('b', [series('b', 'I Alone Level Up', alt: 'Solo Leveling; Na Honjaman Rebeleop', numbers: upTo(5))]);
    final m = await looked([series('a', 'Solo Leveling', numbers: upTo(5))], [site]);
    expect(ids(m, MoveState.ready), ['solo-leveling']);
  });

  test('a title listed under its own name costs one search and one page', () async {
    final site = Site('b', [for (var i = 0; i < 8; i++) series('b', i == 5 ? 'Tower' : 'Tower $i', numbers: upTo(5))]);
    final m = await looked([series('a', 'Tower', numbers: upTo(5))], [site]);
    expect(ids(m, MoveState.ready), ['tower']);
    expect([site.searched, site.opened], [['Tower'], ['tower']]);
  });

  test('what the user\'s filters hide, or said is another title, isn\'t offered', () async {
    app.settings.set('bl.adult', 'hide');
    final gore = series('b', 'Gore', numbers: upTo(5));
    app.settings.versionsApart = {apartKey(series('a', 'Apart'), series('b', 'Apart'))};
    final m = await looked([series('a', 'Gore', numbers: upTo(5)), series('a', 'Apart', numbers: upTo(5))], [Site('b', [
      Gallery(source: 'b', id: gore.id, title: gore.title, kind: 'series', chapters: gore.chapters, tags: [Tag.parse('tag:hentai')]),
      series('b', 'Apart', numbers: upTo(5)),
    ])]);
    expect(ids(m, MoveState.missing), ['apart', 'gore']);
  });

  test('read chapters the new source lacks are told before anything moves', () async {
    final from = series('a', 'Tower', numbers: upTo(5));
    app.shelf.add(from);
    app.history
      ..record(from.chapterOf(from.chapters[0]), 1)
      ..record(from.chapterOf(from.chapters[2]), 1);
    final m = await looked([from], [Site('b', [series('b', 'Tower', numbers: [1, 2, 4, 5, 6])])]);
    expect([m.title('a:tower').doubts, m.title('a:tower').lost], [{MoveDoubt.unread}, 1]);
    expect((await app.history.everything()).keys.where((k) => k.startsWith('b:')), isEmpty);
  });

  test('moves the ticked ones with their progress and settings, and Undo puts every one back', () async {
    final cat = app.shelf.addCategory('Reading');
    final titles = [for (var i = 0; i < 120; i++) series('a', 'Title $i', numbers: upTo(4))];
    final site = Site('b', [for (var i = 0; i < 120; i++) series('b', 'Title $i', numbers: upTo(5))]);
    app.shelf.addAll(titles, categories: [cat.id]);
    for (final g in titles) {
      app.history.record(g.chapterOf(g.chapters[1])..pages = 10, 9);
    }
    app.settings
      ..setChapterFilter('a:title-7', const ChapterFilter(languages: {'en'}))
      ..setSeriesChoices(SeriesChoice.mode, {'a:title-8': 'rtl'});
    final m = await looked(titles, [site]);
    expect(m.chosen, 120);
    m.toggle('a:title-3');
    final added = app.shelf['a:title-7']!.added;
    var told = 0;
    void count() => told++;
    app.shelf.addListener(count);
    app.history.addListener(count);
    app.settings.addListener(count);
    expect(await m.move(), 119);
    for (final l in [app.shelf, app.history, app.settings]) {
      l.removeListener(count);
    }
    expect(told, lessThanOrEqualTo(4 * 3), reason: 'pages heard of each title, not of each batch');
    expect(app.shelf.entries.keys.where((k) => k.startsWith('a:')), ['a:title-3']);
    expect([app.shelf['b:title-7']!.categories, app.shelf['b:title-7']!.added], [[cat.id], added]);
    expect(app.settings.chapterFilterFor('b:title-7').languages, {'en'});
    expect(app.settings.seriesChoice(SeriesChoice.mode, 'b:title-8'), 'rtl');
    await app.history.loadSeries('b:title-7');
    expect(app.history.finished(site.pages[7].chapterOf(site.pages[7].chapters[1])), isTrue);
    expect(app.history.lastReadIn('b:title-7'), isNotNull);
    expect((await app.shelf.chaptersOf('b:title-7')).length, 5);

    await m.undo();
    expect(app.shelf.entries.keys.every((k) => k.startsWith('a:')), isTrue);
    expect(app.shelf.entries.length, 120);
    expect((await app.history.everything()).keys.where((k) => k.startsWith('b:')), isEmpty);
    expect(app.history.anyIn('b:title-7'), isFalse);
    expect((app.settings.hasChapterFilter('b:title-7'), app.settings.seriesChoice(SeriesChoice.mode, 'b:title-8')), (false, null));
    expect((m.chosen, m.canUndo), (119, false));
  });

  test('two titles that are one there become one, and Undo makes them two again', () async {
    final one = series('a', 'Twice', numbers: upTo(3)), two = series('c', 'Twice', numbers: upTo(3));
    app.shelf.addAll([one, two]);
    app.history.record(one.chapterOf(one.chapters[0]), 3);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    app.history.record(two.chapterOf(two.chapters[0]), 7);
    final m = await looked([one, two], [Site('b', [series('b', 'Twice', numbers: upTo(3))])]);
    expect(await m.move(), 2);
    expect(app.shelf.entries.keys, ['b:twice']);
    expect((await app.history.everything())['b:twice#c1.0']!.page, 7);
    await m.undo();
    expect(app.shelf.entries.keys.toSet(), {'a:twice', 'c:twice'});
    expect((await app.history.everything()).keys.toSet(), {'a:twice#c1.0', 'c:twice#c1.0'});
  });

  test('Undo keeps what was read in the new copy since', () async {
    final from = series('a', 'Tower', numbers: upTo(3)), to = series('b', 'Tower', numbers: upTo(3));
    app.shelf.add(from);
    app.history.record(from.chapterOf(from.chapters[0]), 3);
    final m = await looked([from], [Site('b', [to])]);
    expect(await m.move(), 1);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    app.history.record(to.chapterOf(to.chapters[1]), 2);
    await m.undo();
    expect((await app.history.everything()).keys.toSet(), {'a:tower#c1.0', 'b:tower#c2.0'});
  });

  test('with many sources a title is asked of the likeliest few, until more find nothing better', () async {
    // 60 sources: 3 have every title, the newest chapters on the last of them; the rest have none.
    final titles = [for (var i = 0; i < 30; i++) series('a', 'Title $i', numbers: upTo(3))];
    Site has(String id, int chapters) => Site(id, [for (var i = 0; i < 30; i++) series(id, 'Title $i', numbers: upTo(chapters))]);
    final sites = [for (var i = 0; i < 57; i++) Site('x$i', const []), has('b', 5), has('c', 6), has('d', 9)];
    final m = await looked(titles, sites);
    expect(m.group(MoveState.ready).length + m.group(MoveState.missing).length, 30);
    final searches = sites.fold(0, (n, s) => n + s.searched.length);
    expect(searches, lessThan(30 * 40), reason: 'each title was asked of every source');
    expect([for (final t in titles.skip(15)) m.title(t.seriesKey).to?.source], everyElement('d'));
  });

  test("a title only the last of many sources has is found, before it's known which sources have much", () async {
    final sites = [for (var i = 0; i < 80; i++) Site('x$i', const []), Site('z', [series('z', 'Tower', numbers: upTo(9))])];
    final m = await looked([series('a', 'Tower', numbers: upTo(3))], sites);
    expect(m.title('a:tower').to?.source, 'z');
  });

  test("a title whose sources agree on its chapters isn't asked of the rest", () async {
    final sites = [for (var i = 0; i < 40; i++) Site('s$i', [series('s$i', 'Tower', numbers: upTo(8))])];
    final m = await looked([series('a', 'Tower', numbers: upTo(3))], sites);
    expect(m.title('a:tower').stats.chapters, 8);
    expect(sites.where((s) => s.searched.isNotEmpty).length, LibraryMove.wave);
  });

  test('a series page the search stopped waiting for is stopped too', () async {
    final slow = StuckPage('b', [series('b', 'Tower', numbers: upTo(9))]);
    app.sources['b'] = slow;
    final loader = CopyLoader(app.copies, keep: false, within: const Duration(milliseconds: 20));
    addTearDown(loader.dispose);
    expect(await loader.fetch(Gallery(source: 'b', id: 'tower', title: 'Tower', kind: 'series')), isNull);
    expect(slow.stop!.stopped, isTrue);
  });

  test('a source that stops answering is left out, and the others decide', () async {
    final down = Site('c', const [])..down = true;
    final m = await looked([for (var i = 0; i < 30; i++) series('a', 'Title $i', numbers: upTo(3))], [Site('b', [for (var i = 0; i < 30; i++) series('b', 'Title $i', numbers: upTo(3))]), down]);
    expect((m.group(MoveState.ready).length, m.silent, m.trouble), (30, 1, null));
    expect(down.searched.length, lessThan(8), reason: 'every title was asked of a site that is down');
  });

  test('with no source answering the search pauses, and it goes on from there', () async {
    final site = Site('b', [for (var i = 0; i < 40; i++) series('b', 'Title $i', numbers: upTo(3))])..down = true;
    final m = await looked([for (var i = 0; i < 40; i++) series('a', 'Title $i', numbers: upTo(3))], [site]);
    expect(m.trouble, contains('503'));
    expect(m.group(MoveState.failed), isEmpty);
    expect(site.searched.length, lessThan(10), reason: 'every title was asked of a site that is down');
    expect(m.looked, 0);
    while (site.busy > 0) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    site.down = false;
    await m.search();
    expect((m.trouble, m.group(MoveState.ready).length), (null, 40));
    expect(site.most, lessThanOrEqualTo(LibraryMove.perSource));
  });

  test('ended while the site is being asked, it asks nothing more and changes nothing', () async {
    final site = Site('b', [for (var i = 0; i < 20; i++) series('b', 'Title $i', numbers: upTo(3))])..gate = Completer();
    app.sources['b'] = site;
    final titles = [for (var i = 0; i < 20; i++) series('a', 'Title $i', numbers: upTo(3))];
    app.shelf.addAll(titles);
    app.moveLibrary(titles);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    final asked = site.searched.length;
    app.endMove();
    site.gate!.complete();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect([site.searched.length, site.opened], [asked, isEmpty]);
    expect(app.shelf.entries.keys.every((k) => k.startsWith('a:')), isTrue);
  });

  test('a title taken out of the library meanwhile stays out', () async {
    final titles = [series('a', 'Kept', numbers: upTo(3)), series('a', 'Gone', numbers: upTo(3))];
    final m = await looked(titles, [Site('b', [series('b', 'Kept', numbers: upTo(3)), series('b', 'Gone', numbers: upTo(3))])]);
    app.shelf.remove('a:gone');
    expect(await m.move(), 1);
    expect(app.shelf.entries.keys, ['b:kept']);
    expect(m.group(MoveState.moved), ['a:kept']);
  });

  test('a copy the user picks is taken, whatever it is called', () async {
    final other = series('b', 'Something else', numbers: upTo(2));
    final m = await looked([series('a', 'Mine', numbers: upTo(5))], [Site('b', [other])]);
    expect(ids(m, MoveState.missing), ['mine']);
    var found = const <Gallery>[];
    await m.results('a:mine', 'something', (l) => found = l, stop: Stop());
    expect([for (final g in found) g.key], [other.key]);
    await m.pick('a:mine', Gallery(source: 'b', id: other.id, title: other.title, kind: 'series'));
    expect([ids(m, MoveState.ready), m.title('a:mine').doubts, m.chosen], [['mine'], {MoveDoubt.fewer}, 1]);
  });

  LibraryMove quick(List<Gallery> titles, List<Site> sites, {Duration patience = const Duration(seconds: 15)}) {
    for (final s in sites) {
      app.sources[s.id] = s;
    }
    app.shelf.addAll(titles);
    final m = LibraryMove(
        copies: app.copies, shelf: app.shelf, history: app.history, settings: app.settings, filesKept: (_) => false,
        batch: Duration.zero, grace: const Duration(milliseconds: 200), sluggish: const Duration(milliseconds: 100), patience: patience);
    addTearDown(m.dispose);
    return m..add(titles);
  }

  test('a title found on one source goes on without another that never answers', () async {
    final stuck = Site('c', const [])..gate = Completer();
    final m = quick([series('a', 'Tower', numbers: upTo(3))], [Site('b', [series('b', 'Tower', numbers: upTo(9))]), stuck]);
    await m.search();
    expect(m.title('a:tower').to?.source, 'b');
    expect(stuck.searched, ['Tower']);
  });

  test('a source that keeps answering late is asked only for what no other has', () async {
    final names = [for (var i = 0; i < 40; i++) 'Title $i'];
    final late = Late('z', [for (final n in [...names, 'Rare']) series('z', n, numbers: upTo(9))]);
    // More sources than are asked at a time, all with every title but one.
    final others = [for (var k = 0; k < 9; k++) Site('b$k', [for (final n in names) series('b$k', n, numbers: upTo(9))])];
    app.settings.pinnedSources = ['z'];
    final m = quick([for (final n in [...names, 'Rare']) series('a', n, numbers: upTo(3))], [late, ...others]);
    await m.search();
    expect(m.group(MoveState.ready).length, 41);
    expect(m.title('a:rare').to?.source, 'z');
    expect(late.searched.length, lessThan(10), reason: 'without the rule it is asked for every title');
  });

  test("a source held back by its own rate limit isn't taken for one that doesn't answer", () async {
    final names = [for (var i = 0; i < 12; i++) 'Title $i'];
    final limited = Limited('b', [for (final n in names) series('b', n, numbers: upTo(9))]);
    final m = quick([for (final n in names) series('a', n, numbers: upTo(3))], [limited], patience: const Duration(milliseconds: 400));
    await m.search();
    expect((m.group(MoveState.ready).length, m.silent, m.trouble), (12, 0, null));
    expect(limited.searched.length, 12, reason: 'a title was asked for again');
  });

  test("a source that failed once is asked again, not taken to lack the title", () async {
    final mine = series('a', 'Tower', numbers: upTo(3));
    final once = FailsOnce('b', [series('b', 'Tower', numbers: upTo(9))]);
    final m = await looked([mine], [Site('a', [mine]), once, Site('c', const [])]);
    expect(m.title('a:tower').to?.source, 'b');
    expect(ids(m, MoveState.ready), ['tower']);
  });

  test("a title isn't said to be nowhere else while a source fails", () async {
    final mine = series('a', 'Tower', numbers: upTo(3));
    final m = await looked([mine], [Site('a', [mine]), Site('b', const [])..down = true, Site('c', const [])]);
    expect([ids(m, MoveState.best), m.title('a:tower').alone], [['tower'], false]);
  });

  group('larger pages', () {
    late HttpServer server;
    setUp(() async {
      server = await Mirror.serve();
      app.settings.set('versions.quality', true);
    });
    tearDown(() => server.close(force: true));

    Wide wide(String id, int px, {int chapters = 5}) => Wide(id, [series(id, 'Tower', numbers: upTo(chapters))], px, server);

    /// Eight sources agree on the chapters: the ninth isn't asked at first.
    List<Site> agreed(Site last) => [wide('a', 900), for (var i = 0; i < 8; i++) wide('b$i', 900), last];

    test('a source left out of the first answer is asked after it, and its larger pages win', () async {
      final last = wide('z', 1600);
      final m = await looked([last.pages.first.from('a')], agreed(last));
      expect([ids(m, MoveState.ready), m.title('a:tower').to?.source, m.chosen], [['tower'], 'z', 1]);
      expect((m.title('a:tower').mine.px, m.title('a:tower').stats.px), (900, 1600));
      expect((m.unfinished, m.deeper), (false, null));
    });

    test('a chapter more elsewhere does not hide the larger pages of a copy as complete as mine', () async {
      final mine = wide('a', 960, chapters: 372);
      final m = await looked([mine.pages.first], [mine, wide('b', 960, chapters: 373), wide('c', 1440, chapters: 372)]);
      expect([ids(m, MoveState.ready), m.title('a:tower').to?.source], [['tower'], 'c']);
    });

    test("much larger pages count for more than one site's day of lead, never for more than that", () async {
      final mine = wide('a', 960, chapters: 370);
      final m = await looked([mine.pages.first], [mine, wide('b', 960, chapters: 374), wide('c', 1440, chapters: 373), wide('d', 2400, chapters: 372)]);
      expect(m.title('a:tower').to?.source, 'c');
    });

    test('larger pages never cost a chapter the library has', () async {
      final mine = wide('a', 960, chapters: 373);
      final m = await looked([mine.pages.first], [mine, wide('c', 1440, chapters: 372)]);
      expect(ids(m, MoveState.best), ['tower']);
      app.endMove();
      final left = app.moveLibrary([app.shelf['a:tower']!.gallery], leave: true);
      app.sources['b'] = wide('b', 960, chapters: 373);
      await done(left);
      expect(left.title('a:tower').to?.source, 'b');
    });

    test('nothing better there leaves the title as it was', () async {
      final last = wide('z', 900);
      final m = await looked([last.pages.first.from('a')], agreed(last));
      expect([ids(m, MoveState.best), last.searched], [['tower'], ['Tower']]);
    });

    test('a title the user unticked meanwhile keeps its copy and stays unticked', () async {
      final last = wide('z', 1600)..gate = Completer();
      for (final s in [wide('a', 900), wide('b0', 1200), for (var i = 1; i < 8; i++) wide('b$i', 900), last]) {
        app.sources[s.id] = s;
      }
      app.shelf.add(last.pages.first.from('a'));
      final m = app.moveLibrary([app.shelf['a:tower']!.gallery]);
      while (last.searched.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect((m.title('a:tower').to?.source, m.chosen, m.deeper), ('b0', 1, (done: 0, of: 1)));
      m.toggle('a:tower');
      last.gate!.complete();
      await done(m);
      expect((m.title('a:tower').to?.source, m.chosen), ('b0', 0));
    });

    test('a title moved meanwhile stays moved', () async {
      final last = wide('z', 1600)..gate = Completer();
      for (final s in [wide('a', 900), wide('b0', 1200), for (var i = 1; i < 8; i++) wide('b$i', 900), last]) {
        app.sources[s.id] = s;
      }
      app.shelf.add(last.pages.first.from('a'));
      final m = app.moveLibrary([app.shelf['a:tower']!.gallery]);
      while (last.searched.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(await m.move(), 1);
      last.gate!.complete();
      await done(m);
      expect([ids(m, MoveState.moved), ids(m, MoveState.ready), app.shelf.entries.keys.toList()], [['tower'], isEmpty, ['b0:tower']]);
    });
  });
}

extension on Gallery {
  Gallery from(String source) => Gallery(source: source, id: id, title: title, kind: kind, chapters: chapters);
}

/// Its pages are [px] wide.
class Wide extends Site {
  Wide(super.id, super.pages, this.px, this.server);
  final int px;
  final HttpServer server;
  @override
  Future<Uri> pageUrl(Gallery g, int index, {int attempt = 0, bool original = false}) async => Uri.parse('http://127.0.0.1:${server.port}/$px');
  @override
  Future<Gallery> chapter(Gallery series, String chapterId) async => series.chapterOf(series.chapters.firstWhere((c) => c.id == chapterId))..pages = 5;
}

/// Its first search fails.
class FailsOnce extends Site {
  FailsOnce(super.id, super.pages);
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async {
    if (searched.isEmpty) {
      searched.add(q.text);
      throw TimeoutException(null);
    }
    return super.search(q, cursor: cursor, stop: stop);
  }
}

/// A search takes it 5 requests, of which its limit lets one go each 60 ms.
class Limited extends Site {
  Limited(super.id, super.pages);
  final _limits = SiteLimits([const RateLimit('b.test', 1, Duration(milliseconds: 60))]);
  @override
  Duration get heldBack => _limits.held;
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async {
    for (var i = 0; i < 5; i++) {
      await _limits.slot(Uri.parse('https://b.test/$i'));
    }
    return super.search(q, cursor: cursor, stop: stop);
  }
}

/// Answers, but late.
class Late extends Site {
  Late(super.id, super.pages);
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async {
    await Future<void>.delayed(const Duration(milliseconds: 500));
    return super.search(q, cursor: cursor, stop: stop);
  }
}
