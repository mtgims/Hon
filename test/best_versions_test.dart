import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/ui/best_versions.dart';
import 'package:hon/ui/browse.dart' show AllSourcesResults;
import 'package:hon/ui/gallery_card.dart' show GalleryCard;
import 'package:image/image.dart' as img;
import 'package:hon/core/chapter_filter.dart';
import 'package:hon/core/copies.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/versions.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/search_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'browse_test.dart' show HeldSource;
import 'favorites_test.dart' show start;
import 'package:hon/core/work.dart';

Gallery series(String source, String title, {String alt = '', List<double> numbers = const [], String lang = 'en', DateTime? last}) => Gallery(
      source: source,
      id: title.toLowerCase().replaceAll(' ', '-'),
      title: title,
      titleAlt: alt,
      kind: 'series',
      chapters: [
        for (final (i, n) in numbers.indexed)
          Chapter(id: 'c$n', title: '', number: n, language: lang, posted: i == numbers.length - 1 ? last : DateTime.utc(2025)),
      ],
    );

List<double> upTo(int n, {Set<int> skip = const {}}) => [for (var i = 1; i <= n; i++) if (!skip.contains(i)) i.toDouble()];

/// Search results without chapters; the series page has them.
Finder _strip(String label) => find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label);

/// Answers series pages once [gate] opens.
class SlowSource extends SeriesSource {
  final gate = Completer<void>();
  SlowSource(super.id, super.name, super.full);
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    await gate.future;
    return super.detail(g);
  }
}

class SeriesSource extends Source {
  final String _id, _name;
  final List<Gallery> full;
  SeriesSource(this._id, this._name, this.full);
  final details = <String>[];
  @override
  String get id => _id;
  @override
  String get name => _name;
  @override
  bool get signedIn => true;
  @override
  bool get hasFavorites => false;
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async =>
      ResultPage([for (final g in full) Gallery(source: g.source, id: g.id, title: g.title, titleAlt: g.titleAlt, kind: g.kind)]);
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    details.add(g.id);
    return full.firstWhere((f) => f.id == g.id);
  }

  @override
  Gallery? parseLink(String s) => null;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// Answers like the real sites give: search results with only a main title, series
/// pages with an alternative one. A search finds a title by either, as the sites do.
class SiteLike extends Source {
  final String _id, _name;
  final List<Gallery> pages;

  /// Lists everything for any search, as a site's loose matching may.
  final bool loose;
  final List<String> langs;
  SiteLike(this._id, this._name, this.pages, {this.loose = false, this.langs = const []});
  final searched = <String>[];
  @override
  List<String> get languages => langs;
  @override
  String get id => _id;
  @override
  String get name => _name;
  @override
  bool get signedIn => true;
  @override
  bool get hasFavorites => false;
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async {
    searched.add(q.text);
    final k = titleKey(q.text);
    return ResultPage([
      for (final g in pages)
        if (loose || titleKeys(g).any((t) => t.contains(k))) Gallery(source: g.source, id: g.id, title: g.title, kind: 'series'),
    ]);
  }

  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => pages.firstWhere((p) => p.id == g.id);
  @override
  Gallery? parseLink(String s) => null;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// Pages at `[base]/<page index>`; every page is the same picture.
class PageSource extends SeriesSource {
  final String base;
  PageSource(String id, this.base) : super(id, id, const []);
  final asked = <String>[];
  @override
  Future<Gallery> chapter(Gallery series, String chapterId) async => series.chapterOf(series.chapters.firstWhere((c) => c.id == chapterId))..pages = 20;
  @override
  Future<Uri> pageUrl(Gallery g, int index, {int attempt = 0, bool original = false}) async {
    if (attempt == 0) asked.add('${g.chapter}#$index');
    return Uri.parse('$base/$index');
  }
}

/// Series pages wait for [gate].
/// [results] as each source's copies with their facts, as a search session hands them to grouping:
/// worked out once per copy.
List<List<(Gallery, CopyFacts)>> bySource(Map<String, List<Gallery>> results) => [
      for (final l in results.values) [for (final g in l) (g, _facts[g] ??= CopyFacts(g))],
    ];
final _facts = Expando<CopyFacts>();

class GatedSeries extends Source {
  GatedSeries(this.id, this.gate);
  @override
  final String id;
  final Completer<void> gate;
  @override
  String get name => id;
  @override
  bool get signedIn => false;
  @override
  bool get hasFavorites => false;
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async =>
      ResultPage([Gallery(source: id, id: '1', title: q.text, kind: 'series')]);
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    await gate.future;
    return Gallery(source: id, id: g.id, title: g.title, kind: 'series', chapters: [
      for (var i = 1; i <= 3; i++) Chapter(id: '$i', title: '', number: i.toDouble(), pages: 4),
    ]);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  test('titles match across punctuation, accents, brackets and alternative titles', () {
    expect(titleKey('Solo Leveling (Official)'), titleKey('solo-leveling'));
    expect(titleKey('Pokémon: Adventures'), titleKey('pokemon adventures'));
    expect(titleKey('[Group] '), 'group', reason: 'all brackets: kept');
    expect(titleKey("The Extra’sAcademy Survival Guide"), titleKey("The Extra's Academy Survival Guide"), reason: 'MangaOnline.fun and Atsumaru, 2026-12-18');
    expect(titleKey('Na Honjaman LevelUp'), titleKey('Na Honjaman Level Up'));
    final groups = groupVersions({
      'a': [series('a', 'Solo Leveling'), series('a', 'Other')],
      'b': [series('b', 'Na Honjaman Level Up', alt: 'Only I Level Up; Solo Leveling')],
      'c': [series('c', 'Unrelated')],
    });
    expect(groups.map((g) => g.copies.map((c) => c.source)), [
      ['a', 'b']
    ]);
  });

