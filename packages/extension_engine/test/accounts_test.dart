import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:extension_engine/extension_engine.dart';
import 'package:test/test.dart';
import 'package:test/test.dart' as t show test;

const _test = t.test;

// Sign-ins, secrets, persistent cookies and storage. The HTTPS server uses a throwaway
// certificate from a test CA made with openssl, trusted through NetConfig.trustedCertificates.

late HttpServer plain, secure;
late String http, https, httpsUndeclared;
late List<int> cert; // the CA
final hits = <String>[];

/// What /echo got, as the server saw it (the script's copy is masked).
final received = <Map<String, Object?>>[];
const sid = '0123456789abcdef0123456789abcdef';

Future<void> serve(HttpRequest r) async {
  hits.add('${r.requestedUri.scheme}:${r.uri.path}');
  final res = r.response;
  final to = r.uri.queryParameters['to'];
  switch (r.uri.path) {
    case '/echo':
      final seen = {
        'scheme': r.requestedUri.scheme,
        'query': r.uri.queryParameters,
        'key': r.headers.value('x-key'),
        'cookie': r.headers.value('cookie'),
        'body': await utf8.decodeStream(r),
      };
      received.add(seen);
      res.headers.contentType = ContentType.json;
      res.headers.set('x-seen', r.headers.value('x-key') ?? '');
      res.write(jsonEncode(seen));
    case '/reflect':
      res.write('You searched for ${r.uri.queryParameters['q']}');
    case '/reflect-json':
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode({'q': r.uri.queryParameters['q']}));
    case '/reflect-html':
      res.write('<input value="${htmlEscape.convert(r.uri.queryParameters['q']!)}">');
    case '/signin':
      res.headers.add('set-cookie', 'sid=$sid; Path=/; Secure; HttpOnly');
      res.headers.add('set-cookie', 'uid=1234; Path=/');
      res.headers.add('set-cookie', 'theme=dark; Path=/');
    case '/redirect':
      res.statusCode = int.parse(r.uri.queryParameters['code'] ?? '302');
      res.headers.set('location', to!);
  }
  await res.close();
}

const code = r'''
var extension = {
  manifest: {
    id: 'secure.site', name: 'Secure', version: '1.0.0',
    hosts: ['127.0.0.1'],
    fetchHosts: ['localhost'],
    login: { url: 'https://127.0.0.1/login', cookies: ['sid', 'uid'] },
    settings: [{ key: 'apiKey', type: 'password', label: 'API key' }, { key: 'lang', type: 'text', default: 'en' }],
  },
  settings() { return host.settings; },
  async echo(url, opts) {
    var r = await host.fetch(url, opts);
    return { url: r.url, seen: r.headers['x-seen'], body: /json/.test(r.headers['content-type'] || '') ? await r.json() : await r.text() };
  },
  async fail(url, opts) { try { await host.fetch(url, opts); return 'sent'; } catch (e) { return e.code; } },
  async withKey(url) { return this.echo(url, { headers: { 'x-key': host.settings.apiKey } }); },
  async signIn(base) { await host.fetch(base + '/signin'); return host.cookies.get(base); },
  async cookies(url) { return host.cookies.get(url); },
  async setCookie(url, c) {
    if (c.value === 'apiKey') c.value = host.settings.apiKey;
    try { await host.cookies.set(url, c); } catch (e) { return e.code; }
    return host.cookies.get(url);
  },
  async clear(url) { await host.cookies.clear(url); return host.cookies.get(url); },
  async uidInBody(url) { var c = await host.cookies.get(url); return this.echo(url + '/echo', { json: { uid: c.uid } }); },
  async store(k, v) {
    try { if (v !== undefined) await host.storage.set(k, v); } catch (e) { return e.code; }
    return [await host.storage.get(k), await host.storage.keys()];
  },
  async unstore(k) { await host.storage.remove(k); return host.storage.keys(); },
};
''';

