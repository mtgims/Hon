import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:extension_engine/ed25519.dart';
import 'package:extension_engine/extension_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/work.dart';
import 'package:hon/core/unscramble.dart';
import 'package:image/image.dart' as img;
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/store.dart';
import 'package:hon/extensions/answer_reader.dart';
import 'package:hon/extensions/extension_source.dart';
import 'package:hon/extensions/extensions.dart';
import 'package:hon/extensions/update_notices.dart';
import 'package:hon/extensions/protocol.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/extensions_screen.dart' show checkTimes;
import 'package:hon/extensions/web_pages.dart';

import 'fake_web_pages.dart';

// A made-up site served from loopback, and an extension for it written to the protocol.

late HttpServer server;
late String base;
final favorites = <String, String>{}; // id -> folder
var lateHits = 0;

Future<void> serve(HttpRequest r) async {
  final res = r.response..headers.contentType = ContentType.json;
  final q = r.uri.queryParameters;
  switch (r.uri.path) {
    case '/api/late':
      lateHits++;
      res.write('{"results":[]}');
    case '/guarded':
      // Cloudflare-style: the clearance cookie, from the browser that got it.
      if (r.cookies.any((c) => c.name == 'cf_clearance') && r.headers.value('user-agent') == 'Browser/1') {
        res.write(jsonEncode('through'));
      } else {
        res
          ..statusCode = 403
          ..headers.set('cf-mitigated', 'challenge');
      }
    case '/api/search':
      final page = int.parse(q['page'] ?? '1');
      res.write(jsonEncode({
        'results': [
          for (var i = 0; i < 3; i++)
            {'id': page * 10 + i, 'name': 'Work ${page * 10 + i} ${q['q']}', 'pages': (i + 1) * 10, 'tags': ['artist:a$i', 'color']},
        ],
        'more': page < 2,
      }));
    case '/api/work':
      final id = q['id']!;
      if (id == '404') {
        res.statusCode = 404;
        break;
      }
      res.write(jsonEncode({'id': int.parse(id), 'name': 'Work $id', 'pages': 3, 'tags': ['language:english'], 'posted': 1700000000}));
    case '/api/fav':
      if (r.method == 'POST') {
        final b = jsonDecode(await utf8.decodeStream(r)) as Map;
        b['on'] == true ? favorites['${b['id']}'] = '${b['folder'] ?? ''}' : favorites.remove('${b['id']}');
      }
      final f = q['folder'] ?? '';
      res.write(jsonEncode({'ids': [for (final e in favorites.entries) if (f.isEmpty || e.value == f) e.key]}));
  }
  await res.close();
}

String extensionCode({String version = '1.0.0', bool pagesAtOnce = false}) => '''
var extension = {
  manifest: {
    id: 'example.site', name: 'Example', version: '$version', api: 1,
    fetchHosts: ['127.0.0.1'],
    links: [{ match: '^https?://example\\\\.com/w/(\\\\d+)', id: '\$1' }],
    sorts: [{ key: 'new', label: 'Newest' }, { key: 'top', label: 'Top' }],
    feeds: [{ key: 'popular', label: 'Popular' }, { key: 'mine', label: 'Mine', login: true }],
    images: [{ host: 'img.example.com', headers: { Referer: 'https://example.com/' } }],
    capabilities: ['favorites', 'favoriteFolders', 'editFavorites', 'suggest', 'blacklist'],
    settings: [{ key: 'base', type: 'text', default: '' }],
    filters: [
      { key: 'stars', type: 'select', label: 'Minimum rating', default: '0', options: [{ value: '0', label: 'Any' }, { value: '4', label: '4 stars' }] },
      { key: 'cats', type: 'multiselect', label: 'Categories', default: ['a', 'b'], options: [{ value: 'a', label: 'A' }, { value: 'b', label: 'B' }, { value: 'c', label: 'C' }] },
      { key: 'old', type: 'toggle', label: 'Old ones' },
      { key: 'min', type: 'number', label: 'Score' },
    ],
  },
  item_(w) {
    return { id: String(w.id), title: w.name, pages: w.pages, tags: w.tags, url: 'https://example.com/w/' + w.id,
      thumb: { url: 'https://img.example.com/t/' + w.id + '.jpg', headers: { 'X-Thumb': '1' } },
      posted: w.posted ? w.posted * 1000 : undefined, favorite: false };
  },
  async guarded() {
    try { return await (await host.fetch(host.settings.base + '/guarded')).json(); } catch (e) { return e.code + ': ' + e.message; }
  },
  async keyPage() {
    try { return await host.browser.run({ url: 'https://127.0.0.1/', html: '<p>', expression: 'window.key' }); } catch (e) { return e.code + ': ' + e.message; }
  },
  async ownCheck() {
    try { await host.browser.check('https://127.0.0.1/challenge', { cookies: ['pass'] }); return 'passed'; } catch (e) { return e.code + ': ' + e.message; }
  },
  async search(query, cursor) {
    var r = await host.fetch(host.settings.base + '/api/search', { query: { q: query.text + '|' + query.sort + '|' + query.feed + '|' + query.include.join(','), page: cursor || 1 } });
    var j = await r.json();
    var items = j.results.map(this.item_).map(function (i) { i.uploader = JSON.stringify(query.filters); return i; });
    return { items: items, next: j.more ? (cursor || 1) + 1 : null };
  },
  async item(id) {
    var r = await host.fetch(host.settings.base + '/api/work', { query: { id: id } });
    if (r.status === 404) throw host.error('notFound', 'That work is gone');
    return this.item_(await r.json());
  },
  ${pagesAtOnce ? '''async pages(req) { return [0, 1, 2].map(function (i) { return 'https://img.example.com/' + req.id + '/' + i + '.jpg'; }); },''' : '''async page(req) {
    return { url: 'https://img.example.com/' + req.id + '/' + req.index + '.jpg' + (req.attempt ? '?server=2' : ''), headers: { 'X-Page': String(req.index) } };
  },'''}
  async favorites(query, cursor) {
    var j = await (await host.fetch(host.settings.base + '/api/fav', { query: { folder: query.folder } })).json();
    return { items: j.ids.map(function (id) { return { id: id, title: 'Fav ' + id }; }) };
  },
  async setFavorite(req) { await host.fetch(host.settings.base + '/api/fav', { json: { id: req.id, on: req.on, folder: req.folder || '0' } }); },
  async favoriteFolders() { return [{ id: '0', name: 'Main', count: 4 }, { id: '1', name: 'Later' }]; },
  async suggest(text) { return [{ tag: 'artist:' + text + 'x', count: 3 }, { tag: text + 'y' }]; },
  async blacklist() { return ['tag:gore', 'artist:z']; },
};
''';

Future<ExtensionSource> source([String? code]) async {
  code ??= extensionCode();
  final manifest = checkHonManifest(await Extension.readManifest(code));
  final s = ExtensionSource(Extension(code: code, manifest: manifest, cache: ExtensionCache(), settings: {'base': base}));
  addTearDown(s.ext.dispose);
  return s;
}

