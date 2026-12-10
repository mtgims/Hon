import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/ui/best_versions.dart';
import 'package:image/image.dart' as img;
import 'package:hon/core/chapter_filter.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/versions.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/search_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' show start;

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
  Future<ResultPage> search(SearchQuery q, {String? cursor}) async =>
      ResultPage([for (final g in full) Gallery(source: g.source, id: g.id, title: g.title, titleAlt: g.titleAlt, kind: g.kind)]);
  @override
  Future<Gallery> detail(Gallery g) async {
    details.add(g.id);
    return full.firstWhere((f) => f.id == g.id);
  }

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

void main() {
  test('titles match across punctuation, accents, brackets and alternative titles', () {
    expect(titleKey('Solo Leveling (Official)'), titleKey('solo-leveling'));
    expect(titleKey('Pokémon: Adventures'), titleKey('pokemon adventures'));
    expect(titleKey('[Group] '), 'group', reason: 'all brackets: kept');
    final groups = groupVersions({
      'a': [series('a', 'Solo Leveling'), series('a', 'Other')],
      'b': [series('b', 'Na Honjaman Level Up', alt: 'Only I Level Up; Solo Leveling')],
      'c': [series('c', 'Unrelated')],
    });
    expect(groups.map((g) => g.copies.map((c) => c.source)), [
      ['a', 'b']
    ]);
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
      expect(await probePages(ok, g), (px: 900, broken: false, slow: false));
      expect(ok.asked, ['c2.0#10'], reason: 'the latest chapter, a middle page');
      expect((await probePages(bad, series('bad', 'T', numbers: [1]))).broken, isTrue);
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

    app.settings.versionsApart = {'a:solo-leveling|b:solo-leveling'};
    app.settings.resetGroup('Search');
    expect(app.settings.versionsApart, isEmpty, reason: 'resetting Search joins them too');
    await t.pumpWidget(const SizedBox());
  });
}
