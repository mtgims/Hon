import 'dart:convert';

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/core/catalogue.dart';
import 'package:hon/core/catalogue_session.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/work.dart';

import 'support/fake_catalogue.dart';

final api = Uri.parse('https://api.example.test');
final releasesApi = Uri.parse('https://releases.example.test');

List<FakeTitle> titles(int n, {int from = 1}) => [for (var i = from; i < from + n; i++) FakeTitle(i, 'Title $i')];

MangaBaka bakaFor(List<FakeTitle> all, {FakeFetch? fetch, Map<int, List<int>>? releases, int releasePages = 1}) {
  final byMu = {for (final t in all) if (t.mu != 0) t.muId: t};
  return MangaBaka(
    (fetch ??
        FakeFetch((uri, body) {
          if (uri.path == '/v1/series/search') {
            return mbSearch(all, int.parse(uri.queryParameters['page']!), int.parse(uri.queryParameters['limit']!));
          }
          if (uri.path.startsWith('/v1/source/manga-updates/')) return mbSource(byMu[uri.pathSegments.last]);
          if (uri.path.startsWith('/v1/series/')) {
            final id = int.parse(uri.pathSegments[2]);
            final t = all.where((t) => t.id == id).firstOrNull;
            return t == null ? null : {'status': 200, 'data': mbSeries(t)};
          }
          if (uri.path == '/v1/releases/search') {
            final page = (body as Map)['page'] as int;
            return muReleases(releases?[page] ?? const [], page, per: 100, total: releasePages * 100);
          }
          return null;
        })).call,
    api: api,
    releasesApi: releasesApi,
    away: false,
    now: () => DateTime(2026, 12, 20),
  );
}