  test('a search\'s groups are worked out on another isolate, on the latest answers only', () async {
    var told = 0;
    final waits = <Completer<void>>[];
    final grouping = VersionGrouping(changed: () {
      told++;
      for (final w in waits) {
        if (!w.isCompleted) w.complete();
      }
    });
    Future<void> next() {
      final w = Completer<void>();
      waits.add(w);
      return w.future.timeout(const Duration(seconds: 10));
    }

    final a = [series('a', 'Solo Leveling'), series('a', 'Other')];
    final results = {'a': a, 'b': [series('b', 'Na Honjaman Level Up', alt: 'Only I Level Up; Solo Leveling')]};
    final first = next();
    grouping.update(bySource(results), const {});
    expect(grouping.groups, isEmpty, reason: 'nothing grouped on the calling thread');
    await first;
    expect(grouping.groups.map((g) => g.copies.map((c) => c.source)), [
      ['a', 'b']
    ]);

    final last = next();
    for (var i = 0; i < 10; i++) {
      grouping.update(bySource({...results, 'c$i': [series('c$i', 'Other')]}), const {});
    }
    await last;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(told, lessThanOrEqualTo(3), reason: 'answers that came while it grouped are grouped together');
    expect(grouping.groups.map((g) => g.copies.map((c) => c.source).toSet()), containsAll([
      {'a', 'b'},
      {'a', 'c9'},
    ]));

    grouping.dispose();
    grouping.update(bySource({'x': [series('x', 'Solo Leveling')], 'y': [series('y', 'Solo Leveling')]}), const {});
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(grouping.groups.first.copies.first.source, isNot('x'), reason: 'disposed: nothing more is grouped');
  });

  test('series and single galleries with the same name are not the same title', () {
    final g = Gallery(source: 'b', id: 'x', title: 'Solo Leveling', pages: 20);
    expect(groupVersions({'a': [series('a', 'Solo Leveling')], 'b': [g]}), isEmpty);
  });

  test('titles near the top of the results come first; a source counts once per title', () {
    final groups = groupVersions({
      'a': [series('a', 'First'), series('a', 'Second'), series('a', 'Second', alt: 'dup')],
      'b': [series('b', 'Second'), series('b', 'First')],
    });
    expect(groups.map((g) => g.copies.first.title), ['First', 'Second']);
    expect(groups[1].copies.length, 2);
  });

  test('stats count only chapters the user reads, one per number', () {
    final g = series('a', 'T', numbers: [...upTo(10, skip: {4, 5}), 10]);
    final s = versionStats(g, const ChapterFilter());
    expect((s.chapters, s.last, s.missing), (8, 10.0, 2));
    final es = versionStats(series('a', 'T', numbers: upTo(5), lang: 'es'), const ChapterFilter(languages: {'en'}));
    expect(es.chapters, 0, reason: 'a copy in another language holds nothing for this reader');
  });

  test('ranking: most chapters, then the preferred source, fewer gaps, newer; avoided last', () {
    (Gallery, VersionStats) v(String src, int n, {int missing = 0, DateTime? updated}) =>
        (Gallery(source: src, id: src, title: 'T', kind: 'series'), VersionStats(chapters: n, last: n.toDouble(), missing: missing, updated: updated));
    final copies = [v('a', 100), v('b', 120, missing: 3), v('c', 120), v('d', 150), v('e', 90, updated: DateTime.utc(2026, 12))];
    String order(VersionRanking r) => rankVersions(copies, r).map((c) => c.$1.source).join();
    expect(order(const VersionRanking()), 'dcbae');
    expect(order(const VersionRanking(avoid: {'d'})), 'cbaed');
    expect(order(const VersionRanking(prefer: {'b'})), 'dbcae', reason: 'preferred wins only among copies as complete');
    expect(order(const VersionRanking(by: 'fresh')), 'edcba');
    expect(rankVersions(copies, const VersionRanking(prefer: {'delta'}), nameOf: (id) => id == 'd' ? 'Delta' : id).first.$1.source, 'd');
  });


