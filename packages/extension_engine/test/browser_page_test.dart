import 'dart:io';

import 'package:extension_engine/extension_engine.dart';
import 'package:test/test.dart';

import 'support/apart.dart';

const _browser = 'Mozilla/5.0 (Test browser)';
const _code = r'''
var extension = {
  manifest: { id: 'page.test', name: 'Page', version: '1.0.0', hosts: ['localhost'], fetchHosts: ['127.0.0.1'] },
  async run(options) { try { return await host.browser.run(options); } catch (e) { return ['error', e.code, e.message]; } },
  async check(url, names, then) {
    try { await host.browser.check(url, { cookies: names }); } catch (e) { return ['error', e.code, e.message]; }
    var r = await host.fetch(then);
    return [r.status, await r.text()];
  },
  async bytes(url) {
    var r = await host.fetch(url);
    var b = await r.bytes();
    var hidden = b.map(function (x) { return x ^ 0x5a; });
    return [b.length, await r.bytes('hex'), await host.crypto.inflate(hidden.map(function (x) { return x ^ 0x5a; }), 'raw')];
  },
};
''';

void main() => inBothHomes(pages);

void pages(Future<ExtensionHome?> Function() home) {
  late HttpServer server;
  late String base;
  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((r) async {
      final res = r.response;
      if (r.uri.path == '/deflated') {
        res.add(ZLibEncoder(raw: true).convert('hidden text'.codeUnits));
      } else {
        final passed = r.cookies.any((c) => c.name == 'pass' && c.value == 'ok') && r.headers.value('user-agent') == _browser;
        res.write(passed ? 'welcome' : 'challenge');
      }
      await res.close();
    });
    base = 'http://127.0.0.1:${server.port}';
  });
  tearDownAll(() => server.close(force: true));

  Future<Extension> make({Future<String?> Function(BrowserRun)? run, Future<BrowserCheckPass?> Function(Uri, List<String>)? check}) async {
    final e = Extension(home: home, code: _code, manifest: await Extension.readManifest(_code), cache: ExtensionCache(), onBrowserRun: run, onBrowserCheck: check == null ? null : (u, c, _, {required person}) => check(u, c));
    addTearDown(e.dispose);
    return e;
  }

  test('response bytes and raw inflate', () async {
    final e = await make();
    final got = await e.call('bytes', ['$base/deflated']) as List;
    expect(got[0], greaterThan(0));
    expect(got[1], matches(RegExp(r'^[0-9a-f]+$')));
    expect(got[2], 'hidden text');
  });

  test('browser.run passes the page and gives back the value', () async {
    BrowserRun? asked;
    final e = await make(run: (r) async {
      asked = r;
      return '{"kid":"k1","n":[1,2]}';
    });
    expect(await e.call('run', [
      {'url': 'https://localhost/', 'html': '<script>x</script>', 'expression': 'window.key || null', 'timeout': 5000},
    ]), {'kid': 'k1', 'n': [1, 2]});
    expect(asked!.url, Uri.parse('https://localhost/'));
    expect(asked!.html, '<script>x</script>');
    expect(asked!.expression, 'window.key || null');
    expect(asked!.timeout, const Duration(seconds: 5));
  });

  test('browser.run refuses other hosts, plain http and apps without pages', () async {
    final e = await make(run: (_) async => 'null');
    expect(await e.call('run', [{'url': 'https://example.com/', 'expression': '1'}]), ['error', 'hostNotListed', contains('example.com')]);
    expect(await e.call('run', [{'url': 'http://localhost/', 'expression': '1'}]), ['error', 'badUrl', contains('https')]);
    expect(await e.call('run', [{'url': 'https://localhost/'}]), ['error', 'browser', contains('expression')]);
    expect(await e.call('run', [{'url': 'https://localhost/', 'expression': '1'}]), isNull);
    final none = await make();
    expect(await none.call('run', [{'url': 'https://localhost/', 'expression': '1'}]), ['error', 'browser', contains('cannot open')]);
  });

  test("browser.check shows the site's own check and keeps its cookie and browser", () async {
    final asked = <(Uri, List<String>)>[];
    final e = await make(check: (u, names) async {
      asked.add((u, names));
      return (cookies: [{'name': 'pass', 'value': 'ok'}, {'name': 'other', 'value': 'x'}], userAgent: _browser);
    });
    final page = 'http://localhost:${server.port}/';
    expect(await e.call('check', ['https://localhost/challenge', ['pass'], page]), [200, 'welcome']);
    expect(asked.single.$1, Uri.parse('https://localhost/challenge'));
    expect(asked.single.$2, ['pass']);
    expect(e.agentFor(Uri.parse(page)), _browser);
    expect(await e.call('check', ['http://localhost/challenge', ['pass'], page]), ['error', 'badUrl', anything]);
    expect(await e.call('check', ['https://example.com/', ['pass'], page]), ['error', 'hostNotListed', anything]);
    final none = await make(check: (_, _) async => null);
    expect(await none.call('check', ['https://localhost/challenge', ['pass'], 'http://localhost/']), ['error', 'browserCheck', contains('was not passed')]);
  });
}
