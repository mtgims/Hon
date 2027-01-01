import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:extension_engine/extension_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/background.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/work.dart';
import 'package:hon/extensions/checkup.dart';
import 'package:hon/extensions/extension_source.dart';
import 'package:hon/extensions/protocol.dart';
import 'package:hon/extensions/checkup_run.dart';
import 'package:hon/ui/checkup_screen.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

late HttpServer server;
late String base;

/// Requests to /busy.
var busy = 0;

// Cloudflare's, cut down to what tells it apart.
const blockPage = '<!DOCTYPE html><html><head><title>Attention Required! | Cloudflare</title></head><body><div id="cf-error-details">'
    '<h1>Sorry, you have been blocked</h1><h2>You are unable to access site.test</h2></div>'
    '<script src="/cdn-cgi/challenge-platform/scripts/jsd/main.js"></script></body></html>';

// A series site: three titles a page, two pages; title 1 has three chapters of four pages.
Future<void> serve(HttpRequest r) async {
  final res = r.response..headers.contentType = ContentType.json;
  final q = r.uri.queryParameters;
  switch (r.uri.path) {
    case '/list' || '/picky' || '/blind':
      final page = int.parse(q['page'] ?? '1');
      // With a search, /picky never finds title 1 and /blind finds nothing.
      final skip = (q['q'] ?? '').isEmpty ? 0 : (r.uri.path == '/picky' ? 1 : (r.uri.path == '/blind' ? 3 : 0));
      res.write(jsonEncode({
        'items': [for (var i = 1 + skip; i <= 3; i++) {'id': '${page * 10 + i - 10}', 'title': 'Moon River ${page * 10 + i - 10}'}],
        'more': page < 2,
        'q': q['q'],
      }));
    case '/deaf':
      res.write(jsonEncode({'items': [for (var i = 1; i <= 12; i++) {'id': '$i', 'title': 'Moon River $i'}], 'more': false}));
    case '/six':
      res.write(jsonEncode({'items': [for (var i = 1; i <= 6; i++) {'id': '$i', 'title': 'Moon River $i'}], 'more': false}));
    case '/img':
      if (q['ref'] != null && r.headers.value('referer') != 'https://series.test/') {
        res.statusCode = 403;
        break;
      }
      res
        ..headers.contentType = ContentType('image', 'png')
        ..add(png);
    case '/blocked':
      res
        ..statusCode = 403
        ..headers.set('cf-mitigated', 'challenge');
    case '/refused':
      res.statusCode = 403;
    case '/busy':
      busy++;
      res
        ..statusCode = 429
        ..headers.set('retry-after', '3600');
    case '/walled':
      res
        ..statusCode = 403
        ..headers.contentType = ContentType.html
        ..write(blockPage);
    case '/walledsearch':
      if ((q['q'] ?? '').isEmpty) {
        res.write(jsonEncode({'items': [{'id': '1', 'title': 'Moon River'}, {'id': '2', 'title': 'Red Sky'}], 'more': false}));
      } else {
        res
          ..statusCode = 403
          ..write(blockPage);
      }
  }
  await res.close();
}