  test('page quality: sharper wins among equally complete copies, sharpest first when asked; broken pages go last', () {
    (Gallery, VersionStats) v(String src, int n, int px, {bool broken = false, bool slow = false}) =>
        (Gallery(source: src, id: src, title: 'T', kind: 'series'), VersionStats(chapters: n, last: n.toDouble(), px: px, broken: broken, slow: slow));
    final copies = [v('a', 100, 800), v('b', 100, 1600), v('c', 100, 1500), v('d', 90, 2000), v('e', 200, 0, broken: true)];
    String order(VersionRanking r) => rankVersions(copies, r).map((c) => c.$1.source).join();
    expect(order(const VersionRanking()), 'bcade', reason: '1500 and 1600 are within 15%: search order breaks the tie');
    expect(order(const VersionRanking(by: 'quality')), 'dbcae');
    expect(rankVersions([v('a', 10, 1000, slow: true), v('b', 10, 1000)], const VersionRanking()).first.$1.source, 'b');
  });

  test('copies kept apart never group again', () {
    final a = series('a', 'Solo Leveling'), b = series('b', 'Solo Leveling'), c = series('c', 'Solo Leveling');
    expect(groupVersions({'a': [a], 'b': [b], 'c': [c]}).single.copies.length, 3);
    final apart = {apartKey(c, a), apartKey(c, b)};
    expect(groupVersions({'a': [a], 'b': [b], 'c': [c]}, apart: apart).single.copies.map((g) => g.source), ['a', 'b']);
    expect(apartKey(a, b), apartKey(b, a));
  });

  test('the sample page: the latest chapter in your languages, a page from the middle', () {
    final g = series('a', 'T', numbers: [1, 2, 3]);
    g.chapters.add(const Chapter(id: 'es9', title: '', number: 9, language: 'es'));
    expect(sampleChapter(g, const ChapterFilter(languages: {'en'}))?.id, 'c3.0');
    expect(samplePages(20), [10, 0]);
    expect(samplePages(0), [1, 0]);
    expect(samplePages(1), [0]);
  });


  group('grouping, from what the live sites answered (2026-12-10)', () {
    Gallery g(String src, String title, {String alt = '', List<String> by = const [], String id = ''}) => Gallery(
        source: src, id: id.isEmpty ? title : id, title: title, titleAlt: alt, kind: 'series', tags: [for (final b in by) Tag.parse('author:$b')]);
    List<List<String>> groups(Map<String, List<Gallery>> r) => [for (final gr in groupVersions(r)) [for (final c in gr.copies) '${c.source}:${c.title}']];

    test('a franchise name two arcs share links neither (Re:Zero)', () {
      expect(
          groups({
            'at': [
              g('at', 'Re:ZERO -Starting Life in Another World-, Chapter 3: Truth of Zero', alt: 'Re: Life in a different world from zero'),
              g('at', 'Re:ZERO -Starting Life in Another World-, Chapter 1: A Day in the Capital', alt: 'Re: Life in a different world from zero'),
            ],
            'mb': [g('mb', 'Re:Zero kara Hajimeru Isekai Seikatsu: Dai 1-shou—Outo no Ichinichi-hen', alt: 'Re: Life in a different world from zero')],
            'wc': [g('wc', 'Re:ZERO -Starting Life in Another World- Chapter 3 - Truth of Zero', alt: 'Re:Zero kara Hajimeru Isekai Seikatsu - Daisanshou - Truth of Zero')],
          }),
          [
            ['at:Re:ZERO -Starting Life in Another World-, Chapter 3: Truth of Zero', 'wc:Re:ZERO -Starting Life in Another World- Chapter 3 - Truth of Zero']
          ]);
    });

    test('a name that heads one title and is another\'s alternative stays with the first (One Piece and its colored edition)', () {
      expect(
          groups({
            'at': [g('at', 'ONE PIECE', alt: 'Wanpiisu'), g('at', 'One Piece (Color)', alt: 'ONE PIECE')],
            'wc': [g('wc', 'One Piece'), g('wc', 'One Piece (Color)', alt: 'One Piece - Digital Colored Comics')],
            'mt': [g('mt', '[English] One Piece - Digital Colored Comics')],
            'md': [g('md', 'One Piece', alt: 'ワンピース'), g('md', 'One Piece', alt: 'わんぴいす', id: 'dup')],
          }),
          [
            ['at:ONE PIECE', 'wc:One Piece', 'md:One Piece'],
            ['at:One Piece (Color)', 'wc:One Piece (Color)', 'mt:[English] One Piece - Digital Colored Comics'],
          ]);
    });

    test('doujinshi, novels and colored editions stay apart from the series', () {
      expect(
          groups({
            'mt': [g('mt', 'Boku no Hero Academia - &- (Doujinshi)')],
            'sm': [g('sm', 'Boku no Hero Academia'), g('sm', 'Tensei Shitara Slime Datta Ken (Novela)', alt: 'Tensei Shitara Slime Datta Ken')],
            'zt': [g('zt', 'Tensei Shitara Slime Datta Ken [Web Novel]')],
            'lc': [g('lc', 'My Hero Academia (Official Colored)', alt: 'Boku no Hero Academia'), g('lc', 'Aquella vez que me convertí en Slime', alt: 'Tensei Shitara Slime Datta Ken')],
            'mb': [g('mb', 'My Hero Academia (Full Colored)', alt: 'Boku no Hiiroo Akademia'), g('mb', 'Tensei Shitara Slime Datta Ken')],
            'sh': [g('sh', 'El Comienzo Después Del Fin *NOVELA', alt: 'The Beginning After The End')],
            'at': [g('at', 'The Beginning After the End')],
          }),
          [
            ['lc:Aquella vez que me convertí en Slime', 'mb:Tensei Shitara Slime Datta Ken'],
          ]);
    });

    test('the same name by other authors is another work (Monster); romanization and name order still match', () {
      expect(
          groups({
            'sm': [g('sm', 'Monster', by: ['naoki urasawa'])],
            'mb': [g('mb', 'Monster', by: ['urasawa naoki'])],
            'wt': [g('wt', 'Monster', by: ['lee eun-jae'])],
            'md': [g('md', 'Monster', by: ['lee eun-jae (이은재)'])],
            'hm': [g('hm', 'Berserk', by: ['desconocido'])],
            'lc': [g('lc', 'Berserk', by: ['miura kentarou', 'mori kouji'])],
            'sh': [g('sh', 'Berserk', by: ['miura kentaro'])],
          }).map((l) => l.toSet()),
          unorderedEquals([
            {'sm:Monster', 'mb:Monster'},
            {'wt:Monster', 'md:Monster'},
            {'hm:Berserk', 'lc:Berserk', 'sh:Berserk'},
          ]));
    });
  });

