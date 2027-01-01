import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:extension_engine/extension_engine.dart';
import 'package:extension_engine/src/net.dart' show NetHost;
import 'package:qjs/qjs.dart' show JsHere;
import 'package:test/test.dart';

import 'support/apart.dart';

late HttpServer server;
late String base;
final hits = <String, List<DateTime>>{};

String listing(int n) => '<html><body><h1>Results</h1>${[
      for (var i = 0; i < n; i++)
        '<div class="gallery"><a href="/g/$i/"><img src="/t/$i.jpg"></a><div class="caption"> Title $i </div>'
            '<span class="tag">a$i</span><span class="tag">b$i</span></div>'
    ].join()}</body></html>';

Future<void> serve(HttpRequest r) async {
  hits.putIfAbsent(r.uri.path, () => []).add(DateTime.now());
  final res = r.response;
  switch (r.uri.path) {
    case '/list':
      res.headers.contentType = ContentType.html;
      res.write(listing(int.parse(r.uri.queryParameters['n'] ?? '3')));
    case '/json':
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode({'q': r.uri.queryParametersAll, 'ua': r.headers.value('user-agent')}));
    case '/echo':
      final body = await utf8.decodeStream(r);
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode({'method': r.method, 'type': r.headers.contentType?.mimeType, 'body': body, 'cookie': r.headers.value('cookie')}));
    case '/login':
      res.headers.add('set-cookie', 'session=abc123; Path=/; HttpOnly');
      res.headers.add('set-cookie', 'pref=dark; Path=/; Max-Age=3600');
      res.statusCode = 302;
      res.headers.set('location', '/echo');
    case '/moved':
      res.statusCode = int.parse(r.uri.queryParameters['code']!);
      res.headers.set('location', '/echo');
    case '/logout':
      res.headers.add('set-cookie', 'session=; Path=/; Max-Age=0');
    case '/missing':
      res.statusCode = 404;
      res.write('nope');
    case '/refused':
      res
        ..statusCode = int.parse(r.uri.queryParameters['code'] ?? '403')
        ..write(r.uri.queryParameters['say'] ?? '');
    case '/slow':
      await Future.delayed(const Duration(seconds: 3));
      res.write('late');
    case '/big':
      res.add(List.filled(3 << 20, 65));
    case '/latin1':
      res.headers.contentType = ContentType('text', 'plain', charset: 'iso-8859-1');
      res.add(latin1.encode('café'));
    case '/latin1.html':
      res.headers.contentType = ContentType('text', 'html', charset: 'iso-8859-1');
      res.add(latin1.encode('<p title="né">café</p>'));
    case '/tangled':
      // Formatting elements reopened for every letter: the spec's tree for it grows quadratically.
      res.headers.contentType = ContentType.html;
      res.write('<body>${[for (var i = 0; i < 16000; i++) '<b $i>'].join()}${[for (var i = 0; i < 16000; i++) '<i $i>'].join()}${'x</b>' * 16000}');
    case '/away':
      res.statusCode = 302;
      res.headers.set('location', 'http://localhost:${server.port}/echo');
    case '/limited' || '/burst':
      res.write('ok');
    case '/busy':
      res.statusCode = 429;
      res.headers.set('retry-after', '1');
  }
  await res.close();
}