// [lost]: other titles' chapters point at images that are gone ('gone'), or the extension says
// so itself ('explained'). [firstLost]: the first title's first chapter is lost, and the extension
// says so ('one') or every chapter of it is ('all'). [empty]: titles, by id, the site lists
// without chapters; [gone]: titles whose images are gone.
String code({String? at, String hosts = "'127.0.0.1'", String firstLost = '', bool reversed = false, bool brokenLink = false, String path = '/list', bool login = false, bool referer = false, String lost = '', bool noCover = false, List<String> empty = const [], List<String> gone = const [], List<String> removed = const []}) => '''
var extension = {
  manifest: {
    id: 'test.series', name: 'Series', version: '2.1.0', api: 1, fetchHosts: [$hosts],
    links: [{ match: '^https://series\\\\.test/t/(\\\\d+)', id: '\$1' }],
    feeds: [{ key: 'hot', label: 'Hot' }],
    capabilities: ['suggest'],
    ${referer ? "images: [{ host: '127.0.0.1', headers: { Referer: 'https://series.test/' } }]," : ''}
    filters: [{ key: 'done', type: 'toggle', label: 'Finished only' }],
  },
  async search(query, cursor) {
    if ($login) throw host.error('login', 'Sign in first');
    var r = await host.fetch('${at ?? base}$path', { query: { page: cursor || 1, q: query.text } });
    if (r.status === 429) throw host.error('limit', 'Series asks to slow down.');
    var j = await r.json();
    return { items: j.items.map(function (i) {
      return { id: i.id, title: i.title, kind: 'series', thumb: '$base/img?c=' + i.id };
    }), next: j.more ? (cursor || 1) + 1 : null };
  },
  async item(id) {
    if (${jsonEncode(removed)}.indexOf(id) >= 0) throw host.error('notFound', 'Not on Series.');
    var ch = ${jsonEncode(empty)}.indexOf(id) >= 0 ? [] : [1, 2, 3].map(function (n) { return { id: 'c' + n, title: '', number: n, pages: 4 }; });
    if ($reversed) ch.reverse();
    return { id: id, title: 'Moon River ' + id, kind: 'series', tags: ['genre:drama'],
      url: 'https://series.test/${brokenLink ? 'x' : 't'}/' + id, thumb: ${noCover ? "''" : "'$base/img?c=' + id"}, chapters: ch };
  },
  async page(req) {
    if (req.id === '1' && ('$firstLost' === 'all' || ('$firstLost' === 'one' && req.chapter === 'c1'))) throw host.error('site', 'The site lost this chapter.');
    if (req.id !== '1' && '$lost' === 'explained') throw host.error('site', 'Its images are gone from the host.');
    return '$base/img?p=' + req.id + '-' + req.chapter + '-' + req.index${referer ? " + '&ref=1'" : ''} + ((req.id !== '1' && '$lost' === 'gone') || ${jsonEncode(gone)}.indexOf(req.id) >= 0 ? '&gone=1' : '');
  },
  async suggest(text) { return [{ tag: 'genre:' + text + 'ma' }]; },
  async updates(req) { return { items: [{ id: '2', updated: Date.now() }, { id: '1', updated: Date.now() - 86400000 }] }; },
  tests: {
    async 'lists something'() { if (!(await this.search({ text: '', include: [], exclude: [], sort: '', feed: '', filters: {} })).items.length) throw new Error('empty'); },
  },
};
''';

final png = Uint8List.fromList(img.encodePng(img.Image(width: 2, height: 3)));

Future<Uint8List> pictures(Uri u) async => png;

Future<ExtensionSource> source(String c) async {
  final manifest = checkHonManifest(await Extension.readManifest(c));
  final s = ExtensionSource(Extension(code: c, manifest: manifest, cache: ExtensionCache()));
  addTearDown(s.ext.dispose);
  return s;
}

Map<String, String> statuses(Checkup c) => {for (final s in c.steps) s.name: s.status.name};

