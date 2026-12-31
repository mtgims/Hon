import 'dart:async';
import 'dart:io';

import 'package:extension_engine/extension_engine.dart';
import 'package:test/test.dart';

import 'support/apart.dart';

// A site behind a Cloudflare-style check: pages need the clearance cookie, and only with the
// browser's User-Agent.
const _browser = 'Mozilla/5.0 (Test browser)';
const _code = r'''
var extension = {
  manifest: { id: 'check.test', name: 'Check', version: '1.0.0', fetchHosts: ['127.0.0.1', 'localhost', 'site.test'] },
  async page(url, opts) {
    try { var r = await host.fetch(url, opts); return [r.status, await r.text()]; } catch (e) { return ['error', e.code, e.message]; }
  },
  async both(url) { return Promise.all([this.page(url + '/a'), this.page(url + '/b')]); },
};
''';

void main() => inBothHomes(checks);

void checks(Future<ExtensionHome?> Function() home) {
  late HttpServer server;
  late String base;
  var answer = true;
  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((r) async {
      final res = r.response;
      final cleared = r.cookies.any((c) => c.name == 'cf_clearance' && c.value == 'ok') && r.headers.value('user-agent') == _browser;
      if (r.uri.path == '/blocked') {
        res.statusCode = 403;
        res.headers
          ..set('server', 'cloudflare')
          ..contentType = ContentType.html;
        res.write('<html><head><title>Attention Required! | Cloudflare</title></head><body><div id="cf-error-details">'
            '<h1>Sorry, you have been blocked</h1></div><script src="/cdn-cgi/challenge-platform/scripts/jsd/main.js"></script></body></html>');
      } else if (cleared || !answer) {
        if (!cleared) res.statusCode = 403;
        res.write(cleared ? 'page ${r.uri.path}' : 'plain 403 page');
      } else {
        res.statusCode = 403;
        res.headers
          ..set('cf-mitigated', 'challenge')
          ..set('server', 'cloudflare')
          ..contentType = ContentType.html;
        res.write('<html><head><title>Just a moment...</title></head></html>');
      }
      await res.close();
    });
    base = 'http://127.0.0.1:${server.port}';
  });
  tearDownAll(() => server.close(force: true));
  setUp(() => answer = true);

  Future<Extension> make({Future<BrowserCheckPass?> Function(Uri, List<String>)? solve, Map<String, String>? agents, void Function(Map<String, String>)? onAgents}) async =>
      Extension(home: home, code: _code, manifest: await Extension.readManifest(_code), cache: ExtensionCache(), onBrowserCheck: solve == null ? null : (u, c, _, {required person}) => solve(u, c), agents: agents ?? const {}, onAgents: onAgents);

  test('a check met while carrying a pass says how old the pass was', () async {
    final met = <(String, bool, Duration?, String)>[];
    final earned = DateTime.now().subtract(const Duration(hours: 2));
    final e = Extension(
      home: home,
      code: _code,
      manifest: await Extension.readManifest(_code),
      cache: ExtensionCache(),
      cookies: [
        {'name': 'cf_clearance', 'value': 'turned down', 'domain': '127.0.0.1', 'path': '/', 'expires': earned.add(const Duration(days: 365)).millisecondsSinceEpoch},
      ],
      agents: const {'127.0.0.1': _browser},
      onBrowserCheck: (u, _, _, {required person}) async => (cookies: [{'name': 'cf_clearance', 'value': 'ok'}], userAgent: _browser),
      onChallenge: (host, {required hadPass, passAge, required agent}) => met.add((host, hadPass, passAge, agent)),
    );
    addTearDown(e.dispose);
    expect(await e.call('page', ['$base/a']), [200, 'page /a']);
    expect(met, hasLength(1), reason: 'the pass from the check went through');
    final (host, hadPass, age, agent) = met.single;
    expect((host, hadPass, agent), ('127.0.0.1', true, _browser));
    expect(age!.inMinutes, inInclusiveRange(119, 121));

    final none = <bool>[];
    final f = Extension(
      home: home,
      code: _code,
      manifest: await Extension.readManifest(_code),
      cache: ExtensionCache(),
      onChallenge: (host, {required hadPass, passAge, required agent}) => none.add(hadPass && passAge == null),
    );
    addTearDown(f.dispose);
    await f.call('page', ['$base/a']);
    expect(none, [false], reason: 'a request with no pass met the check');
  });

  test('a passed check gives the cookie and the browser identity, then the request goes through', () async {
    final asked = <Uri>[];
    Map<String, String>? kept;
    final e = await make(
      solve: (u, _) async {
        asked.add(u);
        await Future.delayed(const Duration(milliseconds: 50));
        return (cookies: [{'name': 'cf_clearance', 'value': 'ok'}], userAgent: _browser);
      },
      onAgents: (a) => kept = a,
    );
    addTearDown(e.dispose);
    expect(await e.call('both', [base]), [[200, 'page /a'], [200, 'page /b']]);
    expect(asked, hasLength(1), reason: 'requests that meet the check at once share one browser');
    expect(kept, {'127.0.0.1': _browser});
    expect(e.agentFor(Uri.parse('$base/x')), _browser);
    expect(e.cookies.map((c) => c['name']), contains('cf_clearance'));

    // A restart keeps passing with what was kept.
    final again = await make(agents: kept);
    addTearDown(again.dispose);
    // (its jar starts empty here, so the check comes back; with no solver that is a clear error)
    expect(await again.call('page', ['$base/a']), ['error', 'browserCheck', contains('cannot show one')]);
  });

  // A script that sets its own User-Agent, or a request to another of the site's hosts, voided
  // the pass and brought the check straight back.
  test("a passed check's browser identity goes with every request the pass covers", () async {
    final asked = <Uri>[];
    Map<String, String>? kept;
    final e = await make(
      solve: (u, _) async {
        asked.add(u);
        return (cookies: [{'name': 'cf_clearance', 'value': 'ok'}], userAgent: _browser);
      },
      onAgents: (a) => kept = a,
    );
    addTearDown(e.dispose);
    expect(await e.call('page', ['$base/a']), [200, 'page /a']);
    expect(await e.call('page', ['$base/b', {'headers': {'User-Agent': 'Script/1'}}]), [200, 'page /b']);
    expect(asked, hasLength(1), reason: "the script's own User-Agent would have voided the pass");
    expect(kept!['127.0.0.1'], _browser);

    // Passed at www: the cookie covers the whole site, and so does the identity (the test
    // server stands in for site.test as a proxy).
    final w = Extension(
      home: home,
      code: _code,
      manifest: await Extension.readManifest(_code),
      cache: ExtensionCache(),
      net: NetConfig(proxy: '127.0.0.1:${server.port}'),
      onBrowserCheck: (u, _, _, {required person}) async => (cookies: [{'name': 'cf_clearance', 'value': 'ok', 'domain': '.site.test'}], userAgent: _browser),
      onAgents: (a) => kept = a,
    );
    addTearDown(w.dispose);
    expect(await w.call('page', ['http://www.site.test/a']), [200, 'page /a']);
    expect(kept, {'site.test': _browser, 'www.site.test': _browser});
    expect(await w.call('page', ['http://api.site.test/b']), [200, 'page /b'], reason: 'no second check at another host');
  });

  test('a check met by a data request is shown on the site\'s home page; a page request shows that page', () async {
    final asked = <Uri>[];
    final e = await make(solve: (u, _) async {
      asked.add(u);
      return (cookies: [{'name': 'cf_clearance', 'value': 'ok'}], userAgent: _browser);
    });
    addTearDown(e.dispose);
    expect(await e.call('page', ['$base/api/list?x=1', {'headers': {'Accept': 'application/json'}}]), [200, 'page /api/list']);
    expect(asked.single.toString(), '$base/', reason: 'raw data in the check window says nothing to the user');

    final p = await make(solve: (u, _) async {
      asked.add(u);
      return (cookies: [{'name': 'cf_clearance', 'value': 'ok'}], userAgent: _browser);
    });
    addTearDown(p.dispose);
    expect(await p.call('page', ['$base/manga/1', {'headers': {'Accept': 'text/html,*/*'}}]), [200, 'page /manga/1']);
    expect(asked.last.toString(), '$base/manga/1');
  });

  test('without a pass, or when asked not to, the check is an error or the raw page', () async {
    final none = await make(solve: (_, _) async => null);
    addTearDown(none.dispose);
    expect(await none.call('page', ['$base/a']), ['error', 'browserCheck', contains('was not passed')]);
    expect(await none.call('page', ['$base/a', {'browserCheck': false}]), [403, contains('Just a moment')]);

    final useless = await make(solve: (_, _) async => (cookies: <Map<String, Object?>>[], userAgent: _browser));
    addTearDown(useless.dispose);
    expect(await useless.call('page', ['$base/a']), ['error', 'browserCheck', contains('still asks')]);

    answer = false;
    final plain = await make(solve: (_, _) => throw StateError('not a check'));
    addTearDown(plain.dispose);
    expect(await plain.call('page', ['$base/a']), [403, 'plain 403 page'], reason: 'an ordinary 403 is just a response');
  });

  Future<Extension> timed(Future<BrowserCheckPass?> Function(OnScreen onScreen) solve) async {
    final e = Extension(
      home: home,
      code: _code,
      manifest: await Extension.readManifest(_code),
      cache: ExtensionCache(),
      callTimeout: const Duration(seconds: 1),
      callCeiling: const Duration(seconds: 2),
      onBrowserCheck: (u, _, onScreen, {required person}) => solve(onScreen),
    );
    addTearDown(e.dispose);
    return e;
  }

  const passed = (cookies: [{'name': 'cf_clearance', 'value': 'ok'}], userAgent: _browser);

  test('a check passed out of sight is not work, but counts toward the ceiling', () async {
    final quick = await timed((_) async {
      await Future.delayed(const Duration(milliseconds: 1500));
      return passed;
    });
    expect(await quick.call('page', ['$base/slow']), [200, 'page /slow'], reason: 'past the work limit, within the ceiling');
    final stuck = await timed((_) => Completer<BrowserCheckPass?>().future);
    final at = DateTime.now();
    await expectLater(
        stuck.call('page', ['$base/slow']),
        throwsA(isA<ExtensionException>()
            .having((e) => e.code, 'code', 'timeout')
            .having((e) => e.message, 'message', contains('waiting on a browser check at 127.0.0.1'))));
    expect(DateTime.now().difference(at), lessThan(const Duration(seconds: 4)));
  });

  test('time a person spends on the check page counts against nothing', () async {
    final e = await timed((onScreen) => onScreen(() async {
          await Future.delayed(const Duration(milliseconds: 3000));
          return passed;
        }));
    expect(await e.call('page', ['$base/slow']), [200, 'page /slow']);
  });

  test('says when a check starts, and when another request joins one', () async {
    final gate = Completer<void>(), again = <String>[];
    var told = 0;
    final e = Extension(
      home: home,
      code: _code,
      manifest: await Extension.readManifest(_code),
      cache: ExtensionCache(),
      onCheckAgain: again.add,
      onBrowserCheck: (_, _, _, {required person}) async {
        await gate.future;
        return passed;
      },
    );
    addTearDown(e.dispose);
    final started = Completer<void>();
    e.onCheck(() {
      told++;
      if (!started.isCompleted) started.complete();
    });
    final off = e.onCheck(() => fail('taken back'));
    off();
    final first = e.call('page', ['$base/a']);
    await started.future;
    expect(again, isEmpty);
    var late = false;
    e.onCheck(() => late = true);
    expect(late, isTrue, reason: 'one is under way');
    final second = e.call('page', ['$base/b']);
    while (again.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(again, ['127.0.0.1']);
    expect(told, 1);
    gate.complete();
    expect(await first, [200, 'page /a']);
    expect(await second, [200, 'page /b']);
  });

  test("a block page is a plain response: there is no check to pass", () async {
    var asked = false;
    final e = await make(solve: (_, _) async {
      asked = true;
      return null;
    });
    addTearDown(e.dispose);
    expect(await e.call('page', ['$base/blocked']), [403, contains('you have been blocked')]);
    expect(asked, isFalse);
  });
}