  test('sites crediting authors differently, and copies crediting none, still make one group (Nano Machine, Ragnarok)', () {
    Gallery g(String src, String title, [List<String> by = const []]) =>
        Gallery(source: src, id: title, title: title, kind: 'series', tags: [for (final b in by) Tag.parse('author:$b')]);
    final groups = groupVersions({
      'hm': [g('hm', 'Nano Machine', ['desconocido'])],
      'at': [g('at', 'Nano Machine', ['hanjungwollya', 'geobalhan', 'geumgangbulgoe'])],
      'zt': [g('zt', 'Nano Machine')],
      'sh': [g('sh', 'Nano Machine', ['hanjung wolya (historia) geumgang bulgoe (arte)'])],
      'md': [g('md', 'Nano Machine', ['great h (현절무)', 'hanjung wolya (한중월야)', 'ggbg (금강불괴)'])],
      'mb': [g('mb', 'Nano Machine', ['great h', 'hanjung wolya', 'ggbg'])],
      'wc': [g('wc', 'Solo Leveling: Ragnarok', ['dangdo', 'jin', 'redice studio'])],
      'ab': [g('ab', 'Solo Leveling: Ragnarok', ['daul', 'do dang', 'redice'])],
      'tm': [g('tm', 'Solo Leveling Ragnarok', ['daul', 'redice studio'])],
      'ol': [g('ol', 'Solo Leveling: Ragnarok')],
    });
    expect([for (final gr in groups) gr.copies.length], [6, 4]);
  });

  test('chapters count by whole number; My languages pick what counts when no chapter language is set', () {
    final parts = series('a', 'T', numbers: [1, 1.1, 1.2, 2, 2.1, 3]);
    expect(versionStats(parts, const ChapterFilter()).chapters, 3);
    final mixed = series('a', 'T', numbers: upTo(10), lang: 'en')..chapters.addAll([for (var i = 1; i <= 4; i++) Chapter(id: 'es$i', title: '', number: i.toDouble(), language: 'es-419')]);
    expect(versionStats(mixed, const ChapterFilter(onePerNumber: false), languages: {'es'}).chapters, 4);
    expect(versionStats(mixed, const ChapterFilter(languages: {'en'}, onePerNumber: false), languages: {'es'}).chapters, 10, reason: 'Chapter languages win');
  });

  test('copies in the user\'s languages rank first, the others stay', () {
    (Gallery, VersionStats) v(String src, int n, String lang) => (Gallery(source: src, id: src, title: 'T', kind: 'series'), VersionStats(chapters: n, language: lang));
    final copies = [v('en', 300, 'en'), v('es', 200, 'es-419'), v('unknown', 250, '')];
    expect(rankVersions(copies, const VersionRanking(languages: {'es'})).map((c) => c.$1.source), ['es', 'unknown', 'en']);
    expect(rankVersions(copies, const VersionRanking(languages: {'es'}), languagesOf: (_) => ['es']).map((c) => c.$1.source), ['unknown', 'es', 'en']);
    expect(rankVersions(copies, const VersionRanking()).first.$1.source, 'en');
  });