const ext = r'''
var extension = {
  manifest: {
    id: 'test.site', name: 'Test site', version: '1.0.0',
    fetchHosts: ['127.0.0.1', 'limited.test'],
    settings: [{ key: 'lang', type: 'text', default: 'en' }, { key: 'nsfw', type: 'toggle', default: false }],
    rateLimits: [{ host: 'limited.test', requests: 1, seconds: 0.2 }, { host: 'limited.test', path: '^/burst', requests: 2, seconds: 1.2 }],
  },
  async list(base, n) {
    var r = await host.fetch(base + '/list', { query: { n: n } });
    var items = await host.select(r, 'div.gallery', { id: 'a@href', title: '.caption', tags: ['.tag'], thumb: 'img@src' });
    var heading = await r.select('h1');
    return { status: r.status, ok: r.ok, type: r.headers['content-type'], heading: heading[0].text, items: items };
  },
  async json(base) {
    var r = await host.fetch(base + '/json?x=1', { query: { tags: ['a', 'b'], skip: null } });
    return r.json();
  },
  async text(url) { var r = await host.fetch(url); return [r.status, r.ok, await r.text()]; },
  async notJson(url) { try { await (await host.fetch(url)).json(); } catch (e) { return [e.code, e.message]; } },
  async post(base, kind) {
    var o = kind === 'json' ? { json: { a: 1 } } : kind === 'form' ? { form: { q: 'a b', t: ['x', 'y'] } }
      : kind === 'multipart' ? { multipart: { f: 'v' } } : kind === 'bytes' ? { body: new Uint8Array([104, 105, 33]) } : { body: 'raw', method: 'PUT' };
    return (await host.fetch(base + '/echo', o)).json();
  },
  async moved(base, code) { return (await host.fetch(base + '/moved', { query: { code: code }, form: { a: 1 } })).json(); },
  async login(base) {
    var r = await host.fetch(base + '/login');
    return { url: r.url, after: await r.json() };
  },
  async cookie(base, jar) { return (await (await host.fetch(base + '/echo', { cookies: jar })).json()).cookie; },
  async logout(base) { await host.fetch(base + '/logout'); return this.cookie(base); },
  async fail(url, opts) { try { await host.fetch(url, opts); return 'no error'; } catch (e) { return [e.code, e.message]; } },
  async gone(base) {
    var first = await host.fetch(base + '/list');
    for (var i = 0; i < 9; i++) await host.fetch(base + '/json');
    try { await first.text(); } catch (e) { return e.code; }
  },
  async selectFrom(url, sel) { return host.select(await host.fetch(url), sel, { t: '', title: '@title' }); },
  async pick(html, fields) { try { return await host.select(html, 'body', fields); } catch (e) { return e.code; } },
  async selectTwice(url) {
    var r = await host.fetch(url), out = [];
    for (var i = 0; i < 2; i++) {
      var t = Date.now();
      try { await host.select(r, 'b'); out.push('read'); } catch (e) { out.push([e.code, e.message]); }
      out.push(Date.now() - t);
    }
    return out;
  },
  async selectString() { return host.select('<ul><li>a</li><li>b</li></ul>', 'li', { t: '' }); },
  async badSelector() { try { await host.select('<p>', 'p[[', {}); } catch (e) { return e.code; } },
  async cache(k, v) { if (v !== undefined) await host.cache.set(k, v, 60); return host.cache.get(k); },
  settings() { return host.settings; },
  needsLogin() { throw host.error('login', 'Sign in to see favorites'); },
  broken() { return undefinedThing.x; },
  spin() { for (;;) {} },
  async limited(base, n, path) {
    var url = base.replace('127.0.0.1', 'limited.test') + (path || '/limited');
    var all = [];
    for (var i = 0; i < n; i++) all.push(host.fetch(url).then(function (r) { return r.status; }, function (e) { return e.code; }));
    return Promise.all(all);
  },
  async sent(n, path) {
    var all = [];
    for (var i = 0; i < n; i++) all.push(host.fetch('https://limited.test' + (path || '/limited')).then(function (r) { return r.text(); }));
    return (await Promise.all(all)).map(Number);
  },
  async sleepy(ms) { await host.sleep(ms); return 'awake'; },
  async later(url, ms) { await host.sleep(ms); return (await host.fetch(url)).status; },
  async talk() { host.log('hello', 1); return true; },
  tests: {
    async 'lists items'() { var r = await this.selectString(); if (r.length !== 2) throw new Error('got ' + r.length); },
    'fails plainly'() { throw host.error('broken', 'The site changed'); },
    'runs away'() { for (;;) {} },
    async 'still works after a runaway'() { await host.sleep(1); },
  },
};
''';

void main() => inBothHomes(extensions);

