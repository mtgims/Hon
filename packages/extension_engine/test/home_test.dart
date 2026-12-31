import 'dart:collection';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:extension_engine/extension_engine.dart';
import 'package:extension_engine/src/credentials.dart';
import 'package:extension_engine/src/net.dart';
import 'package:test/test.dart';

import 'support/apart.dart';

const _code = r'''
var extension = {
  manifest: { id: 'com.home', name: 'Home', version: '1.0.0', hosts: ['site.test'] },
  async text(url) { return (await host.fetch(url)).text(); },
  read(path) { return host.files.read(path); },
};
''';

/// Says it's the app's own client.
class _Beside implements Transport {
  @override
  Future<TransportResponse> send(String method, Uri uri, Map<String, String> headers, List<int>? body, Duration timeout) async =>
      TransportResponse(200, {'content-type': ['text/plain']}, Stream.value(utf8.encode('beside the app')));
  @override
  void close() {}
}

void main() {
  keepTimerWaiting();
  Future<Extension> make(ExtensionHome home, {Map<String, Uint8List> files = const {}}) async {
    final e = Extension(
        code: _code,
        files: files,
        manifest: await Extension.readManifest(_code),
        cache: ExtensionCache(),
        net: const NetConfig(platform: _Beside.new),
        home: () async => home);
    addTearDown(e.dispose);
    return e;
  }

  test("an engine in a home uses that home's network client", () async {
    final e = await make(ExtensionHome(await openApart()));
    expect(await e.call('text', ['https://site.test/page']), 'platform GET /page, set-cookie kept');
  });

  test("a package's files get there, views of others included", () async {
    final all = utf8.encode('one two');
    final e = await make(ExtensionHome(await openApart()),
        files: UnmodifiableMapView({'a.txt': Uint8List.sublistView(all, 4), 'b.txt': all.asUnmodifiableView()}));
    expect(await e.call('read', ['a.txt']), 'two');
    expect(await e.call('read', ['b.txt']), 'one two');
  });

  test('a home that never answers is given up, and the engine runs beside the app', () async {
    final nobody = ReceivePort()..listen((_) {});
    addTearDown(nobody.close);
    final home = ExtensionHome(nobody.sendPort, patience: const Duration(milliseconds: 300));
    final e = await make(home);
    expect(await e.call('text', ['https://site.test/page']), 'beside the app');
    expect(home.lost, isTrue);
    await home.gone;
    final next = await make(home);
    final sw = Stopwatch()..start();
    expect(await next.call('text', ['https://site.test/page']), 'beside the app');
    expect(sw.elapsedMilliseconds, lessThan(300), reason: 'it was not waited for again');
  });

  test('a home whose network client dies during a call ends, and the next call works', () async {
    final home = ExtensionHome(await openApart());
    final e = await make(home);
    final stuck = expectLater(e.call('text', ['https://site.test/die']), throwsA(isA<ExtensionException>()));
    await home.gone.timeout(const Duration(seconds: 10));
    e.settings = const {};
    await stuck;
    expect(await e.call('text', ['https://site.test/page']), 'beside the app');
  });

  test('what an engine starts with comes back whole', () {
    final slots = ReceivePort();
    addTearDown(slots.close);
    final back = NetSetup.fromMessage(
        NetSetup(
                NetConfig(
                    userAgent: 'UA',
                    proxy: '127.0.0.1:9',
                    rateLimits: [
                      RateLimit('a.test', 3, const Duration(milliseconds: 1500), path: RegExp('^/x'), signedIn: true, images: true),
                      const RateLimit('b.test', 1, Duration(seconds: 2)),
                    ],
                    rateLimited: false,
                    perHost: 2,
                    maxBody: 123,
                    keepPages: 5,
                    keepParsed: const Duration(milliseconds: 70),
                    trustedCertificates: const [1, 2],
                    platform: DartTransport.new),
                const [{'name': 'c', 'value': 'v'}],
                Credentials(nonce: 'n0', hosts: const ['a.test'], values: const ['s3cret'], loginCookies: const ['sid']),
                agents: const {'a.test': 'Browser'},
                reach: const ['a.test', 'b.test'],
                files: {'f': Uint8List.fromList(const [7])},
                slots: slots.sendPort,
                blocked: const {'b.test': 99})
            .toMessage(),
        _Beside.new);
    final c = back.config;
    expect((c.userAgent, c.proxy, c.rateLimited, c.perHost, c.maxBody, c.keepPages, c.keepParsed),
        ('UA', '127.0.0.1:9', false, 2, 123, 5, const Duration(milliseconds: 70)));
    expect([for (final l in c.rateLimits) (l.host, l.requests, l.per, l.path?.pattern, l.signedIn, l.images)], [
      ('a.test', 3, const Duration(milliseconds: 1500), '^/x', true, true),
      ('b.test', 1, const Duration(seconds: 2), null, null, false),
    ]);
    expect(c.trustedCertificates, [1, 2]);
    expect(c.platform!(), isA<_Beside>());
    expect(back.cookies, [{'name': 'c', 'value': 'v'}]);
    final k = back.credentials;
    expect((k.nonce, k.hosts.single, k.values.single, k.loginCookies.single), ('n0', 'a.test', 's3cret', 'sid'));
    expect(back.agents, {'a.test': 'Browser'});
    expect(back.reach, ['a.test', 'b.test']);
    expect(back.files, {'f': [7]});
    expect(back.blocked, {'b.test': 99});
    expect(back.slots, slots.sendPort);
  });
}