  test('a title\'s copies make a row per language: yours first, then what was searched, then the most copies', () {
    Gallery c(String src, String title) => Gallery(source: src, id: src, title: title, kind: 'series');
    final langs = {'en1': {'en'}, 'en2': {'en'}, 'es1': {'es'}, 'es2': {'es'}, 'es3': {'es'}, 'es4': {'es'}, 'fr': {'fr'}, 'multi': {'en', 'ru'}};
    final gr = VersionGroup([c('es1', 'Guía'), c('es2', 'Guía'), c('es3', 'Guía'), c('es4', 'Guía'), c('en1', 'The Guide'), c('en2', 'The Guide'), c('fr', 'Le Guide'), c('multi', 'The Guide'), c('unknown', 'The Guide')]);
    List<String> rows({List<String> mine = const [], String query = ''}) =>
        [for (final r in languageRows(gr, (g) => langs[g.source], mine: mine, query: query)) '${r.language}: ${[for (final g in r.group.copies) g.source].join(' ')}'];
    expect(rows(query: 'The Guide'), ['en: en1 en2 multi unknown', 'es: es1 es2 es3 es4'], reason: 'one copy in French or Russian is nothing to choose from');
    expect(rows(), ['es: es1 es2 es3 es4 unknown', 'en: en1 en2 multi'], reason: 'most copies first');
    expect(rows(mine: ['fr', 'en'], query: 'Guía').map((r) => r.split(':').first), ['en', 'es'], reason: 'French has one copy; English is yours');
    expect(languageRows(VersionGroup([c('a', 'T'), c('b', 'T')]), (_) => null).single.language, '', reason: 'no copy says');
  });

  test("a copy's chapter languages are kept while its chapter list stays the same, and read again for a new one", () async {
    final dir = await Directory.systemTemp.createTemp('hon-langs');
    addTearDown(() => dir.delete(recursive: true));
    app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
    final loader = CopyLoader(app.copies);
    addTearDown(loader.dispose);
    final g = Gallery(source: 'a', id: '1', title: 'Solo Leveling', kind: 'series', chapters: [
      const Chapter(id: '1', title: '', number: 1, language: 'es-419'),
      const Chapter(id: '2', title: '', number: 2, language: 'EN'),
    ]);
    loader.fetched[g.key] = g;
    expect(loader.languagesOf(g), {'es', 'en'});
    expect(identical(loader.languagesOf(g), loader.languagesOf(g)), isTrue);
    // A series page that comes in parts gets a longer list once the rest is in.
    g.chapters = [...g.chapters, const Chapter(id: '3', title: '', number: 3, language: 'ru')];
    expect(loader.languagesOf(g), {'es', 'en', 'ru'});
  });

  test('the same edition words in another order are the same edition', () {
    Gallery c(String src, String title) => Gallery(source: src, id: src, title: title, kind: 'series');
    expect(CopyFacts(c('a', 'Solo Leveling Novel Colored')).kind, CopyFacts(c('b', 'Solo Leveling Colored Novel')).kind);
  });

  test('the grouping isolate keeps the copies it was sent: answers that reuse, drop and add copies group as on the spot', () async {
    final waits = <Completer<void>>[];
    final grouping = VersionGrouping(changed: () {
      for (final w in waits) {
        if (!w.isCompleted) w.complete();
      }
    });
    addTearDown(grouping.dispose);
    Future<void> settle(Map<String, List<Gallery>> results) async {
      final w = Completer<void>();
      waits.add(w);
      grouping.update(bySource(results), const {});
      await w.future.timeout(const Duration(seconds: 10));
    }

    final solo = series('a', 'Solo Leveling'), other = series('a', 'Other'), only = series('b', 'Na Honjaman Level Up', alt: 'Solo Leveling');
    final steps = [
      {'a': [solo, other]},
      {'a': [solo, other], 'b': [only]},
      {'b': [only], 'c': [series('c', 'Other'), series('c', 'Solo Leveling')]},
      {'a': [other], 'b': [only, series('b', 'Other')], 'd': [series('d', 'Solo Leveling')]},
    ];
    for (final r in steps) {
      await settle(r);
      List<Set<String>> keys(List<VersionGroup> gs) => [for (final g in gs) {for (final c in g.copies) c.key}];
      expect(keys(grouping.groups), keys(groupVersions(r)));
    }
    expect([for (final g in grouping.groups) g.copies.map((c) => c.source).toSet()], unorderedEquals([
      {'a', 'b'},
      {'b', 'd'},
    ]));
  });

  test('other sources are searched for copies a few at a time, as many as Settings says', () async {
    final dir = await Directory.systemTemp.createTemp('hon-others');
    addTearDown(() => dir.delete(recursive: true));
    app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
    final held = <Completer<void>>[];
    HeldSource.running = 0;
    HeldSource.most = 0;
    app.sources.clear();
    for (var i = 0; i < 9; i++) {
      app.sources['s$i'] = HeldSource('s$i', held);
    }
    app.settings.set('search.parallel', 2.0);
    final loader = CopyLoader(app.copies);
    addTearDown(loader.dispose);
    final search = NameSearch.title(app.copies, loader, Gallery(source: 'mine', id: 'x', title: 'Some title'), changed: () {})..askAll(app.sources.values);
    await pumpEventQueue();
    expect(held.length, 2);
    while (held.any((c) => !c.isCompleted)) {
      for (final c in [...held.where((c) => !c.isCompleted)]) {
        c.complete();
      }
      await pumpEventQueue();
    }
    await search.done;
    expect(search.results.length, 9, reason: 'each source searched');
    expect(HeldSource.most, 2);
  });