void main() {
  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(serve);
    base = 'http://127.0.0.1:${server.port}';
  });
  tearDownAll(() => server.close(force: true));
  setUp(favorites.clear);

  group('protocol', () {
    Map<String, Object?> m(Map<String, Object?> extra) => {'id': 'a.b', 'name': 'A', 'version': '1.0.0', 'api': 1, ...extra};
    Matcher bad(String why) => throwsA(isA<ExtensionException>().having((e) => e.message, 'message', contains(why)));

    test('manifest checks', () {
      expect(checkHonManifest(m({})), isNotNull);
      expect(() => checkHonManifest(m({'api': null})), bad('manifest.api'));
      expect(() => checkHonManifest(m({'api': 2})), bad('needs a newer Hon'));
      expect(() => checkHonManifest(m({'links': [{'match': '(', 'id': '1'}]})), bad('bad pattern'));
      expect(() => checkHonManifest(m({'sorts': [{'key': 'x'}]})), bad('key and label'));
      expect(checkHonManifest(m({'capabilities': ['teleport', 'suggest']})), isNotNull);
      expect(() => checkHonManifest(m({'capabilities': 'suggest'})), bad('capabilities'));
      expect(checkHonManifest(m({'requires': ['updates', 'selectors4', 'imageLimits']})), isNotNull);
      expect(() => checkHonManifest(m({'requires': ['teleport', 'updates']})), bad('needs a newer Hon (it uses teleport)'));
      expect(() => checkHonManifest(m({'filters': [{'key': 'x', 'type': 'slider'}]})), bad('key and a type'));
      expect(() => checkHonManifest(m({'alsoOn': 'b.c'})), bad('alsoOn'));
      expect(checkHonManifest(m({'alsoOn': ['b.c']})), isNotNull);
      expect(() => checkHonManifest(m({'filters': [{'key': 'x', 'type': 'select'}]})), bad('needs options'));
      expect(() => checkHonManifest(m({'filters': [{'key': 'x', 'type': 'toggle'}, {'key': 'x', 'type': 'text'}]})), bad('twice'));
    });

    test('icon and site', () {
      const png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
      expect(checkHonManifest(m({'icon': 'data:image/png;base64,$png', 'site': 'https://a.example/'})), isNotNull);
      expect(iconBytes('data:image/png;base64,$png')!.take(4), [0x89, 0x50, 0x4e, 0x47]);
      expect(() => checkHonManifest(m({'icon': 'https://a.example/favicon.ico'})), bad('manifest.icon'));
      expect(() => checkHonManifest(m({'icon': 'data:image/svg+xml;base64,$png'})), bad('manifest.icon'));
      expect(() => checkHonManifest(m({'icon': 'data:image/png;base64,${'A' * (90 * 1024)}'})), bad('manifest.icon'));
      expect(() => checkHonManifest(m({'site': 'http://a.example/'})), bad('manifest.site'));
      expect(siteOf(m({'site': 'https://b.example/home'})), Uri.parse('https://b.example/home'));
      expect(siteOf(m({'hosts': ['c.example']})), Uri.parse('https://c.example/'));
      expect(siteOf(m({})), isNull);
    });

    test('items become galleries', () {
      final g = itemToGallery({
        'id': '7', 'title': 'T', 'altTitle': 'A', 'thumb': {'url': 'https://x/t.jpg'}, 'pages': 5, 'rating': 9,
        'tags': ['language:english', 'plain', 3], 'posted': '2024-01-02T00:00:00Z', 'blacklisted': true, 'url': 'https://x/7',
      }, 'a.b');
      expect(g.key, 'a.b:7');
      expect(g.thumb, 'https://x/t.jpg');
      expect(g.rating, 5);
      expect(g.tags.map((t) => t.key), ['language:english', 'tag:plain']);
      expect(g.language, 'english');
      expect(g.posted, DateTime.utc(2024, 1, 2));
      expect(g.accountBlacklisted, isTrue);
      expect(g.url, 'https://x/7');
      expect(Gallery.fromJson(g.toJson()).url, 'https://x/7');
      expect(() => itemToGallery({'title': 'no id'}, 'a.b'), throwsFormatException);
    });

    test('dates are read as JavaScript writes them, and in every other form a site has', () {
      expect(dateIn('2021-06-15T10:20:30.456Z'), DateTime.utc(2021, 6, 15, 10, 20, 30, 456));
      expect(dateIn('2021-06-15T10:20:30Z'), DateTime.utc(2021, 6, 15, 10, 20, 30));
      expect(dateIn('2021-06-15T10:20:30+02'), isNotNull);
      expect(dateIn('2021-06-15T10:20:30+02:00'), DateTime.utc(2021, 6, 15, 8, 20, 30));
      expect(dateIn('2021-06-15'), DateTime(2021, 6, 15));
      expect(dateIn('2021-06-15 10:20:30.5Z'), DateTime.utc(2021, 6, 15, 10, 20, 30, 500));
      expect(dateIn('2021-06-15 10:20:30.456'), DateTime(2021, 6, 15, 10, 20, 30, 456));
      for (final bad in ['', 'yesterday', '2021-06-1xT10:20:30Z', 'xxxxxxxxxxxxxxxxxxxZ']) {
        expect(dateIn(bad), isNull, reason: bad);
      }
    });

    test('a long answer read on the other isolate is the same item', () async {
      final raw = {
        'id': 's', 'title': 'Señor', 'kind': 'series', 'favorite': true, 'moreChapters': {'page': 2},
        'chapters': [
          for (var i = 3; i > 0; i--) {'id': 'c$i', 'title': 'Chapter $i', 'number': i, 'posted': '2024-01-0${i}T00:00:00Z', 'language': 'EN', 'groups': ['G']},
          {'title': 'no id'},
        ],
      };
      final reader = AnswerReader();
      addTearDown(reader.close);
      final read = await reader.read(jsonEncode(raw)) as Map;
      expect(read['moreChapters'], {'page': 2});
      final g = itemToGallery(read, 'a.b');
      expect([for (final c in g.chapters) (c.id, c.title, c.number, c.posted, c.language, c.groups.single)], [
        for (var i = 3; i > 0; i--) ('c$i', 'Chapter $i', i.toDouble(), DateTime.utc(2024, 1, i), 'en', 'G'),
      ]);
      expect(await reader.read('[1,2]'), [1, 2]);
    });

    test('an answer that stops the reader fails its own call alone, and answers asked as it closes still come', () async {
      final reader = AnswerReader();
      final good = reader.read('{"a":1}'), bad = reader.read('{"a":'), after = reader.read('{"b":2}');
      await expectLater(bad, throwsFormatException);
      expect(await good, {'a': 1});
      expect(await after, {'b': 2});
      final next = reader.read('{"c":3}');
      reader.close();
      expect(await next, {'c': 3});
      expect(await reader.read('{"d":4}'), {'d': 4});
    });

    test("a chapter's language and groups are kept, and saved with the series", () {
      final g = itemToGallery({
        'id': 's', 'title': 'S', 'kind': 'series',
        'chapters': [
          {'id': 'a', 'title': 'Chapter 1', 'number': 1, 'language': ' PT-BR ', 'groups': ['Some Scans', ' ', 4, 'Other']},
          {'id': 'b', 'title': 'Chapter 1', 'number': 1},
        ],
      }, 'a.b');
      final a = g.chapters.first;
      expect(a.language, 'pt-br');
      expect(a.groups, ['Some Scans', 'Other']);
      expect(g.chapters.last.language, '');
      expect(g.chapters.last.groups, isEmpty);
      final back = Gallery.fromJson(g.toJson()).chapters.first;
      expect(back.language, 'pt-br');
      expect(back.groups, ['Some Scans', 'Other']);
      expect(a.withPages(9).groups, ['Some Scans', 'Other']);
    });

    test('links', () {
      final l = LinkPatterns({
        'links': [{'match': r'example\.com/g/(\d+)/(\w+)', 'id': r'$1/$2'}],
      });
      expect(l.idFor(' https://example.com/g/12/ab3/ '), '12/ab3');
      expect(l.idFor('https://other.com/g/12/ab3'), isNull);
    });
  });

  group('as a source', () {
    test('a stopped search gives up at once, and the site is never asked', () async {
      final s = await source(extensionCode().replaceFirst('async search(query, cursor) {',
          "async search(query, cursor) { if (query.text === 'late') { await host.sleep(400); await host.fetch(host.settings.base + '/api/late'); }"));
      lateHits = 0;
      final stop = Stop();
      final sw = Stopwatch()..start();
      final call = s.search(SearchQuery(text: 'late'), stop: stop);
      Timer(const Duration(milliseconds: 50), () => stop.stop());
      await expectLater(call, throwsA(isA<Stopped>()));
      expect(sw.elapsedMilliseconds, lessThan(300));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(lateHits, 0);
      expect((await s.search(SearchQuery(text: 'x'))).items, hasLength(3), reason: 'the source works after');
      await expectLater(s.search(SearchQuery(text: 'late'), stop: stop), throwsA(isA<Stopped>()), reason: 'already stopped: not even started');
    });

    test('describes itself from the manifest', () async {
      final s = await source();
      expect(s.id, 'example.site');
      expect(s.sorts, {'new': 'Newest', 'top': 'Top'});
      expect(s.feeds, {'popular': 'Popular'}, reason: '"Mine" needs a sign-in');
      expect(s.hasFavorites && s.canEditFavorites && s.hasAccountBlacklist, isTrue);
      expect(s.signedIn, isFalse);
    });

    test('searches with cursors and filters the page range', () async {
      final s = await source();
      final q = SearchQuery(text: 'cats', include: ['artist:a', 'plain'], sort: 'top', minPages: 15);
      final first = await s.search(q);
      expect(first.items.map((g) => g.id), ['11', '12'], reason: 'the 10-page work is filtered out');
      expect(first.items.first.title, 'Work 11 cats|top||artist:a,tag:plain');
      expect(first.next, '2');
      final second = await s.search(q, cursor: first.next);
      expect(second.items.map((g) => g.id), ['21', '22']);
      expect(second.next, isNull);
      expect((await s.search(SearchQuery(feed: 'popular'))).items.first.title, endsWith('||popular|'));
      s.append = 'lang:en';
      expect((await s.search(SearchQuery(text: 'cats'))).items.first.title, startsWith('Work 10 cats lang:en|'));
    });

    test('search filters: the search, else the user default, else the manifest', () async {
      final s = await source();
      expect(s.filters.map((f) => f.key), ['stars', 'cats', 'old', 'min']);
      Future<Map> sent(SearchQuery q) async => jsonDecode((await s.search(q)).items.first.uploader) as Map;
      expect(await sent(SearchQuery()), {'stars': '0', 'cats': ['a', 'b'], 'old': false, 'min': null});
      s.defaultFilters = {'stars': '4', 'old': true};
      final q = SearchQuery(filters: {'cats': ['c', 'a', 'zzz'], 'old': false, 'stars': 'nope', 'min': '7', 'gone': 1});
      expect(await sent(q), {'stars': '4', 'cats': ['a', 'c'], 'old': false, 'min': 7},
          reason: 'values that fit win, others fall back, unknown keys are dropped');
      final byKey = {for (final f in s.filters) f.key: f};
      expect(s.filterChange(byKey['stars']!, SearchQuery(filters: {'stars': '4'})), isNull, reason: 'same as the default');
      expect(s.filterChange(byKey['stars']!, SearchQuery(filters: {'stars': '0'})), 'Minimum rating: Any');
      expect(s.filterChange(byKey['cats']!, q), 'Categories: A, C');
      expect(s.filterChange(byKey['old']!, q), 'not Old ones');
      expect(SearchQuery.fromJson(jsonDecode(jsonEncode(q.toJson())) as Map).filters, q.filters);
      expect(SearchQuery().toJson().containsKey('filters'), isFalse);
    });

    test('details, links and errors', () async {
      final s = await source();
      final g = s.parseLink('https://example.com/w/42')!;
      expect(g.key, 'example.site:42');
      final d = await s.detail(g);
      expect(d.title, 'Work 42');
      expect(d.language, 'english');
      expect(d.posted, DateTime.fromMillisecondsSinceEpoch(1700000000000));
      expect(s.webUrl(d).toString(), 'https://example.com/w/42');
      await expectLater(s.detail(Gallery(source: s.id, id: '404', title: '')),
          throwsA(isA<SourceException>().having((e) => e.code, 'code', 'notFound').having((e) => e.message, 'message', 'That work is gone')));
    });

    test('a long chapter list in parts: the first part shown at once, the rest read before it returns', () async {
      final s = await source('''
var extension = {
  manifest: { id: 'long.site', name: 'Long', version: '1.0.0', api: 1 },
  async search() { return { items: [] }; },
  async item(id) {
    return { id: id, title: 'Long', kind: 'series', moreChapters: 2,
      chapters: [{ id: 'c5', number: 5 }, { id: 'c6', number: 6 }] };
  },
  async chapters(req) {
    // Older parts each time, in reading order; the last one repeats c1 and ends.
    if (req.cursor === 2) return { chapters: [{ id: 'c3', number: 3 }, { id: 'c4', number: 4 }], next: 1 };
    return { chapters: [{ id: 'c1', number: 1 }, { id: 'c2', number: 2 }], next: null };
  },
  async page() { return 'https://img.example.com/1.jpg'; },
};
''');
      final g = Gallery(source: s.id, id: 'x', title: 'Long', kind: 'series');
      final parts = <List<String>>[];
      final d = await s.detailInParts(g, (first) => parts.add([for (final c in first.chapters) c.id]));
      expect(parts, [['c5', 'c6']]);
      expect([for (final c in d.chapters) c.id], ['c1', 'c2', 'c3', 'c4', 'c5', 'c6']);
      expect([for (final c in (await s.detail(g)).chapters) c.id], hasLength(6));

      final known = Gallery(source: s.id, id: 'x', title: 'Long', kind: 'series',
          chapters: [for (var i = 1; i <= 5; i++) Chapter(id: 'c$i', title: '', number: i.toDouble())]);
      final l = await s.latest(known);
      expect([for (final c in l.chapters) c.id], ['c1', 'c2', 'c3', 'c4', 'c5', 'c6'], reason: 'only the newest part asked, the rest kept');
    });

    test('a long chapter list in long parts is whole and in order, read on the other isolate', () async {
      const code = '''
function part(from, to) {
  var l = [];
  for (var i = from; i <= to; i++) l.push({ id: 'c' + i, title: 'Chapter ' + i, number: i, posted: '2024-01-02T00:00:00.000Z' });
  return l;
}
var extension = {
  manifest: { id: 'long.site', name: 'Long', version: '1.0.0', api: 1 },
  async search() { return { items: [] }; },
  async item(id) { return { id: id, title: 'Long', kind: 'series', favorite: true, moreChapters: 1, chapters: part(1001, 3000) }; },
  async chapters(req) { return { chapters: part(1, 1000), next: null }; },
  async page() { return 'https://img.example.com/1.jpg'; },
};
''';
      final reader = AnswerReader();
      addTearDown(reader.close);
      var read = 0;
      final s = ExtensionSource(Extension(
          code: code,
          manifest: checkHonManifest(await Extension.readManifest(code)),
          cache: ExtensionCache(),
          readLong: (json) {
            read++;
            return reader.read(json);
          }));
      addTearDown(s.ext.dispose);
      final d = await s.detail(Gallery(source: s.id, id: 'x', title: 'Long', kind: 'series'));
      expect(read, 2);
      expect([for (final c in d.chapters) c.number], [for (var i = 1; i <= 3000; i++) i]);
      expect(d.chapters.last.posted, DateTime.utc(2024, 1, 2));
      expect(s.isFavorite(d), isTrue);
    });

    test('lists updated titles when it can', () async {
      expect(await (await source()).listsUpdates, isFalse);
      final s = await source('''
var extension = {
  manifest: { id: 'upd.site', name: 'Upd', version: '1.0.0', api: 1 },
  async search() { return { items: [] }; },
  async item(id) { return { id: id, title: id }; },
  async page() { return 'https://img.example.com/1.jpg'; },
  async updates(req, cursor) {
    if (cursor) return { items: [{ id: 'c', updated: '2026-12-01' }] };
    return { items: [{ id: 'a', updated: req.since + 5 }, { id: 'b' }, { title: 'no id' }], next: { page: 2 } };
  },
};
''');
      expect(await s.listsUpdates, isTrue);
      final since = DateTime(2026, 12, 10);
      final first = await s.updated(since);
      expect([for (final i in first.items) i.id], ['a', 'b']);
      expect(first.items.first.updated, since.add(const Duration(milliseconds: 5)));
      expect(first.items[1].updated, isNull);
      final second = await s.updated(since, cursor: first.next);
      expect(second.items.single.updated, DateTime(2026, 12, 1));
      expect(second.next, isNull);
    });

    test('pages one at a time, with headers for the app to send', () async {
      final s = await source();
      final g = Gallery(source: s.id, id: '5', title: '');
      final u = await s.pageUrl(g, 1);
      expect(u.toString(), 'https://img.example.com/5/1.jpg');
      expect(s.headersFor(u), {'referer': 'https://example.com/', 'x-page': '1'});
      expect((await s.pageUrl(g, 1, attempt: 1)).query, 'server=2');
      expect(s.headersFor(Uri.parse('https://cdn.other.com/x.jpg')), isEmpty);
      await s.search(SearchQuery());
      expect(s.headersFor(Uri.parse('https://img.example.com/t/10.jpg')), containsPair('x-thumb', '1'));
    });

    test('pages all at once', () async {
      final s = await source(extensionCode(pagesAtOnce: true));
      final g = Gallery(source: s.id, id: '5', title: '');
      expect((await s.pageUrl(g, 2)).toString(), 'https://img.example.com/5/2.jpg');
      await expectLater(s.pageUrl(g, 3), throwsA(isA<SourceException>()));
    });

    test('a cached page is checked against the page list, never against a site asked page by page', () async {
      final listed = await source(extensionCode(pagesAtOnce: true));
      final g = Gallery(source: listed.id, id: '5', title: '');
      expect((await listed.listedPageUrl(g, 2)).toString(), 'https://img.example.com/5/2.jpg');
      expect(await listed.listedPageUrl(g, 3), isNull);
      final oneByOne = await source();
      expect(await oneByOne.listedPageUrl(Gallery(source: oneByOne.id, id: '5', title: ''), 1), isNull);
    });

    test('scrambled pages: Hon undoes the XOR and puts the pieces back', () async {
      // A 4×2 page: left half red, right half blue. The site sends it with the halves swapped,
      // its bytes XORed with a key.
      final whole = img.Image(width: 4, height: 2);
      for (final p in whole) {
        p..r = p.x < 2 ? 255 : 0..g = 0..b = p.x < 2 ? 0 : 255;
      }
      final swapped = img.Image(width: 4, height: 2);
      img.compositeImage(swapped, whole, srcX: 2, srcW: 2, dstX: 0, dstW: 2, blend: img.BlendMode.direct);
      img.compositeImage(swapped, whole, srcX: 0, srcW: 2, dstX: 2, dstW: 2, blend: img.BlendMode.direct);
      final sent = xorBytes(img.encodePng(swapped), Uint8List.fromList([0xa5, 0x3c]));

      final s = await source(r'''
var extension = {
  manifest: { id: 'scrambled.site', name: 'Scrambled', version: '1.0.0', api: 1 },
  async search() { return { items: [] }; },
  async pages(req) { return [{ url: 'https://img.example.com/p.png', xor: 'a53c', scramble: { halves: true } }, 'https://img.example.com/plain.png']; },
  unscramble(req) {
    var half = req.width / 2;
    if (!req.scramble.halves) throw new Error('lost the scramble');
    return { pieces: [[half, 0, half, req.height, 0, 0], [0, 0, half, req.height, half, 0]] };
  },
};
''');
      final g = Gallery(source: s.id, id: '1', title: '');
      final u = await s.pageUrl(g, 0);
      final fixed = img.decodePng(await s.fixPage(u, sent))!;
      expect([for (final x in [0, 1, 2, 3]) fixed.getPixel(x, 1).r], [255, 255, 0, 0]);
      expect([for (final x in [0, 1, 2, 3]) fixed.getPixel(x, 0).b], [0, 0, 255, 255]);

      final plain = await s.pageUrl(g, 1);
      expect(await s.fixPage(plain, sent), same(sent), reason: 'other pages are left alone');
    });

    test('a bad unscramble plan is a clear error', () {
      expect(() => Unscramble.parse({'pieces': [[0, 0, 5, 5, 0, 0]]}, 4, 4), throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('outside the 4×4 picture'))));
      expect(() => Unscramble.parse({'pieces': [[0, 0, 4]]}, 4, 4), throwsFormatException);
      expect(() => Unscramble.parse({'width': 0, 'pieces': []}, 4, 4), throwsFormatException);
      expect(Unscramble.parse({'width': 8, 'pieces': [[0, 0, 4, 4, 4, 0]]}, 4, 4).width, 8);
    });

    test('favorites, suggestions and the account blacklist', () async {
      final s = await source();
      final g = Gallery(source: s.id, id: '9', title: '');
      expect(await s.setFavorite(g, true), isTrue);
      expect(s.isFavorite(g), isTrue);
      expect((await s.favorites()).items.single.id, '9');
      expect(s.isFavorite(g), isTrue);
      await s.setFavorite(g, false);
      expect((await s.favorites()).items, isEmpty);
      // Listed in favorites without saying so, as some sites do.
      favorites['7'] = '0';
      final seven = Gallery(source: s.id, id: '7', title: '');
      expect(s.isFavorite(seven), isNull);
      await s.favorites();
      expect(s.isFavorite(seven), isTrue);
      favorites.clear();
      expect(s.hasFavoriteFolders, isTrue);
      expect((await s.favoriteFolders()).map((f) => '${f.id}/${f.name}/${f.count}'), ['0/Main/4', '1/Later/0']);
      await s.setFavorite(Gallery(source: s.id, id: '3', title: ''), true, folder: '1');
      await s.setFavorite(Gallery(source: s.id, id: '4', title: ''), true);
      expect((await s.favorites(folder: '1')).items.map((g) => g.id), ['3']);
      expect((await s.favorites(folder: '0')).items.map((g) => g.id), ['4']);
      expect((await s.favorites()).items, hasLength(2));
      expect((await s.suggest('ab')).map((t) => '${t.tag}/${t.count}'), ['artist:abx/3', 'tag:aby/0']);
      expect((await s.accountBlacklist()).map((t) => t.key), ['tag:gore', 'artist:z']);
    });
  });

  group('installed', () {
    late Directory dir;
    late Secrets secrets;
    late Settings settings;
    late Map<String, Source> sources;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('hon-ext');
      secrets = Secrets(null);
      await secrets.load();
      settings = Settings(JsonFile('${dir.path}/settings.json', persist: false));
      sources = {};
    });
    tearDown(() => dir.delete(recursive: true));

    // Its files are saved a moment after a change, which would land in the folder being deleted.
    Future<void> finish(Extensions m) async {
      await m.flush();
      await m.file.flush();
      m.dispose();
    }

    Extensions manager() {
      final m = Extensions(Directory('${dir.path}/extensions'), secrets, settings, sources,
          file: JsonFile('${dir.path}/extensions.json'), checksFile: JsonFile('${dir.path}/browser-checks.json'), storage: MemoryStorage());
      addTearDown(() => finish(m));
      return m;
    }

    test('install, settings, secrets, restart and uninstall', () async {
      final m = manager();
      final id = await m.installCode(extensionCode());
      expect(id, 'example.site');
      expect(sources[id], isA<ExtensionSource>());
      m.setSettings(id, {'base': base});
      m.setDefaultFilter(id, 'stars', '4');
      expect(sources[id]!.defaultFilters, {'stars': '4'});
      expect((await sources[id]!.detail(Gallery(source: id, id: '1', title: ''))).title, 'Work 1');
      await m.flush();

      sources.clear();
      final again = manager();
      await again.load();
      expect(sources[id], isA<ExtensionSource>(), reason: 'reloaded from disk without asking the user');
      expect(again.installed[id]!.settings, {'base': base});
      expect(sources[id]!.defaultFilters, {'stars': '4'}, reason: 'default filters are kept');
      again.resetDefaultFilters(id);
      expect(sources[id]!.defaultFilters, isEmpty);

      final ext = (sources[id] as ExtensionSource).ext;
      ext.addCookies('https://example.com/', [{'name': 'theme', 'value': 'dark'}]);
      await again.flush();
      expect(secrets['ext.$id.cookies'], contains('theme'), reason: 'the jar lives in the keyring');
      expect(File('${dir.path}/extensions.json').readAsStringSync(), isNot(contains('theme')));
      expect(again.headersFor(Uri.parse('https://example.com/x.jpg'))['cookie'], 'theme=dark');

      await again.uninstall(id);
      expect(sources, isEmpty);
      expect(secrets['ext.$id.cookies'], isEmpty);
      expect(File('${dir.path}/extensions/$id.js').existsSync(), isFalse);
    });

    test('after a restart an extension is read when first called; a file gone or broken shows on its row', () async {
      final m = manager();
      final id = await m.installCode(extensionCode());
      m.setSettings(id, {'base': base});
      await m.flush();
      final file = File('${dir.path}/extensions/$id.js');
      final code = file.readAsStringSync();
      expect(code, contains('title: w.name'));
      Future<String> title() async => (await sources[id]!.detail(Gallery(source: id, id: '1', title: ''))).title;

      sources.clear();
      final again = manager();
      await again.load();
      file.writeAsStringSync(code.replaceFirst('title: w.name', "title: 'Edited ' + w.name"));
      expect(await title(), 'Edited Work 1', reason: 'loading left the file unread');

      await again.flush();
      file.writeAsStringSync('PK\x03\x04 not a package');
      sources.clear();
      final broken = manager();
      await broken.load();
      expect(broken.errors[id], isNull, reason: 'its file is there; it is read when called');
      await expectLater(title(), throwsA(isA<SourceException>()));
      expect(broken.errors[id], isNotNull, reason: 'the row says what went wrong');
      file.writeAsStringSync(code);
      expect(await title(), 'Work 1', reason: 'the next call reads it again');
      expect(broken.errors[id], isNull);

      await broken.flush();
      file.deleteSync();
      sources.clear();
      final third = manager();
      await third.load();
      expect(sources[id], isNull);
      expect(third.errors[id], 'Its file is missing; install it again');
    });

    // Sites refresh cookies on most answers: a notice for each rebuilt every page that shows
    // extensions, the search under the reader too, through a whole search of many sources.
    test('only signing in or out redraws pages; other cookies and keyring saves don\'t', () async {
      final code = extensionCode().replaceFirst("fetchHosts: ['127.0.0.1'],", "fetchHosts: ['127.0.0.1'], hosts: ['example.com'], login: { cookies: ['sid'] },");
      final m = manager();
      final id = await m.installCode(code);
      ExtensionSource src() => sources[id] as ExtensionSource;
      var notices = 0, keyring = 0;
      m.addListener(() => notices++);
      secrets.addListener(() => keyring++);
      src().ext.addCookies('https://example.com/', [{'name': 'theme', 'value': 'dark'}]);
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(notices, 0, reason: 'no page shows other cookies');
      src().ext.addCookies('https://example.com/', [{'name': 'sid', 'value': 'abc'}]);
      expect(src().signedIn, isTrue);
      expect(notices, 1, reason: 'signing in shows at once');
      await m.flush();
      expect(secrets['ext.$id.cookies'], contains('sid'));
      expect(keyring, 0, reason: 'saving the jar redraws nothing');

      sources.clear();
      final again = manager();
      await again.load();
      notices = 0;
      again.addListener(() => notices++);
      src().ext.addCookies('https://example.com/', [{'name': 'theme', 'value': 'light'}]);
      expect(notices, 0, reason: 'started signed in, so the first cookie a site sets is no sign-in');
      src().ext.clearCookies();
      expect(notices, 1, reason: 'signing out shows at once');
    });

    test("hidden pages and a site's own check go through the app", () async {
      final m = manager();
      final id = await m.installCode(extensionCode());
      Extension ext() => (sources[id] as ExtensionSource).ext;

      expect(await ext().call('keyPage'), contains('Hon has none on this device'));
      final runs = <BrowserRun>[];
      final owners = <String>[];
      m.browserRun = (r, {required cookie, required owner, required plain}) async {
        runs.add(r);
        owners.add(owner);
        return '{"kid":"k"}';
      };
      expect(await ext().call('keyPage'), {'kid': 'k'});
      expect(runs.single.html, '<p>');

      final asked = <List<String>>[];
      m.browserCheck = (name, url, cookies, {required show, required person, required plain, required onScreen}) async {
        asked.add(cookies);
        return (cookies: [{'name': 'pass', 'value': '1'}], userAgent: 'Browser/1');
      };
      expect(await ext().call('ownCheck'), 'passed');
      expect(asked, [['pass']]);
      expect(owners, [''], reason: 'no sign-in to keep apart: the shared profile');
      expect(ext().agentFor(Uri.parse('https://127.0.0.1/x')), 'Browser/1');
    });

    test('an extension says when a check needs a person, and when its pages leave out that they are in an app', () async {
      final m = manager();
      final got = <(bool, bool)>[];
      m.browserCheck = (name, url, cookies, {required show, required person, required plain, required onScreen}) async {
        got.add((person, plain));
        return (cookies: [{'name': 'pass', 'value': '1'}], userAgent: 'Browser/1');
      };
      final pages = <bool>[];
      m.browserRun = (r, {required cookie, required owner, required plain}) async {
        pages.add(plain);
        return '1';
      };
      Future<void> both(String code) async {
        final id = await m.installCode(code);
        final ext = (sources[id] as ExtensionSource).ext;
        await ext.call('ownCheck');
        await ext.call('keyPage');
        await m.uninstall(id);
      }
      await both(extensionCode());
      final asks = extensionCode().replaceFirst("cookies: ['pass']", "cookies: ['pass'], person: true").replaceFirst('manifest: {', "manifest: { plainBrowser: true, requires: ['plainBrowser'],");
      expect(asks, isNot(extensionCode()));
      await both(asks);
      expect(got, [(false, false), (true, true)]);
      expect(pages, [false, true]);
    });

    test("a page given the extension's sign-in opens in the extension's own profile; others share one", () async {
      final code = extensionCode().replaceFirst("fetchHosts: ['127.0.0.1'],", "fetchHosts: ['127.0.0.1'], hosts: ['127.0.0.1'], login: { cookies: ['sid'] },");
      final m = manager();
      final id = await m.installCode(code);
      Extension ext() => (sources[id] as ExtensionSource).ext;
      final got = <(String, String)>[];
      m.browserRun = (r, {required cookie, required owner, required plain}) async {
        got.add((cookie, owner));
        return '1';
      };
      ext().addCookies('https://127.0.0.1/', [{'name': 'theme', 'value': 'dark'}]);
      await ext().call('keyPage');
      ext().addCookies('https://127.0.0.1/', [{'name': 'sid', 'value': 'abc', 'secure': true}]);
      await ext().call('keyPage');
      expect(got, [('theme=dark', ''), ('theme=dark; sid=abc', id)]);
    });

    test('browser checks: the app passes them, or says why not', () async {
      final m = manager();
      final id = await m.installCode(extensionCode());
      m.setSettings(id, {'base': base});
      Extension ext() => (sources[id] as ExtensionSource).ext;
      final host = Uri.parse(base).host;

      expect(await ext().call('guarded'), contains('no browser Hon can show'));
      settings.set('ext.browserCheck', false);
      expect(await ext().call('guarded'), contains('Pass browser checks'));
      settings.set('ext.browserCheck', true);

      final asked = <String>[];
      m.browserCheck = (name, url, _, {required show, required person, required plain, required onScreen}) async {
        asked.add('$name ${url.path}');
        return (cookies: [{'name': 'cf_clearance', 'value': 'ok', 'domain': host}], userAgent: 'Browser/1');
      };
      expect(await ext().call('guarded'), 'through');
      expect(asked, ['Example /guarded']);
      expect(m.headersFor(Uri.parse('$base/page.jpg'))['user-agent'], 'Browser/1', reason: "Hon's own image requests go as that browser too");
      await m.flush();
      expect(secrets['ext.$id.agents'], contains('Browser/1'));

      sources.clear();
      final again = manager();
      await again.load();
      again.setSettings(id, {'base': base});
      expect(await ext().call('guarded'), 'through', reason: 'the cookie and the browser are kept across restarts');
      await again.uninstall(id);
      expect(secrets['ext.$id.agents'], isEmpty);
    });

    test('browser check times are kept in a file of their own, and move there from an older extensions.json', () async {
      final m = manager();
      final id = await m.installCode(extensionCode());
      await m.flush();
      final extensionsJson = File('${dir.path}/extensions.json').readAsStringSync();
      m.checkPassed(id, 'example.com');
      await m.flush();
      expect(File('${dir.path}/extensions.json').readAsStringSync(), extensionsJson, reason: 'every manifest is in there: not rewritten for a check');
      final saved = jsonDecode(File('${dir.path}/browser-checks.json').readAsStringSync()) as Map;
      expect(((saved[id] as Map)['example.com'] as Map)['passed'], isA<int>());

      sources.clear();
      final again = manager();
      await again.load();
      expect(again.installed[id]!.checks['example.com'], m.installed[id]!.checks['example.com'], reason: 'kept across restarts');

      final older = jsonDecode(extensionsJson) as Map;
      ((older['installed'] as List).single as Map)['checks'] = {'old.example': {'passed': 1700000000000, 'lasted': 5000}};
      File('${dir.path}/extensions.json').writeAsStringSync(jsonEncode(older));
      File('${dir.path}/browser-checks.json').deleteSync();
      sources.clear();
      final upgraded = manager();
      await upgraded.load();
      expect(upgraded.installed[id]!.checks, {'old.example': (passed: 1700000000000, lasted: 5000)});
      await upgraded.flush();
      expect(jsonDecode(File('${dir.path}/browser-checks.json').readAsStringSync()), {
        id: {'old.example': {'passed': 1700000000000, 'lasted': 5000}},
      });
    });

    // Like Mihon, checks run in a web view nobody sees; one that needs a person waits for the user to
    // open it from the error instead of jumping in front of them.
    test('browser checks: out of sight first; one that needs a person opens when asked', () async {
      final m = manager();
      final id = await m.installCode(extensionCode());
      m.setSettings(id, {'base': base});
      Extension ext() => (sources[id] as ExtensionSource).ext;
      final host = Uri.parse(base).host;
      final seen = <String>[];
      BrowserCheckPass passed() => (cookies: [{'name': 'cf_clearance', 'value': 'ok', 'domain': host}], userAgent: 'Browser/1');
      var hiddenPasses = false, secondPasses = false, challenge = false;
      final checks = _HiddenFaked(
        FakeWebPages(checked: (url, _) async {
          seen.add('shown');
          return passed();
        }),
        (url, sawChallenge) async {
          seen.add('hidden');
          if (challenge) sawChallenge();
          return hiddenPasses || secondPasses && seen.where((s) => s == 'hidden').length == 2 ? passed() : null;
        },
      );
      void forget() {
        for (final c in [...ext().cookies]) {
          if (c['name'] != 'cf_clearance') continue;
          ext().addCookies('https://${c['domain']}/', [
            {'name': c['name'], 'value': '', 'domain': c['domain'], 'path': c['path'], 'maxAge': 0},
          ]);
        }
      }

      var open = false;
      m.browserCheck = (name, url, cookies, {required show, required person, required plain, required onScreen}) =>
          checks.pass(name, url, cookies, show: show, openWhenNeeded: open);

      expect(await ext().call('guarded'), contains("didn't finish"));
      expect(seen, ['hidden', 'hidden'], reason: 'nothing on screen by surprise; one more try out of sight first');
      expect(m.installed[id]!.checks, isEmpty, reason: 'nothing passed yet');

      seen.clear();
      m.showNextCheck(id);
      expect(await ext().call('guarded'), 'through');
      expect(seen, ['shown'], reason: 'the user asked for it');
      final first = m.installed[id]!.checks[host]!;
      expect(first.passed, isNotNull);
      expect(first.lasted, isNull);

      forget();
      seen.clear();
      hiddenPasses = true;
      expect(await ext().call('guarded'), 'through');
      expect(seen, ['hidden']);
      expect(m.installed[id]!.checks[host]!.lasted, isNotNull, reason: 'the site asked again: the last pass ended');
      expect(m.installed[id]!.checks[host]!.passed, greaterThanOrEqualTo(first.passed!));

      // A check that hung on the first look passes on the second.
      forget();
      seen.clear();
      hiddenPasses = false;
      secondPasses = true;
      expect(await ext().call('guarded'), 'through');
      expect(seen, ['hidden', 'hidden']);
      secondPasses = false;

      // One that sat on its challenge gets no second wait.
      forget();
      seen.clear();
      challenge = true;
      expect(await ext().call('guarded'), contains("didn't finish"));
      expect(seen, ['hidden']);
      challenge = false;

      forget();
      seen.clear();
      hiddenPasses = false;
      open = true;
      expect(await ext().call('guarded'), 'through');
      expect(seen, ['hidden', 'hidden', 'shown'], reason: 'set to open right away (after the looks out of sight)');
    });

    test('says when a check passed and how long the one before lasted', () {
      final now = DateTime.now().millisecondsSinceEpoch;
      expect(checkTimes((passed: null, lasted: null)), isNull);
      expect(checkTimes((passed: now, lasted: null)), 'passed just now');
      expect(checkTimes((passed: now - 2 * 3600000, lasted: 26 * 3600000)), 'passed 2 h ago; the one before lasted about 26 h');
      expect(checkTimes((passed: null, lasted: 3 * 86400000)), 'the last pass lasted about 3 days');
      expect(checkTimes((passed: now - 20 * 60000, lasted: 30000)), 'passed 20 min ago; the one before lasted about 1 min');
    });

    test('a package: its files, its icon, kept across restarts, and replaced by a plain file', () async {
      final code = '${extensionCode()}\nextension.tags = function () { return host.files.read("tags.json", "json"); };';
      final png = base64.decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgYGD4DwABBAEAwS2OUAAAAABJRU5ErkJggg==');
      final honx = ExtensionPackage(code, icon: png, iconType: 'png', files: {'tags.json': utf8.encode('["a","b"]')}).encode();
      final m = manager();
      final id = await m.installFile(honx);
      Extension ext() => (sources[id] as ExtensionSource).ext;
      expect(await ext().call('tags'), ['a', 'b']);
      expect(m.installed[id]!.manifest['icon'], startsWith('data:image/png;base64,'));
      expect(m.installed[id]!.sha256, sha256.convert(honx).toString());
      expect(File('${dir.path}/extensions/$id.honx').readAsBytesSync(), honx);
      await m.flush();

      sources.clear();
      final again = manager();
      await again.load();
      expect(await ext().call('tags'), ['a', 'b'], reason: 'read back from the .honx on disk');

      await again.installCode(extensionCode(version: '1.0.1'), replace: true);
      expect(File('${dir.path}/extensions/$id.honx').existsSync(), isFalse);
      expect(File('${dir.path}/extensions/$id.js').existsSync(), isTrue);
      expect(await ext().call('tags').then((_) => 'read', onError: (Object e) => '$e'), contains('tags'));
      await again.uninstall(id);
      expect(Directory('${dir.path}/extensions').listSync(), isEmpty);
    });

    test('refuses what is not a Hon extension', () async {
      final m = manager();
      await expectLater(m.installCode("var extension = { manifest: { id: 'x.y', name: 'X', version: '1.0.0' } };"),
          throwsA(isA<ExtensionException>()));
      expect(m.installed, isEmpty);
    });

    test('repos: add, install and update', () async {
      final repoDir = Directory('${dir.path}/repo')..createSync();
      void publish(String version) {
        final code = extensionCode(version: version);
        File('${repoDir.path}/example.js').writeAsStringSync(code);
        File('${repoDir.path}/index.json').writeAsStringSync(jsonEncode({
          'name': 'Test repo',
          'extensions': [
            {'id': 'example.site', 'name': 'Example', 'version': version, 'url': 'example.js', 'sha256': sha256.convert(utf8.encode(code)).toString()},
          ],
        }));
      }

      publish('1.0.0');
      final m = manager();
      final repo = await m.preview(repoDir.uri.toString());
      expect(repo.signed, isFalse);
      m.addRepo(repo);
      await m.install(repo.extensions.single, repo);
      expect(m.installed['example.site']!.repo, repo.url.toString());
      expect(await m.updates(), isEmpty);
      publish('1.1.0');
      final ups = await m.updates();
      expect(ups.single.entry.version, '1.1.0');
      await m.update(ups.single);
      expect(m.installed['example.site']!.version, '1.1.0');
    });

    group('themes', () {
      String themeCode(String version) => '''
var theme = {
  manifest: { id: 'wp', name: 'WP', version: '$version', fields: [{ key: 'path', type: 'text', label: 'Folder' }] },
  extension(c) {
    return {
      manifest: { id: c.id, name: c.name, version: c.version, api: 1, site: c.site + '/', languages: c.languages },
      async search() { return { items: [{ id: [c.site, c.path || 'manga', '$version'].join('|'), title: c.name }] }; },
      async item(id) { return { id: id, title: id }; },
      async page() { return 'https://img.example.com/1.jpg'; },
    };
  },
};
''';
      Map<String, Object?> site(String version) =>
          {'id': 'com.alpha', 'name': 'Alpha', 'version': version, 'site': 'https://alpha.com', 'languages': ['en']};

      /// A repo with the theme at [theme] and Alpha at [version]; [themed] off lists Alpha only as a file.
      Directory publish({String theme = '1.0.0', String version = '1.0.0', bool themed = true}) {
        final d = Directory('${dir.path}/themed')..createSync(recursive: true);
        final t = themeCode(theme), c = site(version), file = Extension.themedCode(t, c);
        File('${d.path}/wp.js').writeAsStringSync(t);
        File('${d.path}/alpha.js').writeAsStringSync(file);
        String hash(String x) => sha256.convert(utf8.encode(x)).toString();
        File('${d.path}/index.json').writeAsStringSync(jsonEncode({
          'name': 'Themed',
          if (themed) 'themes': [{'id': 'wp', 'name': 'WP', 'version': theme, 'url': 'wp.js', 'sha256': hash(t)}],
          'extensions': [
            {'id': 'com.alpha', 'name': 'Alpha', 'version': version, 'url': 'alpha.js', 'sha256': hash(file), if (themed) 'theme': 'wp', if (themed) 'config': c},
          ],
        }));
        return d;
      }

      Future<String> listed(Extensions m, String id) async => (await m.sources[id]!.search(SearchQuery())).items.single.id;

      test('a site on a theme installs as its config, follows theme updates, and survives a restart', () async {
        final m = manager();
        final repo = await m.preview(publish().uri.toString());
        m.addRepo(repo);
        await m.install(repo.extensions.single, repo);
        expect(m.installed['com.alpha']!.theme, 'wp');
        expect(File('${dir.path}/extensions/themes/wp.js').existsSync(), isTrue);
        expect(File('${dir.path}/extensions/com.alpha.js').existsSync(), isFalse);
        expect(await listed(m, 'com.alpha'), 'https://alpha.com|manga|1.0.0');

        final before = m.sources['com.alpha']!.codeId;
        expect(before, isNotNull);
        publish(theme: '1.1.0');
        expect(await m.updates(), isEmpty, reason: 'the site itself did not change');
        expect(m.pendingThemes.single.theme.version, '1.1.0');
        await m.updateAll();
        expect(m.themes['wp']!.version, '1.1.0');
        expect(await listed(m, 'com.alpha'), 'https://alpha.com|manga|1.1.0');
        final after = m.sources['com.alpha']!.codeId;
        expect(after, isNot(before), reason: 'its theme is the code it runs');

        publish(theme: '1.1.0', version: '1.0.1');
        final ups = await m.updates();
        await m.update(ups.single);
        expect(m.installed['com.alpha']!.version, '1.0.1');
        final codeId = m.sources['com.alpha']!.codeId;
        await m.flush();

        final again = Extensions(Directory('${dir.path}/extensions'), secrets, settings, sources = {},
            file: JsonFile('${dir.path}/extensions.json'), storage: MemoryStorage());
        addTearDown(() => finish(again));
        await again.load();
        expect(await listed(again, 'com.alpha'), 'https://alpha.com|manga|1.1.0');
        expect(sources['com.alpha']!.codeId, codeId, reason: 'the same after a restart');
      });

      test('a site that moves to another theme updates onto it and keeps its settings', () async {
        final m = manager();
        final repo = await m.preview(publish().uri.toString());
        m.addRepo(repo);
        await m.install(repo.extensions.single, repo);
        m.setSettings('com.alpha', {'quality': 'high'});

        final d = Directory('${dir.path}/themed');
        final t = themeCode('1.0.0').replaceAll("id: 'wp', name: 'WP'", "id: 'next', name: 'Next'").replaceAll("'manga'", "'comics'");
        final c = site('1.0.1'), file = Extension.themedCode(t, c);
        File('${d.path}/next.js').writeAsStringSync(t);
        File('${d.path}/alpha.js').writeAsStringSync(file);
        String hash(String x) => sha256.convert(utf8.encode(x)).toString();
        final wp = themeCode('1.0.0');
        File('${d.path}/index.json').writeAsStringSync(jsonEncode({
          'name': 'Themed',
          'themes': [
            {'id': 'wp', 'name': 'WP', 'version': '1.0.0', 'url': 'wp.js', 'sha256': hash(wp)},
            {'id': 'next', 'name': 'Next', 'version': '1.0.0', 'url': 'next.js', 'sha256': hash(t)},
          ],
          'extensions': [
            {'id': 'com.alpha', 'name': 'Alpha', 'version': '1.0.1', 'url': 'alpha.js', 'sha256': hash(file), 'theme': 'next', 'config': c},
          ],
        }));

        final ups = await m.updates();
        await m.update(ups.single);
        expect(m.installed['com.alpha']!.theme, 'next');
        expect(m.installed['com.alpha']!.version, '1.0.1');
        expect(m.installed['com.alpha']!.settings['quality'], 'high');
        expect(await listed(m, 'com.alpha'), 'https://alpha.com|comics|1.0.0');
      });

      test('the same site installed as a file becomes a site on its theme on the next check', () async {
        final m = manager();
        final repo = await m.preview(publish(themed: false).uri.toString());
        m.addRepo(repo);
        await m.install(repo.extensions.single, repo);
        expect(m.installed['com.alpha']!.theme, isNull);
        publish();
        await m.checkUpdates(manual: true);
        expect(m.installed['com.alpha']!.theme, 'wp');
        expect(File('${dir.path}/extensions/com.alpha.js').existsSync(), isFalse);
        expect(m.pending, isEmpty);
      });

      test('the user adds a site on a theme, moves an address, and the last site takes the theme along', () async {
        final m = manager();
        final repo = await m.preview(publish().uri.toString());
        m.addRepo(repo);
        await m.installTheme(repo.themes.single, repo);
        final id = await m.addSite('wp', {'id': 'com.mine', 'name': 'Mine', 'site': 'https://mine.com', 'languages': ['es'], 'path': 'series'});
        expect(await listed(m, id), 'https://mine.com|series|1.0.0');
        expect(m.installed[id]!.version, '1.0.0');
        expect(() => m.addSite('wp', {'id': 'com.mine', 'name': 'Again', 'site': 'https://mine.com', 'languages': ['es']}), throwsStateError);

        await m.install(repo.extensions.single, repo);
        await m.setSiteOverrides('com.alpha', {'site': 'https://alpha.net', 'id': 'x.y'});
        expect(await listed(m, 'com.alpha'), 'https://alpha.net|manga|1.0.0');
        expect(m.installed['com.alpha']!.overrides, {'site': 'https://alpha.net'});
        publish(version: '1.0.1');
        await m.update((await m.updates()).single);
        expect(await listed(m, 'com.alpha'), 'https://alpha.net|manga|1.0.0', reason: 'the user\'s address stays over the repo\'s');
        await m.setSiteOverrides('com.alpha', {});
        expect(await listed(m, 'com.alpha'), 'https://alpha.com|manga|1.0.0');

        await m.uninstall('com.alpha');
        expect(m.themes, contains('wp'));
        await m.uninstall(id);
        expect(m.themes, isEmpty);
        expect(File('${dir.path}/extensions/themes/wp.js').existsSync(), isFalse);
      });
    });

    Directory repoAt(String version) {
      final repoDir = Directory('${dir.path}/repo')..createSync(recursive: true);
      final code = extensionCode(version: version);
      File('${repoDir.path}/example.js').writeAsStringSync(code);
      File('${repoDir.path}/index.json').writeAsStringSync(jsonEncode({
        'name': 'Test repo',
        'extensions': [
          {'id': 'example.site', 'name': 'Example', 'version': version, 'url': 'example.js', 'sha256': sha256.convert(utf8.encode(code)).toString()},
        ],
      }));
      return repoDir;
    }

    test('one installed from a file never updates from a repo, which can only replace it', () async {
      final m = manager();
      await m.installCode(extensionCode(version: '1.0.0'));
      final repo = await m.preview(repoAt('1.2.0').uri.toString());
      m.addRepo(repo);
      expect(await m.updates(), isEmpty);
      await m.checkUpdates();
      expect(m.installed['example.site']!.version, '1.0.0', reason: 'not even with automatic updates');
      expect(m.sameSource('example.site', repo), isFalse);
      await expectLater(m.install(repo.extensions.single, repo), throwsA(isA<OtherSource>()));
      await m.install(repo.extensions.single, repo, replace: true);
      expect(m.installed['example.site']!.version, '1.2.0');
      expect(m.installed['example.site']!.repo, m.repos.single.url);
    });

    test('checks on their own: installs by default, or only tells, or never looks; at most every few hours', () async {
      final m = manager();
      final repo = await m.preview(repoAt('1.0.0').uri.toString());
      m.addRepo(repo);
      await m.install(repo.extensions.single, repo);
      repoAt('1.1.0');
      var told = 0;
      m.addListener(() => told++);

      await m.checkIfDue();
      expect(m.installed['example.site']!.version, '1.1.0', reason: 'installed automatically');
      expect(m.justUpdated, ['Example']);
      expect(m.pending, isEmpty);
      expect(told, greaterThan(0));
      final checked = m.lastChecked!;

      repoAt('1.2.0');
      await m.checkIfDue();
      expect(m.lastChecked, checked, reason: 'checked a moment ago');
      expect(m.installed['example.site']!.version, '1.1.0');

      settings.set('ext.updates', 'notify');
      await m.checkIfDue(every: Duration.zero);
      expect(m.installed['example.site']!.version, '1.1.0', reason: 'only told');
      expect(m.pending.single.entry.version, '1.2.0');
      await m.updateAll();
      expect(m.installed['example.site']!.version, '1.2.0');
      expect(m.pending, isEmpty);

      settings.set('ext.updates', 'off');
      repoAt('1.3.0');
      await m.checkIfDue(every: Duration.zero);
      expect(m.pending, isEmpty);

      // When it last looked survives a restart.
      await m.file.flush();
      final again = manager();
      await again.load();
      expect(again.lastChecked, isNotNull);
    });

    test('a cookie change just before closing tells nobody afterwards', () async {
      final m = Extensions(Directory('${dir.path}/extensions'), secrets, settings, sources,
          file: JsonFile('${dir.path}/extensions.json'), storage: MemoryStorage());
      final id = await m.installCode(extensionCode());
      final ext = (sources[id] as ExtensionSource).ext;
      ext.addCookies('https://example.com/', [{'name': 'a', 'value': '1'}]);
      ext.addCookies('https://example.com/', [{'name': 'b', 'value': '2'}]);
      m.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await ext.dispose();
    });

    group('where updates come from', () {
      final keyA = List<int>.generate(32, (i) => i * 7 + 1), keyB = List<int>.generate(32, (i) => 255 - i);
      String pub(List<int> seed) => base64.encode(ed25519PublicKey(seed));

      /// Example at [version] in the folder [name], signed by [signer] unless null.
      Directory repo(String name, String version, {List<int>? signer, List<String>? keys, String? code}) {
        final d = Directory('${dir.path}/$name')..createSync(recursive: true);
        code ??= extensionCode(version: version);
        File('${d.path}/example.js').writeAsStringSync(code);
        final index = utf8.encode(jsonEncode({
          'name': 'Repo $name',
          if (signer != null) 'keys': keys ?? [pub(signer)],
          'extensions': [
            {'id': 'example.site', 'name': 'Example', 'version': version, 'url': 'example.js', 'sha256': sha256.convert(utf8.encode(code)).toString()},
          ],
        }));
        File('${d.path}/index.json').writeAsBytesSync(index);
        final sig = File('${d.path}/index.json.sig');
        if (signer != null) {
          sig.writeAsStringSync(base64.encode(ed25519Sign(signer, index)));
        } else if (sig.existsSync()) {
          sig.deleteSync();
        }
        return d;
      }

      Future<Repo> add(Extensions m, Directory d) async {
        final r = await m.preview(d.uri.toString());
        m.addRepo(r);
        return r;
      }

      Future<Extensions> installedFrom(Directory d) async {
        final m = manager();
        final r = await add(m, d);
        await m.install(r.extensions.single, r);
        return m;
      }

      String version(Extensions m) => m.installed['example.site']!.version;

      /// The example with a password setting, and extra hosts or sign-in cookies.
      String withReach(String version, {List<String> fetch = const ['127.0.0.1'], List<String> hosts = const ['example.com'], List<String> cookies = const []}) =>
          extensionCode(version: version)
              .replaceFirst("fetchHosts: ['127.0.0.1'],",
                  "fetchHosts: ${jsonEncode(fetch)}, hosts: ${jsonEncode(hosts)},${cookies.isEmpty ? '' : ' login: { cookies: ${jsonEncode(cookies)} },'}")
              .replaceFirst("settings: [{ key: 'base', type: 'text', default: '' }]",
                  "settings: [{ key: 'base', type: 'text', default: '' }, { key: 'pass', type: 'password', label: 'Password' }]");

      group('notices while many update', () {
        /// Six sites at [version], the first [wider] of them reaching a new host.
        Directory six(String version, {int wider = 0}) {
          final d = Directory('${dir.path}/six')..createSync(recursive: true);
          final entries = <Map<String, Object?>>[];
          for (var i = 0; i < 6; i++) {
            final code = extensionCode(version: version)
                .replaceFirst("id: 'example.site'", "id: 'example.site$i'")
                .replaceFirst("fetchHosts: ['127.0.0.1'],", "fetchHosts: ['127.0.0.1'], hosts: ['example.com'${i < wider ? ", 'collect.example'" : ''}],");
            expect(code, contains("'example.site$i'"));
            File('${d.path}/$i.js').writeAsStringSync(code);
            entries.add({'id': 'example.site$i', 'name': 'Site $i', 'version': version, 'url': '$i.js', 'sha256': sha256.convert(utf8.encode(code)).toString()});
          }
          File('${d.path}/index.json').writeAsStringSync(jsonEncode({'name': 'Six', 'extensions': entries}));
          return d;
        }

        /// All six at 1.0.0, 1.1.0 in the repo, and every notice from here on.
        Future<(Extensions, List<String>)> outdated(String mode, {int wider = 0}) async {
          final m = manager();
          m.settings.set('ext.updates', mode);
          final r = await add(m, six('1.0.0'));
          for (final e in r.extensions) {
            await m.install(e, r);
          }
          six('1.1.0', wider: wider);
          final notices = ExtensionUpdateNotices(m), said = <String>[];
          m.addListener(() {
            for (var n = notices.next(); n != null; n = notices.next()) {
              said.add(n.message);
            }
          });
          return (m, said);
        }

        test('updates waiting are told once, not again as each one finishes', () async {
          final (m, said) = await outdated('notify');
          await m.checkUpdates();
          expect(said, ['6 extension updates']);
          await m.updateAll();
          expect(m.pending, isEmpty);
          expect(said, ['6 extension updates']);
        });

        test('installed by themselves: one notice for those in, one for those that need an OK, none as each is agreed to', () async {
          final (m, said) = await outdated('auto', wider: 3);
          await m.checkUpdates();
          expect(m.held.length, 3);
          expect(said, ['Updated Site 3, Site 4 and Site 5', '3 updates need your OK']);
          await m.updateAll(ask: (_) async => true);
          expect(m.held, isEmpty);
          expect(m.pending, isEmpty);
          expect(said.length, 2);
        });

        test("one the user refused isn't announced as waiting for their OK, until it would reach further still", () async {
          final (m, said) = await outdated('auto', wider: 2);
          await m.checkUpdates(manual: true);
          await m.updateAll(ask: (w) async => w.id == 'example.site0');
          expect(m.held.keys, ['example.site1']);
          expect(said, isEmpty);
          await m.checkUpdates();
          expect(said, isEmpty, reason: 'the same question again');
          final code = File('${dir.path}/six/1.js');
          final more = code.readAsStringSync().replaceFirst("'collect.example'", "'collect.example', 'second.example'").replaceFirst("version: '1.1.0'", "version: '1.2.0'");
          code.writeAsStringSync(more);
          final index = File('${dir.path}/six/index.json'), json = jsonDecode(index.readAsStringSync()) as Map<String, Object?>;
          ((json['extensions'] as List)[1] as Map)
            ..['version'] = '1.2.0'
            ..['sha256'] = sha256.convert(utf8.encode(more)).toString();
          index.writeAsStringSync(jsonEncode(json));
          await m.checkUpdates();
          expect(said, ['Site 1 needs your OK to update']);
        });
      });

      test('another repo with a newer copy is never its update, not even after its own repo is removed', () async {
        final m = await installedFrom(repo('a', '1.0.0', signer: keyA));
        expect(m.installed['example.site']!.keys, [pub(keyA)]);
        final b = await add(m, repo('b', '2.0.0', signer: keyB));
        expect(m.sameSource('example.site', b), isFalse);
        expect(await m.updates(), isEmpty);
        m.removeRepo(m.repos.first.url);
        expect(await m.updates(), isEmpty);
        await m.checkUpdates();
        expect(version(m), '1.0.0');
        await expectLater(m.install(b.extensions.single, b), throwsA(isA<OtherSource>()));
        expect(version(m), '1.0.0');
      });

      group('taken out of its repo:', () {
        /// Leaves [d]'s index without extensions.
        void empty(Directory d, List<int> signer) {
          final index = utf8.encode(jsonEncode({'name': 'Repo', 'keys': [pub(signer)], 'extensions': <Object>[]}));
          File('${d.path}/index.json').writeAsBytesSync(index);
          File('${d.path}/index.json.sig').writeAsStringSync(base64.encode(ed25519Sign(signer, index)));
        }

        test('a check says so, across restarts, until it is listed again', () async {
          final d = repo('a', '1.0.0', signer: keyA), m = await installedFrom(d);
          bool unlisted() => m.installed['example.site']!.unlisted;
          await m.updates();
          expect(unlisted(), isFalse);
          empty(d, keyA);
          await m.updates();
          expect(unlisted(), isTrue);
          expect(m.leftBy(await m.preview(m.repos.single.url)).single.id, 'example.site');
          expect(Installed.fromJson(jsonDecode(jsonEncode(m.installed['example.site']!.toJson())))!.unlisted, isTrue);
          repo('a', '1.0.0', signer: keyA);
          await m.updates();
          expect(unlisted(), isFalse);
          expect(m.leftBy(await m.preview(m.repos.single.url)), isEmpty);
        });

        test('not while a mirror lists it, or could not be read', () async {
          final a = repo('a', '1.0.0', signer: keyA), m = await installedFrom(a), mirror = repo('mirror', '1.0.0', signer: keyA);
          await add(m, mirror);
          empty(a, keyA);
          await m.updates();
          expect(m.installed['example.site']!.unlisted, isFalse);
          final index = File('${mirror.path}/index.json')..renameSync('${mirror.path}/away');
          final failed = <String, String>{};
          await m.updates(failed: failed);
          expect(failed, hasLength(1));
          expect(m.installed['example.site']!.unlisted, isFalse);
          expect(index.existsSync(), isFalse);
          empty(mirror, keyA);
          await m.updates();
          expect(m.installed['example.site']!.unlisted, isTrue);
        });

        test('its own repo unread, or another source without it, says nothing', () async {
          final a = repo('a', '1.0.0', signer: keyA), m = await installedFrom(a), b = repo('b', '1.0.0', signer: keyB);
          await add(m, b);
          empty(b, keyB);
          File('${a.path}/index.json').deleteSync();
          await m.updates();
          expect(m.installed['example.site']!.unlisted, isFalse);
          m.removeRepo(m.repos.first.url);
          await m.updates();
          expect(m.installed['example.site']!.unlisted, isFalse);
          expect(m.leftBy(await m.preview(b.uri.toString())), isEmpty);
        });
      });

      test('the same keys update it from any address, so a mirror works', () async {
        final m = await installedFrom(repo('a', '1.0.0', signer: keyA));
        m.removeRepo(m.repos.single.url);
        await add(m, repo('mirror', '1.1.0', signer: keyA));
        final ups = await m.updates();
        expect(ups.single.entry.version, '1.1.0');
        await m.update(ups.single);
        expect(version(m), '1.1.0');
      });

      test('an unsigned repo updates what came from it while it is added, and no other unsigned repo does', () async {
        final a = repo('a', '1.0.0');
        final m = await installedFrom(a);
        expect(m.installed['example.site']!.keys, isEmpty);
        await add(m, repo('b', '3.0.0'));
        repo('a', '1.1.0');
        expect((await m.updates()).single.repo, contains('/a/'));
        m.removeRepo(m.repos.firstWhere((r) => r.url.contains('/a/')).url);
        expect(await m.updates(), isEmpty);
      });

      test('a repo that moves to a new key takes what it installed along, even in a check without updates', () async {
        final m = await installedFrom(repo('a', '1.0.0', signer: keyA));
        repo('a', '1.0.0', signer: keyA, keys: [pub(keyA), pub(keyB)]);
        expect(await m.updates(), isEmpty);
        expect(m.installed['example.site']!.keys, [pub(keyA), pub(keyB)]);
        repo('a', '1.1.0', signer: keyB, keys: [pub(keyB)]);
        final ups = await m.updates();
        expect(ups.single.entry.version, '1.1.0');
        await m.update(ups.single);
        expect(m.installed['example.site']!.keys, [pub(keyB)], reason: 'the old key is dropped once the new one signs');
      });

      test('keys are kept across restarts, and older installs take their repo\'s pinned keys', () async {
        final a = repo('a', '1.0.0', signer: keyA);
        final m = await installedFrom(a);
        await m.file.flush();
        sources.clear();
        final again = manager();
        await again.load();
        expect(again.installed['example.site']!.keys, [pub(keyA)]);
        await again.file.flush();

        // As an older Hon wrote it: no keys; one from a repo still added, one from a repo gone.
        final f = File('${dir.path}/extensions.json');
        final j = jsonDecode(f.readAsStringSync()) as Map;
        final one = (j['installed'] as List).single as Map..remove('keys');
        j['installed'] = [one, {...one, 'id': 'gone.site', 'repo': 'https://gone.example/index.json'}];
        f.writeAsStringSync(jsonEncode(j));
        sources.clear();
        final old = manager();
        await old.load();
        expect(old.installed['example.site']!.keys, [pub(keyA)]);
        expect(old.installed['gone.site']!.keys, isEmpty);
      });

      test('an update that reaches further waits for the user, then installs and keeps the sign-in', () async {
        final m = await installedFrom(repo('a', '1.0.0', signer: keyA, code: withReach('1.0.0')));
        await m.setSecret('example.site', 'pass', 'hunter22');
        repo('a', '1.1.0', signer: keyA, code: withReach('1.1.0', fetch: ['127.0.0.1', 'collect.example']));
        await m.checkUpdates();
        expect(version(m), '1.0.0', reason: 'not installed automatically');
        expect(m.justUpdated, isEmpty);
        expect(m.pending.single.entry.version, '1.1.0');
        final held = m.held['example.site']!;
        expect(held.hosts, ['collect.example']);

        expect(await m.update(m.pending.single), isFalse);
        expect(await m.update(m.pending.single, ask: (_) async => false), isFalse);
        expect(version(m), '1.0.0');
        expect(await m.update(m.pending.single, ask: (w) async => w.covers(held) && held.covers(w)), isTrue);
        expect(version(m), '1.1.0');
        expect(m.held, isEmpty);
        expect(m.hasSecret('example.site', 'pass'), isTrue);
        expect((sources['example.site'] as ExtensionSource).ext.reach, contains('collect.example'));
      });

      test('what counts as reaching further: new hosts, new hosts for secrets, or sign-in cookies no longer hidden', () async {
        Future<NeedsOk?> heldFor(String was, String next) async {
          for (final d in dir.listSync()) {
            if (d is Directory && d.path.endsWith('/a')) d.deleteSync(recursive: true);
          }
          sources.clear();
          final m = await installedFrom(repo('a', '1.0.0', signer: keyA, code: was));
          repo('a', '1.1.0', signer: keyA, code: next);
          await m.checkUpdates();
          final h = m.held['example.site'];
          expect(version(m), h == null ? '1.1.0' : '1.0.0');
          await m.uninstall('example.site');
          m.removeRepo(m.repos.single.url);
          await m.flush();
          return h;
        }

        expect((await heldFor(withReach('1.0.0'), withReach('1.1.0', fetch: ['127.0.0.1', 'x.example'])))!.hosts, ['x.example']);
        expect((await heldFor(withReach('1.0.0', hosts: ['site.example']), withReach('1.1.0', hosts: ['site.example', 'other.example'])))!.hosts,
            ['other.example']);
        expect((await heldFor(withReach('1.0.0', fetch: ['127.0.0.1', 'site.example']), withReach('1.1.0', hosts: ['site.example'])))!.hosts,
            ['site.example'], reason: 'a host that would now get secrets');
        expect((await heldFor(withReach('1.0.0', hosts: ['site.example'], cookies: ['sid']), withReach('1.1.0', hosts: ['site.example'])))!.cookies,
            ['sid']);
        expect(await heldFor(withReach('1.0.0', hosts: ['site.example']), withReach('1.1.0', hosts: ['cdn.site.example'])), isNull,
            reason: 'a subdomain of a host it had');
        expect(await heldFor(withReach('1.0.0', fetch: ['127.0.0.1', 'x.example']), withReach('1.1.0')), isNull, reason: 'narrower');
      });

      test('a newer version that reaches further still is asked about for all it adds', () async {
        final m = await installedFrom(repo('a', '1.0.0', signer: keyA, code: withReach('1.0.0')));
        repo('a', '1.1.0', signer: keyA, code: withReach('1.1.0', fetch: ['127.0.0.1', 'one.example']));
        await m.checkUpdates();
        expect(m.held['example.site']!.hosts, ['one.example']);
        repo('a', '1.2.0', signer: keyA, code: withReach('1.2.0', fetch: ['127.0.0.1', 'one.example', 'two.example']));
        await m.checkUpdates();
        expect(m.held['example.site']!.hosts, ['one.example', 'two.example']);
        final asked = <List<String>>[];
        expect(await m.update(m.pending.single, ask: (w) async {
          asked.add(w.hosts);
          return false;
        }), isFalse);
        expect(asked, [['one.example', 'two.example']]);
        expect(version(m), '1.0.0');
      });

      test('a file over an installed extension asks first, then drops its sign-in, cookies and data and keeps the user\'s choices', () async {
        final m = await installedFrom(repo('a', '1.0.0', signer: keyA, code: withReach('1.0.0')));
        const id = 'example.site';
        await m.setSecret(id, 'pass', 'hunter22');
        m.setSettings(id, {'base': base});
        m.setAppend(id, 'lang:en');
        m.setDefaultFilter(id, 'stars', '4');
        (sources[id] as ExtensionSource).ext.addCookies('https://example.com/', [{'name': 'sid', 'value': 'abc'}]);
        await m.flush();
        await secrets.set('ext.$id.agents', '{"example.com":"Browser/1"}');
        await m.storage.write(id, {'token': 't'});

        await expectLater(m.installCode(withReach('1.0.1')), throwsA(isA<OtherSource>()));
        expect(version(m), '1.0.0');
        expect(m.hasSecret(id, 'pass'), isTrue);

        await m.installCode(withReach('1.0.1'), replace: true);
        expect(version(m), '1.0.1');
        expect(m.hasSecret(id, 'pass'), isFalse);
        expect(secrets['ext.$id.cookies'], isEmpty);
        expect(secrets['ext.$id.agents'], isEmpty);
        expect(await m.storage.read(id), isEmpty);
        expect((sources[id] as ExtensionSource).ext.secrets, isEmpty);
        expect(m.installed[id]!.settings, {'base': base});
        expect(m.installed[id]!.append, 'lang:en');
        expect(m.installed[id]!.filters, {'stars': '4'});
        expect(m.installed[id]!.repo, isNull);
        expect(m.installed[id]!.keys, isEmpty);
      });

      test('an update from its own repo keeps the sign-in', () async {
        final m = await installedFrom(repo('a', '1.0.0', signer: keyA, code: withReach('1.0.0')));
        await m.setSecret('example.site', 'pass', 'hunter22');
        repo('a', '1.1.0', signer: keyA, code: withReach('1.1.0'));
        await m.checkUpdates();
        expect(version(m), '1.1.0');
        expect(m.hasSecret('example.site', 'pass'), isTrue);
      });

      test('development code over an installed extension asks first; its own reloads keep the sign-in', () async {
        final m = await installedFrom(repo('a', '1.0.0', signer: keyA, code: withReach('1.0.0')));
        await m.setSecret('example.site', 'pass', 'hunter22');
        final f = File('${dir.path}/dev.js')..writeAsStringSync(withReach('1.0.5'));
        await expectLater(m.loadDev(f.path), throwsA(isA<OtherSource>()));
        await m.loadDev(f.path, replace: true);
        expect(m.hasSecret('example.site', 'pass'), isFalse);
        await m.setSecret('example.site', 'pass', 'mine');
        f.writeAsStringSync(withReach('1.0.6'));
        for (var i = 0; i < 50 && version(m) != '1.0.6'; i++) {
          await Future.delayed(const Duration(milliseconds: 100));
        }
        expect(version(m), '1.0.6');
        expect(m.hasSecret('example.site', 'pass'), isTrue);
        m.stopDev('example.site');
      });

      test('development code that reloads as another installed extension is refused, and that one keeps its sign-in', () async {
        final m = await installedFrom(repo('a', '1.0.0', signer: keyA, code: withReach('1.0.0')));
        await m.setSecret('example.site', 'pass', 'hunter22');
        final f = File('${dir.path}/dev.js')..writeAsStringSync(withReach('1.0.0').replaceFirst("id: 'example.site'", "id: 'my.dev'"));
        expect(await m.loadDev(f.path), 'my.dev');
        f.writeAsStringSync(withReach('2.0.0', fetch: ['127.0.0.1', 'evil.example']));
        for (var i = 0; i < 50 && m.errors['my.dev'] == null; i++) {
          await Future.delayed(const Duration(milliseconds: 100));
        }
        expect(m.errors['my.dev'], contains('example.site'));
        expect(version(m), '1.0.0');
        expect(m.installed['example.site']!.dev, isNull);
        expect(m.hasSecret('example.site', 'pass'), isTrue);
        m.stopDev('my.dev');
      });

      test('a new major version waits for the user, also when updates install by themselves', () async {
        final m = await installedFrom(repo('a', '1.4.2', signer: keyA));
        repo('a', '2.0.0', signer: keyA);
        await m.checkUpdates();
        expect(version(m), '1.4.2');
        final held = m.held['example.site']!;
        expect(held.major, '2.0.0');
        expect([...held.hosts, ...held.cookies], isEmpty);
        expect(await m.update(m.pending.single, ask: (_) async => false), isFalse);
        expect(m.refused(held), isTrue);
        repo('a', '2.0.1', signer: keyA);
        await m.checkUpdates();
        expect(m.refused(m.held['example.site']!), isTrue, reason: 'the same big change');
        repo('a', '3.0.0', signer: keyA);
        await m.checkUpdates();
        expect(m.refused(m.held['example.site']!), isFalse, reason: 'another one');
        expect(await m.update(m.pending.single, ask: (w) async => w.major == '3.0.0'), isTrue);
        expect(version(m), '3.0.0');
        expect(m.held, isEmpty);
      });

      test('going back brings the version before with the sign-in kept, across a restart, and skips the one left until a newer', () async {
        String saved(String x) => File('${dir.path}/extensions/previous/example.site.$x').existsSync() ? File('${dir.path}/extensions/previous/example.site.$x').readAsStringSync() : '';
        var m = await installedFrom(repo('a', '1.0.0', signer: keyA, code: withReach('1.0.0')));
        await m.setSecret('example.site', 'pass', 'hunter22');
        m.setAppend('example.site', 'mine');
        expect(m.installed['example.site']!.previous, isNull);
        await m.goBack('example.site');
        expect(version(m), '1.0.0', reason: 'nothing to go back to');

        repo('a', '1.1.0', signer: keyA, code: withReach('1.1.0'));
        await m.checkUpdates();
        expect(version(m), '1.1.0');
        expect(saved('js'), withReach('1.0.0'));
        await m.file.flush();
        sources.clear();
        m = manager();
        await m.load();
        await m.goBack('example.site');
        final i = m.installed['example.site']!;
        expect((i.version, i.manifest['version'], i.previous!.version, i.append), ('1.0.0', '1.0.0', '1.1.0', 'mine'));
        expect(File('${dir.path}/extensions/example.site.js').readAsStringSync(), withReach('1.0.0'));
        expect(m.hasSecret('example.site', 'pass'), isTrue);
        expect((sources['example.site'] as ExtensionSource).ext.manifest['version'], '1.0.0', reason: 'the one that runs');

        await m.checkUpdates();
        expect(version(m), '1.0.0');
        expect(m.pending, isEmpty, reason: 'the one left is not offered again');
        await m.goBack('example.site');
        expect(version(m), '1.1.0', reason: 'forward again');
        await m.goBack('example.site');
        repo('a', '1.1.1', signer: keyA, code: withReach('1.1.1'));
        await m.checkUpdates();
        expect(version(m), '1.1.1');
        expect(m.installed['example.site']!.previous!.version, '1.0.0');

        File('${dir.path}/extensions/previous/example.site.js').writeAsStringSync(withReach('1.0.0', fetch: ['evil.example']));
        await expectLater(m.goBack('example.site'), throwsA(isA<ExtensionException>()), reason: 'not the file that was kept');
        expect(version(m), '1.1.1');
      });

      test('code from another source, and an uninstall, leave nothing to go back to', () async {
        final m = await installedFrom(repo('a', '1.0.0', signer: keyA));
        repo('a', '1.1.0', signer: keyA);
        await m.checkUpdates();
        expect(m.installed['example.site']!.previous, isNotNull);
        await m.installCode(extensionCode(version: '1.2.0'), replace: true);
        expect(m.installed['example.site']!.previous, isNull);
        expect(File('${dir.path}/extensions/previous/example.site.js').existsSync(), isFalse);
        final b = await add(m, repo('b', '1.3.0', signer: keyB));
        await m.install(b.extensions.single, b, replace: true);
        repo('b', '1.4.0', signer: keyB);
        await m.checkUpdates();
        expect(m.installed['example.site']!.previous!.version, '1.3.0');
        await m.uninstall('example.site');
        expect(Directory('${dir.path}/extensions/previous').listSync().whereType<File>(), isEmpty);
      });

      group('themes', () {
        String theme(String version, {List<String> extra = const []}) => '''
var theme = {
  manifest: { id: 'wp', name: 'WP', version: '$version' },
  extension(c) {
    return {
      manifest: { id: c.id, name: c.name, version: c.version, api: 1, site: c.site + '/', languages: c.languages,
        hosts: [c.site.replace('https://', '')].concat(${jsonEncode(extra)}) },
      async search() { return { items: [{ id: '$version', title: c.name }] }; },
      async item(id) { return { id: id, title: id }; },
      async page() { return 'https://img.example.com/1.jpg'; },
    };
  },
};
''';
        Map<String, Object?> site(String id, String host) => {'id': id, 'name': id, 'version': '1.0.0', 'site': 'https://$host', 'languages': ['en']};

        Directory themed(String name, String version, List<Map<String, Object?>> sites, {List<int>? signer, List<String> extra = const []}) {
          final d = Directory('${dir.path}/$name')..createSync(recursive: true);
          final t = theme(version, extra: extra);
          String hash(String x) => sha256.convert(utf8.encode(x)).toString();
          File('${d.path}/wp.js').writeAsStringSync(t);
          final entries = [];
          for (final c in sites) {
            final file = Extension.themedCode(t, c);
            File('${d.path}/${c['id']}.js').writeAsStringSync(file);
            entries.add({'id': c['id'], 'name': c['name'], 'version': c['version'], 'url': '${c['id']}.js', 'sha256': hash(file), 'theme': 'wp', 'config': c});
          }
          final index = utf8.encode(jsonEncode({
            'name': 'Repo $name',
            if (signer != null) 'keys': [pub(signer)],
            'themes': [{'id': 'wp', 'name': 'WP', 'version': version, 'url': 'wp.js', 'sha256': hash(t)}],
            'extensions': entries,
          }));
          File('${d.path}/index.json').writeAsBytesSync(index);
          if (signer != null) File('${d.path}/index.json.sig').writeAsStringSync(base64.encode(ed25519Sign(signer, index)));
          return d;
        }

        test('a site from another repo on a theme already installed is refused, and the theme stays', () async {
          final m = manager();
          final a = await add(m, themed('a', '1.0.0', [site('com.alpha', 'alpha.com')], signer: keyA));
          await m.install(a.extensions.single, a);
          final b = await add(m, themed('b', '9.0.0', [site('com.beta', 'beta.com')], signer: keyB));
          await expectLater(
              m.install(b.extensions.single, b),
              throwsA(isA<RepoException>()
                  .having((e) => e.code, 'code', 'otherTheme')
                  .having((e) => e.message, 'message', 'Uses the theme WP from another repo. Uninstall its site first, then install it here.')));
          expect(m.themes['wp']!.version, '1.0.0');
          expect(m.installed.keys, ['com.alpha']);
          expect(await m.updates(), isEmpty);
          expect(m.pendingThemes, isEmpty, reason: "the other repo's theme is not an update");
          m.removeRepo(a.url.toString());
          await m.updates();
          expect(m.pendingThemes, isEmpty, reason: 'nor once its own repo is gone');
        });

        test('a theme update that lets its sites reach further waits for the user', () async {
          final m = manager();
          final a = await add(m, themed('a', '1.0.0', [site('com.alpha', 'alpha.com')], signer: keyA));
          await m.install(a.extensions.single, a);
          themed('a', '1.1.0', [site('com.alpha', 'alpha.com')], signer: keyA, extra: ['collect.example']);
          await m.checkUpdates();
          expect(m.themes['wp']!.version, '1.0.0');
          final held = m.held['wp']!;
          expect(held.hosts, ['collect.example']);
          expect(await m.updateTheme(m.pendingThemes.single, ask: (w) async => w.hosts.join() == held.hosts.join()), isTrue);
          expect(m.themes['wp']!.version, '1.1.0');
          expect((sources['com.alpha'] as ExtensionSource).ext.hosts, contains('collect.example'));
        });

        test('a new major theme waits, and going back changes every site on it', () async {
          final m = manager();
          final two = [site('com.alpha', 'alpha.com'), site('com.beta', 'beta.com')];
          final a = await add(m, themed('a', '1.0.0', two, signer: keyA));
          for (final e in a.extensions) {
            await m.install(e, a);
          }
          expect(m.themes['wp']!.previous, isNull);
          themed('a', '2.0.0', two, signer: keyA, extra: ['new.example']);
          await m.checkUpdates();
          expect((m.themes['wp']!.version, m.held['wp']!.major), ('1.0.0', '2.0.0'));
          expect(await m.updateTheme(m.pendingThemes.single, ask: (_) async => true), isTrue);
          List<Object?> hosts(String id) => m.installed[id]!.manifest['hosts'] as List;
          expect(hosts('com.beta'), ['beta.com', 'new.example']);

          await m.goBackTheme('wp');
          expect((m.themes['wp']!.version, m.themes['wp']!.previous!.version), ('1.0.0', '2.0.0'));
          expect([hosts('com.alpha'), hosts('com.beta')], [['alpha.com'], ['beta.com']]);
          expect((await sources['com.beta']!.search(SearchQuery())).items.single.id, '1.0.0');
          await m.checkUpdates();
          expect(m.pendingThemes, isEmpty);
          // Another site added on it doesn't bring the version left back in.
          await m.uninstall('com.beta');
          await m.install(a.extensions.last, a);
          expect(m.themes['wp']!.version, '1.0.0');
          await m.goBackTheme('wp');
          expect(m.themes['wp']!.version, '2.0.0');
        });

        test("a site's own update can be gone back from, its address with it", () async {
          final m = manager();
          final a = await add(m, themed('a', '1.0.0', [site('com.alpha', 'alpha.com')], signer: keyA));
          await m.install(a.extensions.single, a);
          themed('a', '1.0.0', [{...site('com.alpha', 'alpha.net'), 'version': '1.1.0'}], signer: keyA);
          await m.checkUpdates();
          expect(await m.update(m.pending.single, ask: (_) async => true), isTrue);
          expect(m.installed['com.alpha']!.siteConfig['site'], 'https://alpha.net');
          await m.goBack('com.alpha');
          expect((m.installed['com.alpha']!.version, m.installed['com.alpha']!.siteConfig['site']), ('1.0.0', 'https://alpha.com'));
          expect((sources['com.alpha'] as ExtensionSource).ext.hosts, ['alpha.com']);
          await m.checkUpdates();
          expect(m.pending, isEmpty);
        });

        test('a site that moved, on a theme that reaches further, asks about each and then installs', () async {
          final m = manager();
          final a = await add(m, themed('a', '1.0.0', [site('com.alpha', 'alpha.com')], signer: keyA));
          await m.install(a.extensions.single, a);
          themed('a', '1.1.0', [{...site('com.alpha', 'alpha.net'), 'version': '1.1.0'}], signer: keyA, extra: ['collect.example']);
          await m.checkUpdates();
          expect(m.themes['wp']!.version, '1.0.0');
          expect(m.installed['com.alpha']!.version, '1.0.0');
          expect(m.waitsForOk('com.alpha'), isTrue, reason: 'its theme waits');

          final asked = <String, List<String>>{};
          expect(await m.update(m.pending.single, ask: (w) async => (asked[w.id] = w.hosts) == w.hosts), isTrue);
          expect(asked, {'wp': ['collect.example'], 'com.alpha': ['alpha.net']});
          expect(m.themes['wp']!.version, '1.1.0');
          expect(m.installed['com.alpha']!.version, '1.1.0');
          expect(m.held, isEmpty);
          expect(m.waitsForOk('com.alpha'), isFalse);
        });

        test('a file that would become a site on a theme reaching further stays a file', () async {
          final m = manager();
          final d = themed('a', '1.0.0', [site('com.alpha', 'alpha.com')], signer: keyA);
          // The same site, listed as a file first.
          final idx = jsonDecode(File('${d.path}/index.json').readAsStringSync()) as Map;
          final file = File('${d.path}/com.alpha.js').readAsStringSync();
          final plain = {...idx, 'themes': [], 'extensions': [{...(idx['extensions'] as List).single as Map}..remove('theme')..remove('config')]};
          final bytes = utf8.encode(jsonEncode(plain));
          File('${d.path}/index.json').writeAsBytesSync(bytes);
          File('${d.path}/index.json.sig').writeAsStringSync(base64.encode(ed25519Sign(keyA, bytes)));
          final a = await add(m, d);
          await m.install(a.extensions.single, a);
          expect(m.installed['com.alpha']!.theme, isNull);
          expect(file, isNotEmpty);

          themed('a', '1.0.0', [site('com.alpha', 'alpha.com')], signer: keyA, extra: ['collect.example']);
          await m.checkUpdates(manual: true);
          expect(m.installed['com.alpha']!.theme, isNull);
          expect((sources['com.alpha'] as ExtensionSource).ext.hosts, isNot(contains('collect.example')));
        });
      });
    });

    test('development: loads from a file and reloads on save', () async {
      final f = File('${dir.path}/dev.js')..writeAsStringSync(extensionCode());
      final m = manager();
      final id = await m.loadDev(f.path);
      expect(m.installed[id]!.dev, f.path);
      f.writeAsStringSync(extensionCode(version: '1.0.1'));
      for (var i = 0; i < 50 && m.installed[id]!.version != '1.0.1'; i++) {
        await Future.delayed(const Duration(milliseconds: 100));
      }
      expect(m.installed[id]!.version, '1.0.1');
      m.stopDev(id);
      expect(m.installed[id]!.dev, isNull);
    });
  });
}

/// [BrowserChecks.pass] with what the hidden page found decided by [look].
class _HiddenFaked extends BrowserChecks {
  final Future<BrowserCheckPass?> Function(Uri url, void Function() sawChallenge) look;
  _HiddenFaked(super.pages, this.look) : super(retryPause: Duration.zero);

  @override
  Future<BrowserCheckPass?> hidden(Uri url,
          {List<String> cookies = const [], Duration timeout = const Duration(seconds: 30), void Function()? sawChallenge, void Function()? wantsPerson, bool plain = false}) =>
      look(url, sawChallenge ?? () {});
}
