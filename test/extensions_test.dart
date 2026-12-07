import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:extension_engine/extension_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/unscramble.dart';
import 'package:image/image.dart' as img;
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/store.dart';
import 'package:hon/extensions/extension_source.dart';
import 'package:hon/extensions/extensions.dart';
import 'package:hon/extensions/protocol.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/extensions_screen.dart' show checkTimes;
import 'package:hon/ui/web_login.dart';

// A made-up site served from loopback, and an extension for it written to the protocol.

late HttpServer server;
late String base;
final favorites = <String, String>{}; // id -> folder

Future<void> serve(HttpRequest r) async {
  final res = r.response..headers.contentType = ContentType.json;
  final q = r.uri.queryParameters;
  switch (r.uri.path) {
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
      expect(() => checkHonManifest(m({'capabilities': ['teleport']})), bad('unknown capability'));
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

    Extensions manager() {
      final m = Extensions(Directory('${dir.path}/extensions'), secrets, settings, sources,
          file: JsonFile('${dir.path}/extensions.json'), storage: MemoryStorage());
      addTearDown(m.dispose);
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

    test("hidden pages and a site's own check go through the app", () async {
      final m = manager();
      final id = await m.installCode(extensionCode());
      Extension ext() => (sources[id] as ExtensionSource).ext;

      expect(await ext().call('keyPage'), contains('Hon has none on this device'));
      final runs = <BrowserRun>[];
      m.browserRun = (r, _) async {
        runs.add(r);
        return '{"kid":"k"}';
      };
      expect(await ext().call('keyPage'), {'kid': 'k'});
      expect(runs.single.html, '<p>');

      final asked = <List<String>>[];
      m.browserCheck = (name, url, cookies, {required show}) async {
        asked.add(cookies);
        return (cookies: [{'name': 'pass', 'value': '1'}], userAgent: 'Browser/1');
      };
      expect(await ext().call('ownCheck'), 'passed');
      expect(asked, [['pass']]);
      expect(ext().agentFor(Uri.parse('https://127.0.0.1/x')), 'Browser/1');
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
      m.browserCheck = (name, url, _, {required show}) async {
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

    // Like Mihon, checks run in a web view nobody sees; one that needs a person waits for the user to
    // open it from the error instead of jumping in front of them.
    test('browser checks: out of sight first; one that needs a person opens when asked', () async {
      final m = manager();
      final id = await m.installCode(extensionCode());
      m.setSettings(id, {'base': base});
      Extension ext() => (sources[id] as ExtensionSource).ext;
      final host = Uri.parse(base).host;
      webLoginForTests = true;
      hiddenRetryPause = Duration.zero;
      addTearDown(() {
        webLoginForTests = null;
        fakeHiddenCheck = fakeBrowserCheck = null;
        hiddenRetryPause = const Duration(seconds: 3);
      });
      final seen = <String>[];
      BrowserCheckPass passed() => (cookies: [{'name': 'cf_clearance', 'value': 'ok', 'domain': host}], userAgent: 'Browser/1');
      var hiddenPasses = false, secondPasses = false, challenge = false;
      fakeHiddenCheck = (url, _, sawChallenge) async {
        seen.add('hidden');
        if (challenge) sawChallenge();
        return hiddenPasses || secondPasses && seen.where((s) => s == 'hidden').length == 2 ? passed() : null;
      };
      fakeBrowserCheck = (url, _) async {
        seen.add('shown');
        return passed();
      };
      void forget() {
        for (final c in [...ext().cookies]) {
          if (c['name'] != 'cf_clearance') continue;
          ext().addCookies('https://${c['domain']}/', [
            {'name': c['name'], 'value': '', 'domain': c['domain'], 'path': c['path'], 'maxAge': 0},
          ]);
        }
      }

      var open = false;
      m.browserCheck = (name, url, cookies, {required show}) =>
          passBrowserCheck(() => null, name, url, cookies, show: show, openWhenNeeded: open);

      expect(await ext().call('guarded'), contains('wants a person'));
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
      expect(Installed.fromJson(m.installed[id]!.toJson())!.checks[host], m.installed[id]!.checks[host], reason: 'kept across restarts');

      // A check that hung on the first look passes on the second.
      forget();
      seen.clear();
      hiddenPasses = false;
      secondPasses = true;
      expect(await ext().call('guarded'), 'through');
      expect(seen, ['hidden', 'hidden']);
      secondPasses = false;

      // One that sat on its challenge (Cloudflare's checkbox) wants a person: no second wait.
      forget();
      seen.clear();
      challenge = true;
      expect(await ext().call('guarded'), contains('wants a person'));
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

      await again.installCode(extensionCode(version: '1.0.1'));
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

    test('one installed from a file updates from a repo that has it, and comes from that repo after', () async {
      final m = manager();
      await m.installCode(extensionCode(version: '1.0.0'));
      final repoDir = repoAt('1.0.0');
      m.addRepo(await m.preview(repoDir.uri.toString()));
      expect(await m.updates(), isEmpty, reason: 'same version');
      repoAt('1.2.0');
      final ups = await m.updates();
      expect(ups.single.entry.version, '1.2.0');
      await m.update(ups.single);
      expect(m.installed['example.site']!.version, '1.2.0');
      expect(m.installed['example.site']!.repo, m.repos.single.url);
    });

    test('checks on their own: installs by default, or only tells, or never looks; at most every few hours', () async {
      final m = manager();
      await m.installCode(extensionCode(version: '1.0.0'));
      m.addRepo(await m.preview(repoAt('1.0.0').uri.toString()));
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