  group('probing pages', () {
    late HttpServer server;
    late Directory dir;
    setUp(() async {
      HttpOverrides.global = null;
      dir = await Directory.systemTemp.createTemp('hon-versions');
      app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
      server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((r) async {
        final w = int.tryParse(r.uri.pathSegments.first);
        if (w == null) {
          r.response.statusCode = 404;
        } else {
          r.response.headers.contentType = ContentType('image', 'png');
          r.response.add(img.encodePng(img.Image(width: w, height: w * 3)));
        }
        await r.response.close();
      });
    });
    tearDown(() async {
      await server.close(force: true);
      await app.flush();
      dir.deleteSync(recursive: true);
    });

    test('reads the shorter side of a page; a page that fails twice is broken', () async {
      final ok = PageSource('ok', 'http://127.0.0.1:${server.port}/900'), bad = PageSource('bad', 'http://127.0.0.1:${server.port}/x');
      final g = series('ok', 'T', numbers: [1, 2]);
      expect(await app.copies.probePages(ok, g), (px: 900, broken: false, slow: false));
      expect(ok.asked, ['c2.0#10'], reason: 'the latest chapter, a middle page');
      expect((await app.copies.probePages(bad, series('bad', 'T', numbers: [1]))).broken, isTrue);
      expect(bad.asked, ['c1.0#10', 'c1.0#0']);
    });
  });