void extensions(Future<ExtensionHome?> Function() home) {
  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(serve);
    base = 'http://127.0.0.1:${server.port}';
  });
  tearDownAll(() => server.close(force: true));

  late Extension e;
  late ExtensionCache cache;
  final logs = <String>[];
  setUp(() async {
    hits.clear();
    logs.clear();
    cache = ExtensionCache();
    e = Extension(
        home: home,
        code: ext,
        manifest: await Extension.readManifest(ext),
        cache: cache,
        settings: {'nsfw': true},
        limits: const JsLimits(slice: Duration(milliseconds: 500)),
        onLog: logs.add);
  });
  tearDown(() => e.dispose());

  Matcher code(String c) => throwsA(isA<ExtensionException>().having((x) => x.code, 'code', c));

  test('manifest', () async {
    expect(e.id, 'test.site');
    expect(e.name, 'Test site');
    await expectLater(Extension.readManifest('var x = 1;'), code('load'));
    await expectLater(Extension.readManifest('var extension = {manifest: {id: "Bad Id", name: "x", version: "1.0.0"}};'), code('load'));
    await expectLater(Extension.readManifest('var extension = ;'), code('load'));
    for (final path in ['"("', '""', '3']) {
      await expectLater(
          Extension.readManifest('var extension = {manifest: {id: "a", name: "x", version: "1.0.0", '
              'rateLimits: [{host: "a.com", requests: 1, seconds: 1, path: $path}]}};'),
          code('load'),
          reason: path);
    }
    await expectLater(Extension.readManifest('for (;;) {}'), code('load'));
  });

  test('fetch a page and select from it without sending it to JS', () async {
    final r = await e.call('list', [base, 3]) as Map;
    expect(r['status'], 200);
    expect(r['ok'], true);
    expect(r['type'], startsWith('text/html'));
    expect(r['heading'], 'Results');
    expect(r['items'], [
      for (var i = 0; i < 3; i++) {'id': '/g/$i/', 'title': 'Title $i', 'tags': ['a$i', 'b$i'], 'thumb': '/t/$i.jpg'},
    ]);
  });

  test('query parameters, json() and the user agent', () async {
    final r = await e.call('json', [base]) as Map;
    expect(r['q'], {'x': ['1'], 'tags': ['a', 'b']});
    expect(r['ua'], contains('Mozilla'));
    final bad = await e.call('notJson', ['$base/missing']) as List;
    expect(bad[0], 'badJson');
    expect(bad[1], startsWith('The response is not JSON: '));
  });

  test('request bodies', () async {
    expect(await e.call('post', [base, 'json']), containsPair('body', '{"a":1}'));
    expect(await e.call('post', [base, 'json']), containsPair('type', 'application/json'));
    expect(await e.call('post', [base, 'form']), containsPair('body', 'q=a+b&t=x&t=y'));
    final m = await e.call('post', [base, 'multipart']) as Map;
    expect(m['type'], 'multipart/form-data');
    expect(m['body'], contains('name="f"\r\n\r\nv\r\n'));
    expect(await e.call('post', [base, 'raw']), allOf(containsPair('method', 'PUT'), containsPair('body', 'raw')));
    expect(await e.call('post', [base, 'bytes']), containsPair('body', 'hi!'));
  });

  test('cookies survive redirects and later requests, and can be turned off', () async {
    final r = await e.call('login', [base]) as Map;
    expect(r['url'], '$base/echo');
    expect((r['after'] as Map)['cookie'], allOf(contains('session=abc123'), contains('pref=dark')));
    expect(await e.call('cookie', [base, true]), contains('session=abc123'));
    expect(await e.call('cookie', [base, false]), isNull);
    expect(await e.call('logout', [base]), 'pref=dark');
  });

  test('redirects of a POST: 301, 302 and 303 become a GET, 307 and 308 keep the body', () async {
    for (final c in [301, 302, 303]) {
      expect(await e.call('moved', [base, c]), allOf(containsPair('method', 'GET'), containsPair('body', '')), reason: '$c');
    }
    for (final c in [307, 308]) {
      expect(await e.call('moved', [base, c]), allOf(containsPair('method', 'POST'), containsPair('body', 'a=1')), reason: '$c');
    }
  });

  test('HTTP errors are responses, not exceptions; charsets', () async {
    expect(await e.call('text', ['$base/missing']), [404, false, 'nope']);
    expect(await e.call('text', ['$base/latin1']), [200, true, 'café']);
    expect(await e.call('selectFrom', ['$base/latin1.html', 'p']), [{'t': 'café', 'title': 'né'}]);
    expect(await e.call('selectFrom', ['$base/list?n=1', 'h1']), [{'t': 'Results', 'title': null}]);
  });

  test('a field may name its attribute after each alternative', () async {
    const fields = {'cover': '.pic img@src, .image img@src', 'plain': '.pic img, .image img@src'};
    expect(await e.call('pick', ['<div class="image"><img src="b.jpg"></div>', fields]), [{'cover': 'b.jpg', 'plain': 'b.jpg'}]);
    expect(await e.call('pick', ['<div class="pic"><img src="a.jpg"></div>', fields]), [{'cover': 'a.jpg', 'plain': 'a.jpg'}]);
    expect(await e.call('pick', ['<a href="/x"><img src="c.jpg"></a>', {'mixed': 'a@href, img@src'}]), 'badSelector');
  });

  test('a page too tangled to parse fails as tooLarge, and is not parsed again', () async {
    final r = await e.call('selectTwice', ['$base/tangled']) as List;
    expect(r[0], ['tooLarge', contains('too oddly')]);
    expect(r[2], r[0]);
    expect(r[3], lessThan((r[1] as num) / 4), reason: 'the second select took as long as the first');
  });

  test('network failures have codes', () async {
    expect(await e.call('fail', ['file:///etc/passwd']), ['badUrl', contains('Only http')]);
    expect(await e.call('fail', ['$base/slow', {'timeout': 1000}]), ['timeout', contains('did not answer')]);
    expect((await e.call('fail', ['http://127.0.0.1:1/']) as List).first, 'network');
  });

  test('the unusual answers a site gives are counted, the ordinary ones are not', () async {
    await e.call('text', ['$base/list']);
    await e.call('text', ['$base/missing']);
    expect(e.netTrouble, isEmpty);
    await e.call('text', ['$base/refused']);
    await e.call('text', ['$base/refused?code=429']);
    await e.call('text', ['$base/refused?code=503']);
    await e.call('fail', ['$base/slow', {'timeout': 1000}]);
    await e.call('fail', ['http://127.0.0.1:1/']);
    await e.call('fail', ['$base/away']);
    await e.call('fail', ['http://localhost:${server.port}/echo']);
    expect(e.netTrouble, {'refused': 1, 'limited': 1, 'unavailable': 1, 'timeouts': 1, 'unreachable': 1, 'elsewhere': 1},
        reason: "a script's own request to an unlisted host never left, so the site did nothing");
  });

  test("a site's page for a network it refuses is counted apart from other refusals", () async {
    // As kumanga.com and tmohentai.app answered a VPN's address.
    const page = '<title>Attention Required! | Cloudflare</title><div id="cf-error-details"><h1>Sorry, you have been blocked</h1></div>';
    for (final say in [page, 'error code: 1005']) {
      await e.call('text', ['$base/refused?say=${Uri.encodeQueryComponent(say)}']);
    }
    expect(e.netTrouble, {'blocked': 2});
    // 1010 turns away the kind of client, whatever its network; 1015 is a rate limit.
    for (final say in ['error code: 1010', 'A chapter where you have been blocked']) {
      await e.call('text', ['$base/refused?say=${Uri.encodeQueryComponent(say)}']);
    }
    await e.call('text', ['$base/refused?code=429&say=error+code:+1015']);
    expect(e.netTrouble, {'blocked': 2, 'refused': 2, 'limited': 1});
  });

  test('only the hosts the manifest lists can be fetched, redirects included', () async {
    expect(e.reach, ['127.0.0.1', 'limited.test']);
    expect(await e.call('fail', ['http://localhost:${server.port}/echo']), ['hostNotListed', contains('localhost is not one of')]);
    hits.remove('/echo');
    expect(await e.call('fail', ['$base/away']), ['hostNotListed', contains('localhost')]);
    expect(hits['/echo'], isNull);
    final none = Extension(home: home, code: ext, manifest: {...e.manifest}..remove('fetchHosts'), cache: cache);
    addTearDown(none.dispose);
    expect(await none.call('fail', ['$base/echo']), ['hostNotListed', contains('lists no hosts')]);
    await expectLater(
        Extension.readManifest('var extension = {manifest: {id: "a.b", name: "x", version: "1.0.0", fetchHosts: ["Bad Host"]}};'),
        throwsA(isA<ExtensionException>().having((x) => x.message, 'message', contains('manifest.fetchHosts'))));
  });

  test('size limit', () async {
    final small = Extension(home: home, code: ext, manifest: e.manifest, cache: cache, net: const NetConfig(maxBody: 1 << 20));
    addTearDown(small.dispose);
    expect(await small.call('fail', ['$base/big']), ['tooLarge', contains('1 MB')]);
  });

  test('old pages are dropped', () async {
    expect(await e.call('gone', [base]), 'pageGone');
  });

  test('select on strings and bad selectors', () async {
    expect(await e.call('selectString'), [{'t': 'a'}, {'t': 'b'}]);
    expect(await e.call('badSelector'), 'badSelector');
  });

  test("HTTPS goes through the platform's client when the app gives one; HTTP and proxies stay on Dart's", () async {
    final platform = Extension(home: home, code: ext, manifest: e.manifest, cache: cache, net: const NetConfig(platform: FakePlatform.new));
    addTearDown(platform.dispose);
    expect(await platform.call('text', ['https://limited.test/page']), [200, true, 'platform GET /page, set-cookie kept']);
    expect(((await platform.call('text', ['$base/missing'])) as List)[0], 404, reason: 'plain HTTP reached the real server');
    expect(netTransport(const NetConfig(platform: FakePlatform.new)), isA<RoutedTransport>());
    expect(netTransport(const NetConfig(platform: FakePlatform.new, proxy: '127.0.0.1:9')), isA<DartTransport>());
  });

  test('rate limits from the manifest are enforced', () async {
    final limited = Extension(home: home, code: ext, manifest: e.manifest, cache: cache, net: const NetConfig(platform: FakePlatform.new));
    addTearDown(limited.dispose);
    final gaps = await startGaps(limited, 4);
    expect(gaps, everyElement(greaterThanOrEqualTo(199)));
  });

  test('a replay that reaches no site can skip the rate limits', () async {
    final free = Extension(home: home, code: ext, manifest: e.manifest, cache: cache, net: NetConfig(proxy: '127.0.0.1:${server.port}', rateLimited: false));
    addTearDown(free.dispose);
    final sw = Stopwatch()..start();
    expect(await free.call('limited', ['http://127.0.0.1', 4]), [200, 200, 200, 200]);
    expect(sw.elapsedMilliseconds, lessThan(400));
  });

  test('a rate limit can cover only some paths', () async {
    final limited = Extension(home: home, code: ext, manifest: e.manifest, cache: cache, net: const NetConfig(platform: FakePlatform.new));
    addTearDown(limited.dispose);
    final burst = await startGaps(limited, 3, '/burst');
    // Two may go in any 1.2 s, each still 0.2 s apart (the host's limit).
    expect(burst[0], inInclusiveRange(199, 600));
    expect(burst[0] + burst[1], greaterThanOrEqualTo(1199));
    expect((await startGaps(limited, 2)).single, inInclusiveRange(199, 600));
  });

  test('a rate limit can hold only while signed in, or only while not', () async {
    Future<int> gap(Map<String, String> secrets) async {
      final ext2 = Extension(
          home: home,
          code: ext,
          manifest: {
            ...e.manifest,
            'hosts': ['limited.test'],
            'login': {'secrets': ['key']},
            'settings': [{'key': 'key', 'type': 'password'}],
            'rateLimits': [
              {'host': 'limited.test', 'requests': 1, 'seconds': 0.8, 'signedIn': false},
              {'host': 'limited.test', 'requests': 1, 'seconds': 0.2, 'signedIn': true},
            ],
          },
          cache: cache,
          secrets: secrets,
          net: const NetConfig(platform: FakePlatform.new));
      addTearDown(ext2.dispose);
      return (await startGaps(ext2, 2)).single;
    }

    expect(await gap(const {}), greaterThanOrEqualTo(799));
    expect(await gap(const {'key': 'k3y-value'}), inInclusiveRange(199, 600));
    expect(RateLimit.fromJson({'host': 'a.com', 'requests': 1, 'seconds': 1, 'signedIn': 'yes'}), isNull);
  });

  test('the app can see how long a rate limit holds requests back', () async {
    final limited = Extension(home: home, code: ext, manifest: e.manifest, cache: cache, net: NetConfig(proxy: '127.0.0.1:${server.port}'));
    addTearDown(limited.dispose);
    expect(limited.waiting, Duration.zero);
    var longest = Duration.zero;
    final watch = Timer.periodic(const Duration(milliseconds: 50), (_) {
      if (limited.waiting > longest) longest = limited.waiting;
    });
    // The third /burst waits for the 1.2 s window.
    await limited.call('limited', ['http://127.0.0.1', 3, '/burst']);
    watch.cancel();
    expect(longest, greaterThan(const Duration(milliseconds: 500)));
    expect(longest, lessThanOrEqualTo(const Duration(milliseconds: 1200)));
    expect(limited.waiting, Duration.zero, reason: 'nothing waits once the call is done');
  });

  test('a limit marked images holds the app\'s requests and the extension\'s in one window', () async {
    final shared = Extension(
        home: home,
        code: ext,
        manifest: {
          ...e.manifest,
          'rateLimits': [{'host': 'limited.test', 'requests': 1, 'seconds': 0.4, 'images': true}],
        },
        cache: cache,
        net: const NetConfig(platform: FakePlatform.new));
    addTearDown(shared.dispose);
    await shared.slot(Uri.parse('https://limited.test/page.jpg'));
    final t0 = DateTime.now().microsecondsSinceEpoch;
    final sent = (await shared.call('sent', [1]) as List).single as num;
    expect((sent - t0) ~/ 1000, greaterThanOrEqualTo(395));

    final plain = Extension(home: home, code: ext, manifest: e.manifest, cache: cache, net: const NetConfig(platform: FakePlatform.new));
    addTearDown(plain.dispose);
    await plain.call('sent', [1]);
    final sw = Stopwatch()..start();
    await plain.slot(Uri.parse('https://limited.test/page.jpg'));
    expect(sw.elapsedMilliseconds, lessThan(50), reason: 'a limit not marked images leaves the app\'s requests alone');
  });

  test('time spent waiting for a rate limit doesn\'t count against a call\'s time', () async {
    final slow = Extension(
        home: home,
        code: ext,
        manifest: {
          ...e.manifest,
          'rateLimits': [{'host': 'limited.test', 'requests': 1, 'seconds': 0.3}],
        },
        cache: cache,
        callTimeout: const Duration(milliseconds: 500),
        net: const NetConfig(platform: FakePlatform.new));
    addTearDown(slow.dispose);
    expect((await slow.call('sent', [4]) as List).length, 4);
  });

  test('a Retry-After the extension got holds back the app\'s requests there, and the other way round', () async {
    final busy = Extension(home: home, code: ext, manifest: e.manifest, cache: cache, net: NetConfig(proxy: '127.0.0.1:${server.port}'));
    addTearDown(busy.dispose);
    expect(await busy.call('text', ['http://127.0.0.1/busy']), [429, false, '']);
    final sw = Stopwatch()..start();
    await busy.slot(Uri.parse('http://127.0.0.1/page.jpg'));
    expect(sw.elapsedMilliseconds, inInclusiveRange(800, 1300));

    busy.retryAfter('limited.test', const Duration(milliseconds: 400));
    final t0 = DateTime.now().microsecondsSinceEpoch;
    final fresh = Extension(home: home, code: ext, manifest: e.manifest, cache: cache, net: const NetConfig(platform: FakePlatform.new));
    addTearDown(fresh.dispose);
    fresh.retryAfter('limited.test', const Duration(milliseconds: 400));
    final sent = (await fresh.call('sent', [1]) as List).single as num;
    expect((sent - t0) ~/ 1000, greaterThanOrEqualTo(390), reason: 'a worker started after the Retry-After knows it too');
  });

  test('a cancelled call fails at once, and its script stops when nothing else runs', () async {
    final cancel = Completer<void>();
    final sw = Stopwatch()..start();
    final call = e.call('later', ['$base/after-cancel', 400], cancel.future);
    Timer(const Duration(milliseconds: 50), cancel.complete);
    await expectLater(call, throwsA(isA<ExtensionException>().having((x) => x.code, 'code', ExtensionException.stopped)));
    expect(sw.elapsedMilliseconds, lessThan(300));
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(hits['/after-cancel'], isNull, reason: 'the stopped script never got to its request');
    expect(await e.call('sleepy', [1]), 'awake', reason: 'the next call runs as before');
  });

  test('a cancelled call leaves the extension\'s other calls running', () async {
    final cancel = Completer<void>();
    final kept = e.call('sleepy', [300]);
    final dropped = e.call('later', ['$base/after-cancel', 200], cancel.future);
    cancel.complete();
    await expectLater(dropped, throwsA(isA<ExtensionException>()));
    expect(await kept, 'awake');
  });

  test('a call that runs out of time says what it was waiting on', () async {
    final slow = Extension(home: home, code: ext, manifest: e.manifest, cache: cache, callTimeout: const Duration(milliseconds: 1500));
    addTearDown(slow.dispose);
    await expectLater(
        slow.call('text', ['$base/slow']),
        throwsA(isA<ExtensionException>()
            .having((x) => x.code, 'code', ExtensionException.timeout)
            .having((x) => x.message, 'message', contains('waiting on an answer from 127.0.0.1 for 1 s'))));
  });

  test('its steps show where a call\'s time went: slow requests and unusual answers', () async {
    final from = e.steps.now;
    expect(await e.call('text', ['$base/missing']), [404, false, 'nope']);
    expect(await e.call('text', ['$base/slow']), [200, true, 'late']);
    expect(await e.call('text', ['$base/json']), [200, true, contains('"q"')]);
    final trace = e.steps.since(from);
    expect([for (final s in trace) [s['step'], s['host'], s['outcome']]], [
      ['request', '127.0.0.1', '404'],
      ['request', '127.0.0.1', null],
    ], reason: 'the quick answer that went well is left out');
    expect(trace[1]['ms'], inInclusiveRange(2900, 4000));
  });

  test('a call that timed out stops its script when nothing else runs', () async {
    final slow = Extension(home: home, code: ext, manifest: e.manifest, cache: cache, callTimeout: const Duration(milliseconds: 300));
    addTearDown(slow.dispose);
    await expectLater(slow.call('later', ['$base/after-timeout', 900]),
        throwsA(isA<ExtensionException>().having((x) => x.code, 'code', ExtensionException.timeout)));
    await Future<void>.delayed(const Duration(milliseconds: 1000));
    expect(hits['/after-timeout'], isNull);
  });

  test('cache is per extension and outlives the engine', () async {
    expect(await e.call('cache', ['k', {'v': 1}]), {'v': 1});
    await e.shutdown();
    expect(e.running, isFalse);
    expect(await e.call('cache', ['k']), {'v': 1});
    final other = Extension(
        home: home,
        code: ext.replaceFirst("id: 'test.site'", "id: 'other.site'"),
        manifest: {...e.manifest, 'id': 'other.site'},
        cache: cache);
    addTearDown(other.dispose);
    expect(await other.call('cache', ['k']), isNull);
  });

  test('settings with defaults; changing them restarts the engine', () async {
    expect(await e.call('settings'), {'lang': 'en', 'nsfw': true});
    e.settings = {'lang': 'ja'};
    expect(await e.call('settings'), {'lang': 'ja', 'nsfw': false});
  });

  test('typed errors', () async {
    await expectLater(e.call('needsLogin'), throwsA(isA<ExtensionException>()
        .having((x) => x.code, 'code', 'login')
        .having((x) => x.message, 'message', 'Sign in to see favorites')));
    await expectLater(e.call('broken'), throwsA(isA<ExtensionException>()
        .having((x) => x.code, 'code', 'script')
        .having((x) => x.message, 'message', contains('undefinedThing'))
        .having((x) => x.details, 'details', contains('test.site.js'))));
    await expectLater(e.call('spin'), code('timeout'));
    await expectLater(e.call('nope'), code('script'));
    expect(() => e.call('a.b'), throwsArgumentError);
    expect(await e.call('settings'), isA<Map>());
  });

  test('stop, sleep and log', () async {
    final f = expectLater(e.call('sleepy', [5000]), code('stopped'));
    await Future.delayed(const Duration(milliseconds: 100));
    e.stop();
    await f;
    expect(await e.call('sleepy', [10]), 'awake');
    expect(await e.call('talk'), true);
    expect(logs, ['hello 1']);
  });

  test('self-tests run one by one and report each failure', () async {
    final r = await e.selfTest();
    expect(r.map((t) => t.name), ['lists items', 'fails plainly', 'runs away', 'still works after a runaway']);
    expect(r.map((t) => t.passed), [true, false, false, true]);
    expect(r[1].error!.code, 'broken');
    expect(r[1].error!.message, 'The site changed');
    expect(r[2].error!.code, 'timeout');
    expect((await e.selfTest(only: ['lists items'])).single.passed, isTrue);
    final none = Extension(home: home, code: 'var extension = {manifest: {}};', manifest: e.manifest, cache: cache);
    addTearDown(none.dispose);
    expect(await none.selfTest(), isEmpty);
  });

  test('the methods an extension has', () async {
    final m = await e.methods();
    expect(m, containsAll(['list', 'settings', 'spin']));
    expect(m, isNot(contains('manifest')));
    final klass = Extension(
        home: home,
        code: 'class A { a() {} } class B extends A { b() {} } var extension = new B(); extension.manifest = {};',
        manifest: e.manifest,
        cache: cache);
    addTearDown(klass.dispose);
    expect(await klass.methods(), {'a', 'b'});
  });

  test('idle shutdown', () async {
    final quick = Extension(home: home, code: ext, manifest: e.manifest, cache: cache, idleTimeout: const Duration(milliseconds: 100));
    addTearDown(quick.dispose);
    await quick.call('settings');
    expect(quick.running, isTrue);
    await Future.delayed(const Duration(milliseconds: 300));
    expect(quick.running, isFalse);
    expect(await quick.call('settings'), isA<Map>());
  });

  group('idle engines', () {
    List<Extension> make(int n, IdleEngines idle) {
      final l = [for (var i = 0; i < n; i++) Extension(home: home, code: ext, manifest: e.manifest, cache: cache, idleEngines: idle)];
      for (final x in l) {
        addTearDown(x.dispose);
      }
      return l;
    }

    test('past the limit, the engine idle the longest stops at once and starts again when called', () async {
      final l = make(3, IdleEngines(max: 2));
      for (final x in l) {
        await x.call('settings');
      }
      expect([for (final x in l) x.running], [false, true, true]);
      expect(await l[0].call('settings'), isA<Map>());
      expect([for (final x in l) x.running], [true, false, true]);
    });

    test('a call makes its engine the newest', () async {
      final l = make(3, IdleEngines(max: 2));
      await l[0].call('settings');
      await l[1].call('settings');
      await l[0].call('settings');
      await l[2].call('settings');
      expect([for (final x in l) x.running], [true, false, true]);
    });

    test('an engine with a call running is never stopped for the limit', () async {
      final l = make(3, IdleEngines(max: 1));
      await l[0].call('settings');
      final slow = l[0].call('sleepy', [300]);
      await l[1].call('settings');
      await l[2].call('settings');
      expect(await slow, 'awake');
      expect(l[0].running, isTrue);
    });
  });

  test('concurrent first calls share one engine', () async {
    final r = await Future.wait([for (var i = 0; i < 5; i++) e.call('sleepy', [20])]);
    expect(r, List.filled(5, 'awake'));
  });

  test('code given as load is read when the engine first starts, once, and a failed read fails only that call', () async {
    var reads = 0;
    var fail = true;
    final lazy = Extension(
        home: home,
        load: () async {
          reads++;
          if (fail) throw ExtensionException(ExtensionException.load, 'Its file is missing');
          return (code: ext, files: const <String, Uint8List>{});
        },
        manifest: e.manifest,
        cache: cache);
    addTearDown(lazy.dispose);
    expect(reads, 0);
    await expectLater(lazy.call('sleepy', [1]), throwsA(isA<ExtensionException>().having((x) => x.message, 'message', 'Its file is missing')));
    fail = false;
    expect(await Future.wait([lazy.call('sleepy', [1]), lazy.call('sleepy', [1])]), ['awake', 'awake']);
    await lazy.shutdown();
    expect(await lazy.call('sleepy', [1]), 'awake');
    expect(reads, 2, reason: 'once for the failed call, once for the engine that started; a restart reuses it');
  });

  test('a started extension keeps its script in UTF-8, and a restart runs all of it', () async {
    final sent = <Object?>[];
    final wide = Extension(
        home: () async => _Watched(sent),
        code: 'globalThis.extension = {manifest: {id: "site.wide"}, says: () => "夜 ñ 🌙"};',
        manifest: {...e.manifest, 'id': 'site.wide'},
        cache: cache);
    addTearDown(wide.dispose);
    for (var i = 0; i < 2; i++) {
      expect(await wide.call('says', const []), '夜 ñ 🌙');
      await wide.shutdown();
    }
    expect(sent, [isA<Uint8List>(), isA<Uint8List>()]);
    expect(identical(sent[0], sent[1]), isTrue, reason: 'not made again for each start');
  });

  test('a big listing parses in the worker', () async {
    final sw = Stopwatch()..start();
    final r = await e.call('list', [base, 2400]) as Map;
    expect((r['items'] as List).length, 2400);
    // ignore: avoid_print
    print('2400-item listing: fetch + select ${sw.elapsedMilliseconds} ms');
  });
}

/// Milliseconds between the starts the rate limiter counted for [n] requests to [path].
Future<List<int>> startGaps(Extension x, int n, [String path = '/limited']) async {
  final t = <DateTime>[];
  x.siteLimits.onStart = (_, at) => t.add(at);
  await x.call('sent', [n, path]);
  x.siteLimits.onStart = null;
  return [for (var i = 1; i < t.length; i++) t[i].difference(t[i - 1]).inMicroseconds ~/ 1000];
}

/// Stands in for Cronet: answers every HTTPS request with the time it reached the transport.

/// Starts engines beside the test, noting the extension's script as it was sent.
class _Watched implements ExtensionHome {
  final List<Object?> sent;
  _Watched(this.sent);

  @override
  bool get lost => false;

  @override
  Future<void> start(List<Object?> boot, SendPort exit) {
    sent.add(((boot[1] as List).last as List)[1]);
    return JsHere(NetHost.from(null)).start(boot, exit);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}