void main() {
  group('a MangaBaka series', () {
    test("a title's English name is the official one, else the primary; none when the main name already is English", () {
    final romanized = CatalogueTitle.fromMangaBaka(mbSeries(const FakeTitle(1, 'Heungmakgaga Hwanggeum Jikjangida',
        english: "The Dream Job Is in the Villain's House", fanEnglish: 'The Black Market Is a Golden Workplace')))!;
    expect(romanized.title, 'Heungmakgaga Hwanggeum Jikjangida');
    expect(romanized.english, "The Dream Job Is in the Villain's House");
    expect(romanized.seed.title, "The Dream Job Is in the Villain's House", reason: 'copies are looked for by it first');
    expect([for (final n in romanized.seed.names) n.title], contains('Heungmakgaga Hwanggeum Jikjangida'));
    expect(CatalogueTitle.fromJson(jsonDecode(jsonEncode(romanized.toJson())))!.english, romanized.english);

    final primaryOnly = CatalogueTitle.fromMangaBaka({
      ...mbSeries(const FakeTitle(2, 'Mengzhong Youhun')),
      'titles': [
        {'language': 'ko-Latn', 'traits': ['native'], 'title': 'Mengzhong Youhun', 'is_primary': true},
        {'language': 'en', 'traits': <String>[], 'title': 'A Soul Adrift in Dreams', 'is_primary': false},
        {'language': 'en', 'traits': <String>[], 'title': 'A Wandering Soul in a Dream', 'is_primary': true},
      ],
    })!;
    expect(primaryOnly.english, 'A Wandering Soul in a Dream');

    expect(CatalogueTitle.fromMangaBaka(mbSeries(const FakeTitle(3, 'Lookism: Prison Wars')))!.english, '');
    final fansOnly = CatalogueTitle.fromMangaBaka({
      ...mbSeries(const FakeTitle(4, 'New Turn')),
      'titles': [
        {'language': 'en', 'traits': <String>[], 'title': 'A fan name', 'is_primary': false},
      ],
    })!;
    expect(fansOnly.english, '', reason: 'nothing marks it as the name to show');
  });

  test('keeps every name once, the main one first, with its language', () {
      final t = CatalogueTitle.fromMangaBaka(mbSeries(const FakeTitle(7, 'The Glass Tower',
          other: {'ko': '유리탑', 'ko-Latn': 'Yuri Tap', 'es': 'La torre de cristal'}, mu: 53919369982)))!;
      expect(t.title, 'The Glass Tower');
      expect([for (final n in t.names) n.title], ['The Glass Tower', '유리탑', 'Yuri Tap', 'La torre de cristal']);
      expect([for (final n in t.names) n.lang], ['', 'ko', 'ko-ro', 'es']);
      expect(t.mangaUpdates, 'orq785a');
      expect(t.chapters, '40');
      expect(t.key, 'mangabaka:7');
    });

    test('merged into another is left out', () {
      expect(CatalogueTitle.fromMangaBaka(mbSeries(const FakeTitle(7, 'Old', state: 'merged'))), isNull);
    });

    test('cover at the smallest width at least as wide, as JPEG', () {
      final t = CatalogueTitle.fromMangaBaka(mbSeries(const FakeTitle(7, 'X')))!;
      expect(t.coverAt(300), 'https://cdn.example.test/cover/w360/7.jpg');
      expect(t.coverAt(120), 'https://cdn.example.test/cover/w120/7.jpg');
      expect(t.coverAt(4000), 'https://cdn.example.test/cover/w960/7.jpg');
    });

    test('as a series, carries genres, type, rating and people as tags for the rules', () {
      final t = CatalogueTitle.fromMangaBaka(
          mbSeries(const FakeTitle(7, 'X', genres: ['martial_arts'], rating: 'erotica', authors: ['Kim Doyun'])))!;
      expect(t.gallery.source, catalogueSource);
      expect(t.gallery.isSeries, isTrue);
      expect([for (final x in t.gallery.tags) x.key],
          containsAll(['genre:martial arts', 'category:manhwa', 'rating:erotica', 'author:Kim Doyun']));
      expect(t.seed.tags.where((x) => x.ns == 'author'), isEmpty);
    });

    test('goes into the cache and comes back the same', () {
      final t = CatalogueTitle.fromMangaBaka(mbSeries(const FakeTitle(7, 'X', other: {'ko': '엑스'}, mu: 1234)))!;
      final back = CatalogueTitle.fromJson(t.toJson())!;
      expect(back.toJson(), t.toJson());
    });
  });

  group('a catalogue view', () {
    test('asks MangaBaka for manga, manhwa and manhua unless the user narrows it', () {
      final u = const CatalogueQuery(sort: CatalogueSort.popular).searchUri(api, 2, 50);
      expect(u.queryParametersAll['type'], ['manga', 'manhwa', 'manhua']);
      expect(u.queryParameters['sort_by'], 'popularity_asc');
      expect(u.queryParameters['page'], '2');
      final narrowed = const CatalogueQuery(types: {'manhua'}, genres: {'romance', 'comedy'}).searchUri(api, 1, 50);
      expect(narrowed.queryParametersAll['type'], ['manhua']);
      expect(narrowed.queryParametersAll['genre'], unorderedEquals(['romance', 'comedy']));
    });

    test('new series leave out those announced for later', () {
      final u = const CatalogueQuery(sort: CatalogueSort.newSeries).searchUri(api, 1, 50, today: DateTime(2026, 12, 20));
      expect(u.queryParameters['sort_by'], 'published_start_date_desc');
      expect(u.queryParameters['published_start_date_upper'], '2026-12-20');
    });

    test('a saved view comes back the same', () {
      const q = CatalogueQuery(sort: CatalogueSort.az, types: {'manga'}, genresNot: {'horror'}, yearFrom: 2010);
      expect(CatalogueQuery.fromJson(q.toJson()), q);
    });
  });

  group('the session', () {
    late Settings settings;
    setUp(() => settings = Settings());

    test('adds a page at a time, keeping the titles already shown', () async {
      final s = CatalogueSession(bakaFor(titles(120)), const CatalogueQuery(), settings: settings);
      var told = 0;
      s.part(CatalogueSession.countPart).addListener(() => told++);
      await s.more();
      expect(s.count, 50);
      final first = s.at(0);
      final toldAfterFirst = told;
      await s.more();
      expect(s.count, 100);
      expect(identical(s.at(0), first), isTrue);
      expect(told - toldAfterFirst, 1);
      await s.more();
      expect(s.count, 120);
      expect(s.end, isTrue);
      expect(s.limited, isFalse);
      s.dispose();
    });

    test('stops where the catalogue stops letting a view go, and says so', () async {
      final baka = bakaFor(titles(12100));
      final s = CatalogueSession(baka, const CatalogueQuery(), settings: settings);
      for (var i = 0; i < 240 && !s.end; i++) {
        await s.more();
      }
      expect(s.count, 12000);
      expect(s.end, isTrue);
      expect(s.limited, isTrue);
      s.dispose();
    });

    test("hides what the user's rules hide, and blurs what they blur", () async {
      settings.rules = [
        BlRule(field: BlField.tag, pattern: 'horror', sources: {catalogueSource}),
        BlRule(field: BlField.tag, pattern: 'romance', action: BlAction.blur),
      ];
      final all = [
        const FakeTitle(1, 'A', genres: ['horror']),
        const FakeTitle(2, 'B', genres: ['romance']),
        const FakeTitle(3, 'C'),
      ];
      final s = CatalogueSession(bakaFor(all), const CatalogueQuery(), settings: settings);
      await s.more();
      expect([for (var i = 0; i < s.count; i++) s.at(i).id], [2, 3]);
      expect(s.hidden, 1);
      expect(s.verdictOf(s.at(0)), BlAction.blur);
      settings.rules = [];
      expect(s.count, 3);
      expect(s.hidden, 0);
      s.dispose();
    });

    test('shows everything when the user has no rules', () async {
      final all = [const FakeTitle(1, 'A', genres: ['hentai'], rating: 'pornographic'), const FakeTitle(2, 'B')];
      final s = CatalogueSession(bakaFor(all), const CatalogueQuery(), settings: settings);
      await s.more();
      expect(s.count, 2);
      s.dispose();
    });

    test('latest updates: each title once, newest release first, as the view narrows', () async {
      final all = [
        const FakeTitle(11, 'Eleven', mu: 1001),
        const FakeTitle(12, 'Twelve', mu: 1002, type: 'manga'),
        const FakeTitle(13, 'Thirteen', mu: 1003),
      ];
      final baka = bakaFor(all, releases: {
        1: [1003, 1001, 1003, 1002, 999],
      });
      final s = CatalogueSession(baka, const CatalogueQuery(sort: CatalogueSort.latestUpdates, types: {'manhwa'}),
          settings: settings);
      await s.more();
      expect([for (var i = 0; i < s.count; i++) s.at(i).title], ['Thirteen', 'Eleven']);
      expect(s.end, isTrue);
      s.dispose();
    });

    test('a page that fails says why, and Retry asks for it again', () async {
      var fail = true;
      final inner = bakaFor(titles(60));
      final s = CatalogueSession(
          _Failing(inner, () => fail), const CatalogueQuery(), settings: settings);
      await s.more();
      expect(s.error, isNotNull);
      expect(s.count, 0);
      fail = false;
      await s.retry();
      expect(s.error, isNull);
      expect(s.count, 50);
      s.dispose();
    });

    test('closed while a page is on its way, it adds nothing', () async {
      final wait = Completer<void>();
      final s = CatalogueSession(_Held(bakaFor(titles(10)), wait.future), const CatalogueQuery(), settings: settings);
      final going = s.more();
      s.dispose();
      wait.complete();
      await going;
      expect(s.count, 0);
    });
  });

  group('MangaUpdates releases', () {
    test('give MangaBaka ids in base 36, each once', () async {
      final baka = bakaFor(const [], releases: {
        1: [53919369982, 53919369982, 12489102773],
      });
      final r = await baka.releases(1);
      expect(r.ids, ['orq785a', '5qjotdh']);
      expect(r.more, isFalse);
    });
  });

  group('the day cache', () {
    late Directory dir;
    final caches = <DayCache>[];
    setUp(() async => dir = await Directory.systemTemp.createTemp('hon_catalogue'));
    tearDown(() async {
      // Answers go to disk in the background: the folder goes once they're written.
      for (final c in caches) {
        await c.settled();
      }
      caches.clear();
      await dir.delete(recursive: true);
    });

    test('answers again from disk for a day, then asks the site', () async {
      var now = DateTime.now();
      final cache = DayCache(dir, now: () => now);
      caches.add(cache);
      final fetch = FakeFetch((uri, body) => mbSearch(titles(3), 1, 50));
      MangaBaka baka() => MangaBaka(fetch.call, cache: cache, api: api, away: false);
      await baka().page(const CatalogueQuery(), 1);
      await baka().page(const CatalogueQuery(), 1);
      expect(fetch.asked, hasLength(1));
      now = now.add(const Duration(days: 1, minutes: 1));
      await baka().page(const CatalogueQuery(), 1);
      expect(fetch.asked, hasLength(2));
    });

    test('a damaged file is asked for again', () async {
      final cache = DayCache(dir);
      caches.add(cache);
      final fetch = FakeFetch((uri, body) => mbSearch(titles(3), 1, 50));
      final baka = MangaBaka(fetch.call, cache: cache, api: api, away: false);
      final uri = const CatalogueQuery().searchUri(api, 1, MangaBaka.pageSize);
      await cache.put('$uri', Uint8List.fromList([1, 2, 3]));
      expect((await baka.page(const CatalogueQuery(), 1)).items, hasLength(3));
      expect(fetch.asked, hasLength(1));
    });
  });

  test('a title added from the catalogue remembers which one it was', () {
    final g = Gallery(source: 'src', id: '1', title: 'X', kind: 'series', catalogue: 'mangabaka:7');
    expect(Gallery.fromJson(g.toJson()).catalogue, 'mangabaka:7');
    expect(g.chapterOf(const Chapter(id: 'c1', title: '')).catalogue, 'mangabaka:7');
    expect(Gallery.fromJson({'source': 'src', 'id': '1', 'title': 'X'}).catalogue, '');
  });
}

class _Failing implements Catalogue {
  _Failing(this.inner, this.fail);
  final Catalogue inner;
  final bool Function() fail;
  @override
  int get depth => inner.depth;
  @override
  Future<CataloguePage> page(CatalogueQuery q, int page, {Stop? stop}) =>
      fail() ? Future.error(Exception('api.example.test: HTTP 503')) : inner.page(q, page, stop: stop);
  @override
  Future<CatalogueTitle?> title(int id, {Stop? stop}) => inner.title(id, stop: stop);
  @override
  Future<List<CatalogueTitle>> similar(int id, {Stop? stop}) => inner.similar(id, stop: stop);
  @override
  Future<CatalogueTitle?> byMangaUpdates(String id, {Stop? stop}) => inner.byMangaUpdates(id, stop: stop);
  @override
  Future<({List<String> ids, bool more})> releases(int page, {Stop? stop}) => inner.releases(page, stop: stop);
}

class _Held extends _Failing {
  _Held(Catalogue inner, this.wait) : super(inner, () => false);
  final Future<void> wait;
  @override
  Future<CataloguePage> page(CatalogueQuery q, int page, {Stop? stop}) async {
    await wait;
    return inner.page(q, page, stop: stop);
  }
}