  testWidgets('an all-sources search names the most complete copy of a title several sources have', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.settings.set('versions.quality', false); // pages go through the disk cache: probed in a plain test below
    final a = app.sources['a'] = SeriesSource('a', 'Alpha', [series('a', 'Solo Leveling', numbers: upTo(80))]);
    final b = app.sources['b'] = SeriesSource('b', 'Beta', [series('b', 'Solo Leveling (Official)', numbers: upTo(120, skip: {7}))]);
    app.sources['c'] = SeriesSource('c', 'Gamma', [series('c', 'Something else', numbers: upTo(3))]);
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'solo')))));
    await t.pumpAndSettle();
    expect(a.details, ['solo-leveling']);
    expect(b.details, ['solo-leveling-(official)']);
    expect(find.text('Best versions'), findsOneWidget);
    expect(find.textContaining('Beta · 119 chapters · up to 120 · 1 missing', findRichText: true), findsOneWidget);
    expect(find.textContaining('Alpha · 80 chapters', findRichText: true), findsNothing, reason: 'the others fold away');
    await t.tap(find.text('+1'));
    await t.pumpAndSettle();
    expect(find.textContaining('Alpha · 80 chapters · no gaps', findRichText: true), findsOneWidget);
    expect(find.textContaining('Gamma ·', findRichText: true), findsNothing, reason: 'one source only: nothing to compare');

    app.settings.set('versions.show', false);
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'solo')))));
    await t.pumpAndSettle();
    expect(find.text('Best versions'), findsNothing);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('another language\'s copies get their own row: the first row\'s best is in the language searched', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.settings.set('versions.quality', false);
    Gallery es(String src, int n) => series(src, 'Solo Leveling: subiendo de nivel solo', alt: 'Solo Leveling', numbers: upTo(n), lang: 'es-419');
    app.sources['c'] = SeriesSource('c', 'Gamma', [es('c', 150)]);
    app.sources['d'] = SeriesSource('d', 'Delta', [es('d', 90)]);
    app.sources['a'] = SeriesSource('a', 'Alpha', [series('a', 'Solo Leveling', numbers: upTo(100))]);
    app.sources['b'] = SeriesSource('b', 'Beta', [series('b', 'Solo Leveling', numbers: upTo(120))]);
    final many = series('e', 'Solo Leveling', numbers: upTo(50))
      ..chapters.addAll([for (var i = 1; i <= 140; i++) Chapter(id: 'ru$i', title: '', number: i.toDouble(), language: 'ru')]);
    app.sources['e'] = SeriesSource('e', 'Epsilon', [many]);
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'Solo Leveling')))));
    await t.pumpAndSettle();
    final rows = find.textContaining(RegExp(r'^(Alpha|Beta|Gamma|Delta|Epsilon) · \d+ chapters'), findRichText: true);
    expect(rows.evaluate().map((e) => (e.widget as RichText).text.toPlainText().split(' · ').take(2).join(' · ')).toList(), ['Beta · 120 chapters', 'Gamma · 150 chapters']);
    expect(find.text('+2'), findsOneWidget, reason: 'Alpha and Epsilon');
    expect(find.text('+1'), findsOneWidget, reason: 'Delta');
    await t.tap(find.text('+2'));
    await t.pumpAndSettle();
    expect(find.textContaining('Epsilon · 50 chapters · no gaps · EN', findRichText: true), findsOneWidget, reason: 'its Russian chapters count in no English row');
    expect(find.textContaining('Delta ·', findRichText: true), findsNothing);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a slow source doesn\'t hold up the rest: its copy joins when it comes; a second search asks no source again', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.settings.set('versions.quality', false);
    final a = app.sources['a'] = SeriesSource('a', 'Alpha', [series('a', 'Solo Leveling', numbers: upTo(80))]);
    final b = app.sources['b'] = SeriesSource('b', 'Beta', [series('b', 'Solo Leveling', numbers: upTo(120))]);
    final slow = app.sources['c'] = SlowSource('c', 'Gamma', [series('c', 'Solo Leveling', numbers: upTo(200))]);
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'solo')))));
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('Beta · 120 chapters', findRichText: true), findsOneWidget, reason: 'shown before Gamma answers');
    expect(find.byTooltip('2 other sources · 1 still loading'), findsOneWidget);
    expect(_strip('Sources in: 2 of 3'), findsOneWidget);
    await t.tap(find.text('+2'));
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Loading…'), findsOneWidget);

    slow.gate.complete();
    await t.pumpAndSettle();
    expect(find.textContaining('Gamma · 200 chapters', findRichText: true), findsOneWidget, reason: 'now the best');
    expect(find.text('Loading…'), findsNothing);
    expect(find.byTooltip('2 other sources'), findsOneWidget);
    expect(_strip('Sources in: 3 of 3'), findsOneWidget);

    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'solo')))));
    await t.pumpAndSettle();
    expect(find.textContaining('Gamma · 200 chapters', findRichText: true), findsOneWidget);
    expect((a.details.length, b.details.length, slow.details.length), (1, 1, 1), reason: 'series pages from minutes ago are reused');
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a title\'s row is there before any of its copies has loaded', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.settings.set('versions.quality', false);
    final slow = [
      for (final (id, n) in [('a', 80), ('b', 120)]) SlowSource(id, id.toUpperCase(), [series(id, 'Solo Leveling', numbers: upTo(n))]),
    ];
    for (final s in slow) {
      app.sources[s.id] = s;
    }
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'solo')))));
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.descendant(of: find.byType(CopyRow), matching: find.text('Solo Leveling')), findsOneWidget);
    expect(find.text('Comparing…'), findsOneWidget);
    expect(_strip('Sources in: 0 of 2'), findsOneWidget);
    for (final s in slow) {
      s.gate.complete();
    }
    await t.pumpAndSettle();
    expect(find.textContaining('B · 120 chapters', findRichText: true), findsOneWidget);
    expect(find.text('Comparing…'), findsNothing);
    expect(_strip('Sources in: 2 of 2'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("opening one Best versions row rebuilds that row alone, not the other titles' rows or the sources' cards", (t) async {
    await start(t, layout: 'touch', size: const Size(390, 2000), style: 'material');
    app.settings.set('versions.quality', false);
    app.settings.set('versions.byLanguage', false);
    for (final id in ['a', 'b', 'c']) {
      app.sources[id] = SeriesSource(id, id.toUpperCase(), [series(id, 'Solo Leveling', numbers: upTo(10)), series(id, 'Omniscient Reader', numbers: upTo(5))]);
    }
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'x')))));
    await t.pumpAndSettle();
    expect(find.text('Solo Leveling'), findsWidgets);
    expect(find.text('Omniscient Reader'), findsWidgets);
    final built = <String>[];
    debugOnRebuildDirtyWidget = (e, _) {
      if (e.widget case CopyRow(:final gallery)) built.add('row ${gallery.title}');
      if (e.widget case GalleryCard(:final gallery)) built.add('card ${gallery.title}');
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    final solo = find.ancestor(of: find.text('Solo Leveling').first, matching: find.byType(CopyRow));
    await t.tap(find.descendant(of: find.ancestor(of: solo, matching: find.byType(Column)).first, matching: find.textContaining('+')));
    await t.pumpAndSettle();
    expect(find.textContaining('B · 10 chapters', findRichText: true), findsOneWidget, reason: 'the row opened');
    expect(built.where((b) => !b.contains('Solo Leveling')), isEmpty, reason: '$built');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('“Not the same title” keeps a copy apart, with Undo, and Settings joins them again', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.settings.set('versions.quality', false);
    app.sources['a'] = SeriesSource('a', 'Alpha', [series('a', 'Solo Leveling', numbers: upTo(80))]);
    app.sources['b'] = SeriesSource('b', 'Beta', [series('b', 'Solo Leveling', numbers: upTo(10))]);
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'solo')))));
    await t.pumpAndSettle();
    await t.longPress(find.textContaining('Alpha · 80 chapters', findRichText: true));
    await t.pumpAndSettle();
    await t.tap(find.text('Not the same title'));
    await t.pumpAndSettle();
    expect(find.text('Best versions'), findsNothing);
    expect(app.settings.versionsApart, {'a:solo-leveling|b:solo-leveling'});
    await t.tap(find.text('Undo'));
    await t.pumpAndSettle();
    expect(find.text('Best versions'), findsOneWidget);
    expect(app.settings.versionsApart, isEmpty);
    // The search would start comparing page quality again, which Search's defaults turn on.
    await t.pumpWidget(const SizedBox());

    app.settings.versionsApart = {'a:solo-leveling|b:solo-leveling'};
    app.settings.resetGroup('Search');
    expect(app.settings.versionsApart, isEmpty, reason: 'resetting Search joins them too');
  });

  testWidgets('copies named differently in search results group by the alternative titles on their series pages', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.settings.set('versions.quality', false);
    app.settings.set('versions.byLanguage', false); // English and Spanish copies: the grouping across names is what's checked
    app.sources['wc'] = SiteLike('wc', 'Weeb Central', [
      series('wc', "So I'm a Spider, So What", alt: 'Kumo Desu ga, Nani ka?', numbers: upTo(131)),
      series('wc', "So I'm a Spider, So What - The Daily Lives of the Kumoko Sisters", alt: 'Kumo Desu ga Nani ka? Daily Life of the Four Spider Sisters', numbers: upTo(102)),
    ]);
    app.sources['lc'] = SiteLike('lc', 'LeerCapitulo', [
      series('lc', 'Kumo Desu ga, Nani ka?', numbers: upTo(170), lang: 'es'),
      series('lc', 'Kumo Desu ga, Nani ka? Daily Life of the Four Spider Sisters', numbers: upTo(101), lang: 'es'),
    ]);
    app.sources['at'] = SiteLike('at', 'Atsumaru', [
      series('at', 'So I’m a Spider, So What?: The Daily Lives of the Kumoko Sisters', alt: 'Kumo Desu ga, Nani ka?: Daily Life of the Four Spider Sisters', numbers: upTo(102)),
    ]);
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'kumo desu ga nani ka')))));
    await t.pumpAndSettle();
    expect(find.textContaining('LeerCapitulo · 170 chapters', findRichText: true), findsOneWidget);
    await t.tap(find.text('+1'));
    await t.pumpAndSettle();
    expect(find.textContaining('Weeb Central · 131 chapters', findRichText: true), findsOneWidget, reason: 'the main series, not the spin-off');
    expect(find.text('+2'), findsOneWidget, reason: 'the spin-off: its own group of three');
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('“invincible at the start”: three sites, three names, one title', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.settings.set('versions.quality', false);
    app.settings.set('versions.byLanguage', false); // English and Spanish copies: the grouping across names is what's checked
    app.sources['wt'] = SiteLike('wt', 'WebtoonClub', [series('wt', 'Invincible at the Start', alt: 'Already Invincible at the Beginning', numbers: upTo(121))]);
    app.sources['ms'] = SiteLike('ms', 'ManhwaShot', [series('ms', 'Invencible desde el principio', alt: 'Invincible at the Start', numbers: upTo(122), lang: 'es')]);
    app.sources['mb'] = SiteLike('mb', 'Manga Ball', [series('mb', 'Off to an Invincible Start', alt: 'Already Invincible at the Beginning', numbers: upTo(172))], loose: true);
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'invincible at the start')))));
    await t.pumpAndSettle();
    expect(find.text('Best versions'), findsOneWidget);
    expect(find.textContaining('Manga Ball · 172 chapters', findRichText: true), findsOneWidget);
    expect(find.text('+2'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Compare sources also searches the alternative title where the main one finds nothing', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.settings.set('versions.quality', false);
    final mine = series('wc', "So I'm a Spider, So What", alt: 'Kumo Desu ga, Nani ka?', numbers: upTo(131));
    app.sources['wc'] = SiteLike('wc', 'Weeb Central', [mine]);
    final lc = app.sources['lc'] = SiteLike('lc', 'LeerCapitulo', [series('lc', 'Kumo Desu ga, Nani ka?', numbers: upTo(170))]);
    app.shelf.add(mine);
    await t.pumpWidget(MaterialApp(home: VersionsScreen(Gallery(source: 'wc', id: mine.id, title: mine.title, kind: 'series'))));
    await t.pumpAndSettle();
    expect(lc.searched, ["So I'm a Spider, So What", 'Kumo Desu ga, Nani ka?']);
    expect(find.text('Move here'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  // Under the reader, every series page that came in rebuilt the whole list: the reader's
  // first seconds lagged until the last source answered.
  testWidgets('series pages that come in while the search is covered rebuild it only once it shows', (t) async {
    final gate = Completer<void>();
    await t.runAsync(() async {
      final d = await Directory.systemTemp.createTemp();
      addTearDown(() => d.deleteSync(recursive: true));
      app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
    });
    app.settings.set('theme.animations', false);
    for (final id in ['a', 'b']) {
      app.sources[id] = GatedSeries(id, gate);
    }
    final nav = GlobalKey<NavigatorState>();
    await t.pumpWidget(MaterialApp(navigatorKey: nav, home: Scaffold(body: AllSourcesResults(SearchQuery(text: 'Kumo desu ga')))));
    await t.pump(const Duration(milliseconds: 200));
    expect(find.text('Comparing sources…'), findsWidgets);

    unawaited(nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const ColoredBox(color: Colors.black))));
    await t.pumpAndSettle();
    gate.complete();
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await t.pump();
    expect(find.text('Comparing sources…', skipOffstage: false), findsWidgets, reason: 'not rebuilt while covered');

    nav.currentState!.pop();
    await t.pumpAndSettle();
    expect(find.text('Comparing sources…'), findsNothing, reason: 'brought up to date once it shows');
    await t.pumpWidget(const SizedBox());
  });
}