void main() {
  test('a report is written whole, over the last one, with nothing left beside it', () async {
    final dir = await Directory.systemTemp.createTemp('report');
    addTearDown(() => dir.delete(recursive: true));
    await writeReport(dir, 'checkup-partial', '{"checkups": [1]}', 'one');
    await writeReport(dir, 'checkup-partial', '{"checkups": [1, 2]}', 'two');
    expect(jsonDecode(await File('${dir.path}/checkup-partial.json').readAsString()), {'checkups': [1, 2]});
    expect(await File('${dir.path}/checkup-partial.txt').readAsString(), 'two');
    expect([for (final f in dir.listSync()) f.uri.pathSegments.last]..sort(), ['checkup-partial.json', 'checkup-partial.txt']);
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  // The binding answers every HttpClient request with 400; this test talks to a real server.
  HttpOverrides.global = null;
  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen(serve);
  });
  tearDownAll(() => server.close(force: true));

  test('a healthy extension passes every check, with times', () async {
    final heard = <int>[];
    final c = await checkSource(await source(code()), fetch: pictures, onChange: (c) => heard.add(c.steps.length));
    expect(statuses(c), {
      'Listing': 'pass',
      'Feeds': 'pass',
      'Covers': 'pass',
      'Search': 'pass',
      'Title page': 'pass',
      'Link': 'pass',
      'Pages': 'pass',
      'Chapters': 'pass',
      'Names': 'pass',
      'Suggestions': 'pass',
      'Updated titles': 'pass',
      'Filters': 'pass',
      'Self-tests': 'pass',
    });
    expect(c.status, CheckStatus.pass);
    expect(c.done, isTrue);
    expect(c.steps.firstWhere((s) => s.name == 'Title page').detail, 'Moon River 1: 3 chapters');
    expect(heard, isNotEmpty);
    final json = jsonDecode(jsonEncode(c.toJson())) as Map;
    expect(json['version'], '2.1.0');
    expect((json['steps'] as List).first, containsPair('ms', isA<int>()));
    expect(checkupText([c], hon: '1.0.0', platform: 'linux'), contains('Series 2.1.0: pass'));
  });

  test("pictures this device can't decode, a link it doesn't read back, chapters out of order", () async {
    final c = await checkSource(await source(code(reversed: true, brokenLink: true)),
        fetch: (u) async => u.queryParameters.containsKey('p') ? Uint8List.fromList([0, 0, 0, 0x1c, ...'ftypavif'.codeUnits, ...List.filled(40, 0)]) : png);
    final s = statuses(c);
    expect(s['Pages'], 'fail');
    expect(c.steps.firstWhere((x) => x.name == 'Pages').detail, contains('AVIF'));
    expect(s['Link'], 'fail');
    expect(s['Title page'], 'warn');
    expect(s['Covers'], 'pass');
    expect(c.status, CheckStatus.fail);
  });

  test('a title page without the cover its list shows warns', () async {
    final c = await checkSource(await source(code(noCover: true)), fetch: pictures);
    expect(statuses(c)['Title page'], 'warn');
    expect(c.steps.firstWhere((s) => s.name == 'Title page').detail, contains('no cover'));
  });

  test("random chapters of other titles: lost images fail, a loss the extension explains warns, a seed repeats", () async {
    Future<Uint8List> gone(Uri u) async => u.queryParameters.containsKey('gone') ? throw Exception('HTTP 404 for $u') : png;
    final healthy = await checkSource(await source(code()), fetch: gone, seed: 7);
    final chapters = healthy.steps.firstWhere((x) => x.name == 'Chapters');
    expect(chapters.detail, '2 of 2 opened, first page decoded');
    expect(healthy.toJson()['seed'], 7);

    final lost = await checkSource(await source(code(lost: 'gone')), fetch: gone, seed: 7);
    expect(statuses(lost)['Pages'], 'pass', reason: "title 1's first chapter is fine");
    expect(statuses(lost)['Chapters'], 'fail');
    expect(lost.steps.firstWhere((x) => x.name == 'Chapters').detail, contains('HTTP 404'));

    final explained = await checkSource(await source(code(lost: 'explained')), fetch: gone, seed: 7);
    expect(statuses(explained)['Chapters'], 'warn');
    expect(explained.steps.firstWhere((x) => x.name == 'Chapters').detail, contains('gone from the host'));

    final again = await checkSource(await source(code(lost: 'gone')), fetch: gone, seed: 7);
    expect(again.steps.firstWhere((x) => x.name == 'Chapters').detail, lost.steps.firstWhere((x) => x.name == 'Chapters').detail);
    final none = await checkSource(await source(code(lost: 'gone')), fetch: gone, samples: 0);
    expect(statuses(none)['Chapters'], 'skipped');
  });

  test('a title the site lists without chapters: the title page opens the next one and warns; none with chapters fails', () async {
    final one = await checkSource(await source(code(empty: ['1'])), fetch: pictures, samples: 0);
    final title = one.steps.firstWhere((x) => x.name == 'Title page');
    expect(title.status, CheckStatus.warn);
    expect(title.detail, allOf(contains('Moon River 2: 3 chapters'), contains('Moon River 1: no chapters')));
    expect(statuses(one)['Pages'], 'pass', reason: 'the pages come from the title that has chapters');

    final newest = await checkSource(await source(code(path: '/six', empty: ['1', '2', '3', '4'])), fetch: pictures, samples: 0);
    expect(statuses(newest)['Title page'], 'warn', reason: 'a site can list several new titles before their chapters');
    expect(statuses(newest)['Pages'], 'pass');

    final none = await checkSource(await source(code(empty: ['1', '2', '3'])), fetch: pictures, samples: 0);
    expect(statuses(none)['Title page'], 'fail');
  });

  test('a random title that breaks is the site\'s as often as not: another takes its place, and only two broken fail', () async {
    Future<Uint8List> gone(Uri u) async => u.queryParameters.containsKey('gone') ? throw Exception('HTTP 404 for $u') : png;
    for (final c in [code(gone: ['2']), code(empty: ['3'])]) {
      final one = await checkSource(await source(c), fetch: gone, seed: 7);
      final chapters = one.steps.firstWhere((x) => x.name == 'Chapters');
      expect(chapters.status, CheckStatus.warn);
      expect(chapters.detail, startsWith('1 of 2 opened, first page decoded; '));
    }
    final two = await checkSource(await source(code(gone: ['2', '3'])), fetch: gone, seed: 7);
    expect(statuses(two)['Chapters'], 'fail');
  });

  test('titles without chapters are the site\'s when others open: only a warning, and a failure when none does', () async {
    final some = await checkSource(await source(code(path: '/six', empty: ['2', '3', '4'])), fetch: pictures, seed: 7);
    final chapters = some.steps.firstWhere((x) => x.name == 'Chapters');
    expect(chapters.status, CheckStatus.warn);
    expect(chapters.detail, startsWith('2 of 5 opened, first page decoded; '));
    expect('no chapters'.allMatches(chapters.detail).length, 3);

    final none = await checkSource(await source(code(path: '/six', empty: ['2', '3', '4', '5', '6'])), fetch: pictures, seed: 7);
    final failed = none.steps.firstWhere((x) => x.name == 'Chapters');
    expect((failed.status, failed.code), (CheckStatus.fail, null));

    final said = await checkSource(await source(code(path: '/six', empty: ['2', '3'], lost: 'explained')), fetch: pictures, seed: 7);
    expect(statuses(said)['Chapters'], 'warn', reason: 'the others have chapters, and the extension said why they do not open');
  });

  test('a search that gives the whole list whatever is typed fails, though the title is in it', () async {
    final deaf = await checkSource(await source(code(path: '/deaf')), fetch: pictures, samples: 0);
    final search = deaf.steps.firstWhere((x) => x.name == 'Search');
    expect(search.status, CheckStatus.fail);
    expect(search.detail, contains('ignores'));

    final few = await checkSource(await source(code(path: '/six')), fetch: pictures, samples: 0);
    expect(statuses(few)['Search'], 'pass', reason: 'a small site can have the words in every title');
  });

  test("a first chapter the extension says the site lost: Pages opens another and warns", () async {
    final one = await checkSource(await source(code(firstLost: 'one')), fetch: pictures, samples: 0);
    expect(statuses(one)['Pages'], 'warn');
    expect(one.steps.firstWhere((x) => x.name == 'Pages').detail, allOf(contains('4 pages, first and last decoded'), contains('lost this chapter')));

    final all = await checkSource(await source(code(firstLost: 'all')), fetch: pictures, samples: 0);
    expect(statuses(all)['Pages'], 'warn');
    expect(all.steps.firstWhere((x) => x.name == 'Pages').detail, contains('lost this chapter'));
  });

  test("a run counts what the site did to this network, so a refusal isn't taken for a broken extension", () async {
    final healthy = await checkSource(await source(code()), fetch: pictures, samples: 0);
    expect(healthy.net, isEmpty);
    expect(healthy.toJson().containsKey('net'), isFalse);

    final refused = await checkSource(await source(code(path: '/refused')), fetch: pictures, samples: 0);
    expect(statuses(refused)['Listing'], 'fail');
    expect(refused.net['refused'], greaterThan(0));
    expect(refused.toJson()['net'], refused.net);
    expect(checkupText([refused], hon: 'test', platform: 'linux'), contains("The site's answers: ${refused.net['refused']} refused"));
  });

  group('a site that refuses this network', () {
    test('is blocked, not a broken extension, and asked no more', () async {
      final c = await checkSource(await source(code(path: '/walled')), fetch: pictures);
      expect(statuses(c)['Listing'], 'blocked');
      expect(c.steps.first.code, 'blocked');
      expect(statuses(c).values.skip(1).toSet(), {'skipped'});
      expect(c.steps.last.detail, 'the site refuses this network');
      expect((c.status, c.needsSignIn, c.refusesNetwork), (CheckStatus.blocked, false, true));
      expect(c.net, {'blocked': 1});
    });

    test('with only its image server: the images are blocked, the rest is still checked', () async {
      Future<Uint8List> walled(Uri u) async => imageOf(403, utf8.encode(blockPage), u);
      final c = await checkSource(await source(code()), fetch: walled);
      expect({for (final MapEntry(:key, :value) in statuses(c).entries) if (value == 'blocked') key}, {'Covers', 'Pages', 'Chapters'});
      expect(statuses(c)['Filters'], 'pass');
      expect(c.status, CheckStatus.blocked);
    });

    test('is not taken for one that turns away only some requests: those are the extension\'s', () async {
      final search = await checkSource(await source(code(path: '/walledsearch')), fetch: pictures);
      expect(statuses(search)['Listing'], 'pass');
      expect(statuses(search)['Search'], 'fail');
      expect(search.status, CheckStatus.fail);

      final pages = await checkSource(await source(code()), fetch: (u) async => u.queryParameters.containsKey('p') ? imageOf(403, utf8.encode(blockPage), u) : png);
      expect(statuses(pages)['Covers'], 'pass');
      expect(statuses(pages)['Pages'], 'fail', reason: 'the same server gave the covers');
    });

    test('an image the server just refuses is a failure', () async {
      final c = await checkSource(await source(code()), fetch: (u) async => imageOf(403, Uint8List(0), u), samples: 0);
      expect(statuses(c)['Covers'], 'fail');
      expect(c.steps.firstWhere((x) => x.name == 'Covers').detail, contains('HTTP 403 for'));
    });
  });

  group('a site that asks to slow down', () {
    test('is asked no more, whatever wait it wants', () async {
      busy = 0;
      final c = await checkSource(await source(code(path: '/busy')), fetch: pictures).timeout(const Duration(seconds: 20));
      expect((statuses(c)['Listing'], c.steps.first.code, busy), ('blocked', 'limit', 1));
      expect(statuses(c).values.skip(1).toSet(), {'skipped'});
      expect(c.steps.last.detail, 'the site asks to slow down');
      expect((c.status, c.asksToSlowDown), (CheckStatus.blocked, true));
    });

    test('with only its image server: the checkup ends there too', () async {
      final d = await Directory.systemTemp.createTemp('hon-checkup');
      addTearDown(() => d.delete(recursive: true));
      app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
      final s = app.sources[await app.extensions.installCode(code())]! as ExtensionSource;
      final get = netFetch(app.net);
      busy = 0;
      final c = await checkSource(s, fetch: (u) => u.queryParameters.containsKey('p') ? get(s, Uri.parse('$base/busy')) : pictures(u)).timeout(const Duration(seconds: 20));
      expect((statuses(c)['Covers'], statuses(c)['Pages'], statuses(c)['Chapters'], busy), ('pass', 'blocked', 'skipped', 1));
    });
  });

  test('a title the site lists but took out: the next one is opened, with a warning; none left fails', () async {
    final c = await checkSource(await source(code(removed: ['1'])), fetch: pictures, samples: 0);
    expect(statuses(c)['Title page'], 'warn');
    expect(c.steps.firstWhere((x) => x.name == 'Title page').detail, contains('Moon River 1: Not on Series.'));
    expect(statuses(c)['Pages'], 'pass');
    final none = await checkSource(await source(code(removed: ['1', '2', '3'])), fetch: pictures, samples: 0);
    expect(statuses(none)['Title page'], 'fail');
  });

  test('a report says which checkups were not over', () async {
    final states = <bool>[];
    final c = await checkSource(await source(code()), fetch: pictures, samples: 0, onChange: (c) => states.add(c.toJson()['unfinished'] == true));
    expect((states.first, states.last), (true, false));
    expect(checkupText([Checkup('a', 'A', '1.0.0', seed: 1)], hon: 'test', platform: 'linux'), contains('A 1.0.0: unfinished'));
    expect(checkupText([c], hon: 'test', platform: 'linux'), isNot(contains('unfinished')));
  });

  test('a browser check the site asks for is blocked, not a broken extension', () async {
    final c = await checkSource(await source(code(path: '/blocked')), fetch: pictures);
    expect(statuses(c)['Listing'], 'blocked');
    expect(statuses(c)['Covers'], 'skipped');
    expect(c.status, CheckStatus.blocked);
  });

  test("a site that doesn't answer is tried once, not again at every step", () async {
    final gone = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final at = 'http://127.0.0.1:${gone.port}';
    await gone.close(force: true);
    final c = await checkSource(await source(code(at: at)), fetch: pictures);
    expect(statuses(c), {
      'Listing': 'fail', 'Feeds': 'skipped', 'Covers': 'skipped', 'Search': 'skipped', 'Title page': 'skipped', 'Link': 'skipped',
      'Pages': 'skipped', 'Chapters': 'skipped', 'Names': 'skipped', 'Suggestions': 'skipped', 'Updated titles': 'skipped', 'Filters': 'skipped',
      'Self-tests': 'skipped',
    });
    expect(c.steps.firstWhere((x) => x.name == 'Filters').detail, 'the site did not answer');
    expect(c.status, CheckStatus.fail);
  });

  test('a browser check stops the checkup there: every later step would only meet it again', () async {
    final c = await checkSource(await source(code(path: '/blocked')), fetch: pictures);
    expect(statuses(c)['Feeds'], 'skipped');
    expect(statuses(c)['Self-tests'], 'skipped');
    expect(c.steps.firstWhere((x) => x.name == 'Filters').detail, 'blocked by the browser check');
  });

  test('a site that needs an account is blocked too, and says so', () async {
    final c = await checkSource(await source(code(login: true)), fetch: pictures);
    expect(c.status, CheckStatus.blocked);
    expect(c.needsSignIn, isTrue);
    expect(c.toJson()['steps'], contains(containsPair('code', 'login')));
  });

  test("search fails only when none of three titles is found", () async {
    final picky = await checkSource(await source(code(path: '/picky')), fetch: pictures);
    expect(picky.steps.firstWhere((x) => x.name == 'Search').status, CheckStatus.warn);
    final blind = await checkSource(await source(code(path: '/blind')), fetch: pictures);
    expect(blind.steps.firstWhere((x) => x.name == 'Search').status, CheckStatus.fail);
  });

  test('searches by plain words from the title', () {
    expect(searchWords('[ErikShizuku] Linka [83 Ink] (Blue Archive)'), 'Linka');
    expect(searchWords('(C105) [Circle] Moon River: Part 2 [English]'), 'Moon River Part');
    expect(searchWords('[Only tags]'), 'Only tags');
    expect(searchWords('One Piece'), 'One Piece');
  });

  test('a report link opens a filled-in issue on GitHub or GitLab, the support page otherwise', () {
    final gh = reportLink(Uri.parse('https://github.com/someone/exts'), 'Series 2.1.0 fails', 'fail Listing');
    expect(gh.toString(), startsWith('https://github.com/someone/exts/issues/new?'));
    expect(gh.queryParameters, {'title': 'Series 2.1.0 fails', 'body': 'fail Listing'});
    final gl = reportLink(Uri.parse('https://gitlab.com/someone/exts/-/tree/main'), 't', 'b');
    expect(gl.path, '/someone/exts/-/issues/new');
    expect(gl.queryParameters['issue[description]'], 'b');
    expect(reportLink(Uri.parse('https://example.org/help'), 't', 'b').toString(), 'https://example.org/help');
    expect(reportLink(Uri.parse('https://github.com/a/b'), 't', 'x' * 9000).queryParameters['body']!.length, lessThan(6010));
  });

  for (final support in [true, false]) {
    testWidgets('a failing extension offers Report a problem only when it says where (${support ? 'with' : 'without'})', (t) async {
      final d = Directory.systemTemp.createTempSync('hon-checkup');
      addTearDown(() => d.deleteSync(recursive: true));
      await t.runAsync(() async {
        app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
        await app.extensions.installCode('''
var extension = {
  manifest: { id: 'test.down', name: 'Down', version: '1.0.0', api: 1,
    ${support ? "support: 'https://github.com/someone/exts'," : ''} },
  async search() { throw host.error('site', 'The site is down.'); },
  async item(id) { return { id: id, title: '' }; },
  async page() { return ''; },
};
''');
      });
      await t.pumpWidget(MaterialApp(home: CheckupScreen(only: const ['test.down'])));
      bool done() => find.byTooltip('Check again').evaluate().isNotEmpty;
      for (var i = 0; i < 100 && !done(); i++) {
        await t.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
        await t.pump();
      }
      expect(find.textContaining('The site is down'), findsWidgets);
      expect(find.text('Report a problem'), support ? findsOneWidget : findsNothing);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(minutes: 3));
    });
  }

  testWidgets('closing the screen while a step waits on the site is fine', (t) async {
    final d = Directory.systemTemp.createTempSync('hon-checkup');
    addTearDown(() => d.deleteSync(recursive: true));
    await t.runAsync(() async {
      app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
      await app.extensions.installCode('''
var extension = {
  manifest: { id: 'test.slow', name: 'Slow', version: '1.0.0', api: 1 },
  async search() { await host.sleep(300); return { items: [] }; },
  async item(id) { return { id: id, title: '' }; },
  async page() { return ''; },
};
''');
    });
    await t.pumpWidget(MaterialApp(home: CheckupScreen(only: const ['test.slow'])));
    await t.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
    await t.pumpWidget(const SizedBox());
    await t.runAsync(() => Future.delayed(const Duration(milliseconds: 600)));
    await t.pump(const Duration(minutes: 3));
  });

  test('a run keeps Hon running while it checks and hears after each extension, so a cut-off run keeps its report', () async {
    final a = await source(code()), b = await source(code().replaceFirst("id: 'test.series'", "id: 'test.other'"));
    final seen = <String?>[];
    late final CheckupRun run;
    run = CheckupRun([a, b], fetch: (s, u) => pictures(u), after: () async => seen.add('${run.results.length} ${otherWork.value}'));
    await run.start();
    expect(seen, ['1 Checking 1 of 2', '2 Checking 2 of 2']);
    expect(otherWork.value, isNull);
  });

  test('checks side by side, but never two extensions that share a host', () async {
    Future<ExtensionSource> on(String id, String hosts) async => source(code(hosts: hosts).replaceFirst("id: 'test.series'", "id: '$id'"));
    Future<List<String>> order(List<ExtensionSource> list) async {
      final seen = <String>[], ended = <String>{};
      final run = CheckupRun(list, jobs: 2, fetch: (s, u) => pictures(u), before: (s, _) async => seen.add('+${s.id}'));
      run.addListener(() {
        for (final c in run.results.values) {
          if (c.done && ended.add(c.source)) seen.add('-${c.source}');
        }
      });
      await run.start();
      return seen;
    }

    final apart = await order([await on('test.a', "'a.test'"), await on('test.b', "'b.test'")]);
    expect(apart.indexOf('+test.b'), lessThan(apart.indexOf('-test.a')), reason: '$apart');
    final shared = await order([await on('test.a', "'a.test', 'cdn.shared.test'"), await on('test.b', "'b.test', 'shared.test'")]);
    expect(shared, ['+test.a', '-test.a', '+test.b', '-test.b']);
  });

  test('checkups side by side each have a worker of their own, and none shares a host with another running', () async {
    final hosts = {'a': {'a.test', 'cdn.test'}, 'b': {'img.cdn.test'}, 'c': {'c.test'}, 'd': {'d.test'}, 'e': {'e.test'}};
    final running = <String, int>{};
    var most = 0;
    await checkApart(hosts.keys.toList(), jobs: 3, hosts: (x) => hosts[x]!, check: (x, w) async {
      expect(running.values, isNot(contains(w)));
      for (final other in running.keys) {
        expect(hosts[x]!.any((h) => hosts[other]!.any((o) => h == o || h.endsWith('.$o') || o.endsWith('.$h'))), isFalse, reason: '$x beside $other');
      }
      running[x] = w;
      most = max(most, running.length);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      running.remove(x);
    });
    expect(most, 3);

    final done = <String>[], stop = Stop();
    await checkApart(hosts.keys.toList(), jobs: 1, hosts: (x) => hosts[x]!, stop: stop, check: (x, _) async {
      done.add(x);
      if (done.length == 2) stop.stop();
    });
    expect(done, hasLength(2));
  });

  test('a quick checkup skips the sampled chapters and tries one feed and one filter', () async {
    final c = await checkSource(await source(code()), fetch: pictures, quick: true);
    expect(statuses(c)['Chapters'], 'skipped');
    expect(statuses(c)['Pages'], 'pass');
    expect(c.steps.firstWhere((x) => x.name == 'Filters').detail, '1 tried');
  });

  test('stops between steps when asked', () async {
    var n = 0;
    final c = await checkSource(await source(code()), fetch: pictures, cancelled: () => ++n > 2);
    expect(c.steps.where((s) => s.status != CheckStatus.skipped).length, lessThan(4));
  });

  test('a request file runs the checkup unattended: installed extensions, or files beside it untouched', () async {
    final d = await Directory.systemTemp.createTemp('hon-checkup');
    addTearDown(() => d.delete(recursive: true));
    app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
    await app.extensions.installCode(code());

    await File('${d.path}/checkup-request.json').writeAsString('{}');
    await runCheckupRequest(d, extensions: app.extensions, net: app.net, hon: '1.0.0');
    expect(File('${d.path}/checkup-request.json').existsSync(), isFalse);
    final report = jsonDecode(File('${d.path}/checkup-report.json').readAsStringSync()) as Map;
    expect(report['checkups'], [containsPair('status', 'pass')]);
    expect(File('${d.path}/checkup-partial.json').existsSync(), isFalse, reason: 'the finished report replaces it');
    expect(otherWork.value, isNull, reason: 'Hon no longer held running');
    expect(File('${d.path}/checkup-report.txt').readAsStringSync(), contains('Series 2.1.0: pass'));

    // A newer build of it, tried without replacing the installed one.
    // Its pages need the Referer it asks for, which the installed one doesn't know about.
    await File('${d.path}/next.js')
        .writeAsString(code(brokenLink: true, referer: true).replaceFirst("version: '2.1.0'", "version: '2.2.0'"));
    await File('${d.path}/checkup-request.json').writeAsString('{"files": ["next.js", "missing.js"]}');
    await runCheckupRequest(d, extensions: app.extensions, net: app.net, hon: '1.0.0');
    final next = jsonDecode(File('${d.path}/checkup-report.json').readAsStringSync()) as Map;
    expect(next['checkups'], [allOf(containsPair('version', '2.2.0'), containsPair('status', 'fail'))]);
    final steps = ((next['checkups'] as List).single as Map)['steps'] as List;
    expect(steps, contains(allOf(containsPair('name', 'Pages'), containsPair('status', 'pass'))));
    expect(next['problems'], [startsWith('missing.js')]);
    expect(app.net.authHeaders(Uri.parse('$base/img?ref=1')), isNot(contains('Referer')), reason: 'trial over');
    expect(app.extensions.installed['test.series']!.version, '2.1.0');
  });
}