/// A test CA, and a server certificate it signs (key.pem, cert.pem); clients trust ca.pem.
/// Apple's TLS checks (Dart uses them on macOS and iOS) refuse a CA certificate served as the
/// server's own, want serverAuth and a subjectAltName, and drop a certificate that has an
/// extension twice. Everything comes from this config, so no openssl version adds its own
/// defaults (1.1.1 kept the default config's basicConstraints next to an -addext one).
Future<bool> makeCert(Directory dir) async {
  final d = dir.path;
  Future<bool> run(List<String> args) async => (await Process.run('openssl', args, workingDirectory: d)).exitCode == 0;
  await File('$d/test.cnf').writeAsString('''
[req]
distinguished_name = dn
[dn]
[ca]
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign
[server]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = serverAuth
subjectAltName = IP:127.0.0.1,DNS:localhost
''');
  final ec = ['-config', 'test.cnf', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:prime256v1', '-nodes'];
  try {
    return await run(['req', '-x509', ...ec, '-extensions', 'ca', '-days', '2', '-subj', '/CN=Hon test CA',
          '-keyout', 'ca.key', '-out', 'ca.pem']) &&
        await run(['req', '-new', ...ec, '-subj', '/CN=localhost', '-keyout', 'key.pem', '-out', 'server.csr']) &&
        await run(['x509', '-req', '-in', 'server.csr', '-CA', 'ca.pem', '-CAkey', 'ca.key', '-set_serial', '1',
          '-days', '2', '-extfile', 'test.cnf', '-extensions', 'server', '-out', 'cert.pem']);
  } on ProcessException {
    return false;
  }
}

void main() {
  var tls = false;
  setUpAll(() async {
    plain = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    plain.listen(serve);
    http = 'http://127.0.0.1:${plain.port}';
    final dir = await Directory.systemTemp.createTemp('ext-tls');
    tls = await makeCert(dir);
    if (tls) {
      cert = await File('${dir.path}/ca.pem').readAsBytes();
      final ctx = SecurityContext()
        ..useCertificateChain('${dir.path}/cert.pem')
        ..usePrivateKey('${dir.path}/key.pem');
      secure = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, ctx);
      secure.listen(serve);
      https = 'https://127.0.0.1:${secure.port}';
      httpsUndeclared = 'https://localhost:${secure.port}';
    }
    await dir.delete(recursive: true);
  });
  tearDownAll(() async {
    await plain.close(force: true);
    if (tls) await secure.close(force: true);
  });

  late Map<String, Object?> manifest;
  final saved = <List<Map<String, Object?>>>[];
  final open = <Extension>[];
  setUp(() async {
    manifest = await Extension.readManifest(code);
    hits.clear();
    received.clear();
    saved.clear();
  });
  tearDown(() async {
    for (final e in open) {
      await e.dispose();
    }
    open.clear();
  });

  Extension make({Map<String, String> secrets = const {'apiKey': 'k3y-0f-the-user'}, List<Map<String, Object?>> cookies = const [],
      ExtensionStorage? storage, Map<String, Object?> settings = const {}, bool trustTestCa = true}) {
    final e = Extension(
        code: code,
        manifest: manifest,
        cache: ExtensionCache(),
        settings: settings,
        secrets: secrets,
        cookies: cookies,
        storage: storage,
        net: NetConfig(trustedCertificates: tls && trustTestCa ? cert : null),
        onCookies: saved.add);
    open.add(e);
    return e;
  }

  group('manifest', () {
    Future<void> bad(String m, String why) => expectLater(
        Extension.readManifest('var extension = {manifest: {id: "x.y", name: "X", version: "1.0.0", $m}};'),
        throwsA(isA<ExtensionException>().having((e) => e.message, 'message', contains(why))));

    test('signing in needs declared hosts, and the login page must be one of them', () async {
      await bad('settings: [{key: "k", type: "password"}]', 'must list its manifest.hosts');
      await bad('login: {cookies: ["s"]}', 'must list its manifest.hosts');
      await bad('hosts: ["a.com"], login: {url: "https://b.com/", cookies: ["s"]}', 'login.url');
      await bad('hosts: ["a.com"], login: {url: "http://a.com/", cookies: ["s"]}', 'login.url');
      await bad('hosts: ["a.com"], login: {cookies: []}', 'cookies or the password settings');
      await bad('hosts: ["a.com"], login: {}', 'cookies or the password settings');
      await bad('hosts: ["a.com"], settings: [{key: "k", type: "text"}], login: {secrets: ["k"]}', 'keys of password settings');
      await bad('hosts: ["https://a.com"]', 'manifest.hosts');
      await bad('settings: [{type: "text"}]', 'needs a key');
      expect(manifest['hosts'], ['127.0.0.1']);
    });
  });

  test('a key can be the sign-in', () async {
    const m = 'var extension = {manifest: {id: "x.y", name: "X", version: "1.0.0", hosts: ["a.com"], '
        'settings: [{key: "key", type: "password"}], login: {secrets: ["key"]}}};';
    final man = await Extension.readManifest(m);
    final e = Extension(code: m, manifest: man, cache: ExtensionCache());
    open.add(e);
    expect(e.loginSecrets, ['key']);
    expect(e.signedIn, isFalse);
    e.secrets = {'key': 'abc'};
    expect(e.signedIn, isTrue);
    e.secrets = {'key': ''};
    expect(e.signedIn, isFalse);
  });

  test('password settings reach scripts as placeholders, and never through settings', () async {
    final e = make(settings: {'apiKey': 'leaked', 'lang': 'ja'});
    final s = await e.call('settings') as Map;
    expect(s['lang'], 'ja');
    expect(s['apiKey'], matches(RegExp(r'^__secret_[a-z0-9]{16}_0__$')));
    expect(e.settings, {'lang': 'ja'});
    expect(e.secretKeys, ['apiKey']);
    final unset = make(secrets: const {});
    expect((await unset.call('settings') as Map)['apiKey'], '');
  });

  group('over HTTPS', () {
    void test(String name, Future<void> Function() body) => _test(name, () async {
          if (!tls) return markTestSkipped('needs openssl to make a certificate');
          await body();
        });

    test('a secret is filled in for a declared host, and masked in what comes back', () async {
      final e = make();
      final r = await e.call('withKey', ['$https/echo']) as Map;
      expect(received.last['key'], 'k3y-0f-the-user', reason: 'the server gets the real value');
      expect(r['seen'], startsWith('__secret_'), reason: 'echoed in a header, masked');
      expect((r['body'] as Map)['key'], startsWith('__secret_'), reason: 'and in the body');
      final placeholder = (await e.call('settings') as Map)['apiKey'] as String;
      final q = await e.call('echo', ['$https/reflect', {'query': {'q': placeholder}}]) as Map;
      expect(q['body'], 'You searched for $placeholder', reason: 'a page that echoes it gives the script nothing');
      final odd = make(secrets: {'apiKey': 'a&b"c<d>e'});
      final p2 = (await odd.call('settings') as Map)['apiKey'] as String;
      final asJson = await odd.call('echo', ['$https/reflect-json', {'query': {'q': p2}}]) as Map;
      expect(asJson['body'], {'q': p2}, reason: 'JSON-escaped echo is masked too');
      final asHtml = await odd.call('echo', ['$https/reflect-html', {'query': {'q': p2}}]) as Map;
      expect(asHtml['body'], '<input value="$p2">', reason: 'and HTML-escaped');
      final inUrl = await e.call('echo', ['$https/echo?k=$placeholder']) as Map;
      expect((received.last['query'] as Map)['k'], 'k3y-0f-the-user');
      expect(inUrl['url'], endsWith('k=$placeholder'));
    });

    test("a certificate that isn't trusted fails, and says why", () async {
      await expectLater(make(trustTestCa: false).call('echo', ['$https/echo']),
          throwsA(isA<ExtensionException>().having((x) => x.message, 'message', allOf(contains('(CERTIFICATE_VERIFY_FAILED'), isNot(contains('.cc:'))))));
    });

    test('secrets are refused for plain HTTP and for undeclared hosts, before any request', () async {
      final e = make();
      expect(await e.call('withKey', ['$http/echo']).then((_) => 'sent', onError: (Object x) => (x as ExtensionException).code),
          'secretHost');
      final p = (await e.call('settings') as Map)['apiKey'];
      expect(await e.call('fail', ['$httpsUndeclared/echo', {'headers': {'x-key': p}}]), 'secretHost');
      expect(await e.call('fail', ['$http/echo', {'json': {'nested': ['a', p]}}]), 'secretHost');
      expect(await e.call('fail', ['$http/echo', {'form': {'k': p}}]), 'secretHost');
      expect(await e.call('fail', ['$http/echo?k=$p']), 'secretHost');
      expect(hits, isEmpty);
    });

    test('a redirect off the declared hosts drops secret headers and refuses a secret body', () async {
      final e = make();
      final p = (await e.call('settings') as Map)['apiKey'];
      final r = await e.call('echo', ['$https/redirect', {'query': {'to': '$http/echo'}, 'headers': {'x-key': p}}]) as Map;
      expect((r['body'] as Map)['scheme'], 'http');
      expect(received.last['key'], isNull);
      expect(await e.call('fail', ['$https/redirect', {'query': {'to': '$http/echo', 'code': 307}, 'body': 'k=$p'}]),
          'secretHost');
      expect(hits.where((h) => h.startsWith('http:')), hasLength(1));
    });

    test('sign-in cookies: hidden from scripts, HTTPS only, kept for the next start', () async {
      final e = make();
      expect(e.signedIn, isFalse);
      final seen = await e.call('signIn', [https]) as Map;
      expect(seen['theme'], 'dark');
      expect(seen['sid'], matches(RegExp(r'^__secret_\w+_c0__$')));
      expect(seen['uid'], matches(RegExp(r'^__secret_\w+_c1__$')));
      expect(e.signedIn, isTrue);
      expect(saved.last.map((c) => c['name']), containsAll(['sid', 'uid', 'theme']));

      final viaHttps = await e.call('echo', ['$https/echo']) as Map;
      expect(received.last['cookie'], allOf(contains('sid=$sid'), contains('uid=1234')));
      expect((viaHttps['body'] as Map)['cookie'], isNot(contains(sid)), reason: 'a long sign-in cookie is masked');
      await e.call('echo', ['$http/echo']);
      expect(received.last['cookie'], 'theme=dark', reason: 'uid has no Secure flag but is a sign-in cookie');

      await e.call('uidInBody', [https]);
      expect(received.last['body'], '{"uid":"1234"}');

      final next = make(cookies: saved.last);
      expect(next.signedIn, isTrue);
      await next.call('echo', ['$https/echo']);
      expect(received.last['cookie'], contains('sid=$sid'));
    });

    test('scripts can put a secret only into a sign-in cookie', () async {
      final e = make();
      final set = await e.call('setCookie', [https, {'name': 'sid', 'value': 'apiKey'}]) as Map;
      expect(set['sid'], startsWith('__secret_'));
      expect(e.cookies.firstWhere((c) => c['name'] == 'sid')['value'], 'k3y-0f-the-user');
      expect(await e.call('setCookie', [https, {'name': 'other', 'value': 'apiKey'}]), 'secretHost');
      expect(await e.call('setCookie', [http, {'name': 'sid', 'value': 'apiKey'}]), 'secretHost');
    });
  });

  test('the app adds cookies from a web sign-in and clears them to sign out', () async {
    final e = make();
    await e.call('settings');
    expect(e.running, isTrue);
    e.addCookies('https://127.0.0.1/', [
      {'name': 'sid', 'value': sid, 'secure': true},
      {'name': 'uid', 'value': '1234', 'domain': '127.0.0.1'},
    ]);
    expect(e.running, isFalse, reason: 'the engine restarts with the new jar');
    expect(e.signedIn, isTrue);
    expect(saved, hasLength(1));
    expect(await e.call('cookies', ['https://127.0.0.1/']), {'sid': startsWith('__secret_'), 'uid': startsWith('__secret_')});
    expect(() => e.addCookies('https://127.0.0.1/', [{'name': 'x', 'value': '1', 'domain': 'other.com'}]), throwsFormatException);
    expect(e.cookieHeader(Uri.parse('https://127.0.0.1/img.jpg')), 'sid=$sid; uid=1234');
    expect(e.cookieHeader(Uri.parse('http://127.0.0.1/img.jpg')), '', reason: 'sign-in cookies only over HTTPS');
    e.clearCookies();
    expect(e.signedIn, isFalse);
    expect(await e.call('cookies', ['https://127.0.0.1/']), isEmpty);
  });

  test('scripts set and clear plain cookies', () async {
    final e = make();
    expect(await e.call('setCookie', [http, {'name': 'nw', 'value': '1', 'maxAge': 3600}]), {'nw': '1'});
    expect(saved.last.single, containsPair('name', 'nw'));
    expect(await e.call('setCookie', [http, {'name': 'bad name', 'value': '1'}]), 'badCookie');
    expect(await e.call('setCookie', [http, {'name': 'x', 'value': '1', 'domain': 'example.com'}]), 'badCookie');
    expect(await e.call('clear', [http]), isEmpty);
    expect(saved.last, isEmpty);
  });

  group('storage', () {
    test('keeps values across restarts and instances', () async {
      final store = MemoryStorage();
      final e = make(storage: store);
      expect(await e.call('store', ['seen', {'last': 42}]), [{'last': 42}, ['seen']]);
      await e.shutdown();
      expect(await e.call('store', ['seen']), [{'last': 42}, ['seen']]);
      expect(await make(storage: store).call('store', ['seen']), [{'last': 42}, ['seen']]);
      expect(await e.call('unstore', ['seen']), isEmpty);
      expect(await make(storage: MemoryStorage()).call('store', ['seen']), [null, isEmpty]);
    });

    test('has a size limit', () async {
      final e = make(storage: MemoryStorage(maxBytes: 100));
      expect(await e.call('store', ['a', 'x' * 50]), ['x' * 50, ['a']]);
      expect(await e.call('store', ['b', 'y' * 50]), 'storageFull');
      expect(await e.call('store', ['a', 'z' * 80]), ['z' * 80, ['a']], reason: 'replacing a value frees its old size');
      expect(await e.call('store', ['', 1]), 'badKey');
    });

    test('in files', () async {
      final dir = await Directory.systemTemp.createTemp('ext-store');
      addTearDown(() => dir.delete(recursive: true));
      final store = FileStorage(dir, delay: const Duration(milliseconds: 20));
      await make(storage: store).call('store', ['k', [1, 'two']]);
      await store.flush();
      expect(jsonDecode(File('${dir.path}/secure.site.json').readAsStringSync()), {'k': [1, 'two']});
      expect(await make(storage: FileStorage(dir)).call('store', ['k']), [[1, 'two'], ['k']]);
      await make(storage: store).call('unstore', ['k']);
      await store.flush();
      expect(File('${dir.path}/secure.site.json').existsSync(), isFalse);
    });
  });

  group('cookie jar', () {
    test('round-trips, drops expired cookies and refuses cookies for a whole TLD', () {
      final jar = CookieJar();
      final site = Uri.parse('https://www.example.com/a/b');
      expect(jar.save(site, ['a=1; Domain=.example.com; Path=/', 'b=2', 'c=3; Domain=com', 'd=4; Max-Age=0']), isTrue);
      expect(jar.save(site, ['a=1; Domain=.example.com; Path=/']), isFalse, reason: 'nothing changed');
      final back = CookieJar.fromJson(jsonDecode(jsonEncode(jar.toJson())));
      expect(back.header(Uri.parse('https://example.com/')), 'a=1');
      expect(back.header(Uri.parse('https://www.example.com/a/c')), 'b=2; a=1');
      expect(CookieJar.fromJson([{'name': 'x', 'value': '1', 'domain': 'a.com', 'path': '/', 'expires': 0}]).toJson(), isEmpty);
      expect(CookieJar.fromJson('junk').toJson(), isEmpty);
    });

    test('is capped per domain and in total', () {
      final jar = CookieJar(maxCookies: 10, maxPerDomain: 4);
      for (var i = 0; i < 6; i++) {
        jar.save(Uri.parse('https://a.com/'), ['n$i=v']);
      }
      expect(jar.header(Uri.parse('https://a.com/')), 'n2=v; n3=v; n4=v; n5=v');
      for (var i = 0; i < 10; i++) {
        jar.save(Uri.parse('https://s$i.com/'), ['x=y']);
      }
      expect(jar.toJson(), hasLength(10));
    });
  });
}
