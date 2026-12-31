import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:extension_engine/extension_engine.dart';
import 'package:extension_engine/src/ed25519.dart';
import 'package:test/test.dart';

import '../bin/repo.dart' as tool;
import 'tls.dart';

List<int> hex(String h) => [for (var i = 0; i < h.length; i += 2) int.parse(h.substring(i, i + 2), radix: 16)];

String ext(String id, String version) =>
    "var extension = { manifest: { id: '$id', name: 'N $id', version: '$version' }, hi() { return 1; } };";

/// Files the test server serves, by path.
final files = <String, List<int>>{};

final seed = List<int>.generate(32, (i) => i * 7 + 1);
final otherSeed = List<int>.generate(32, (i) => 255 - i);
String pub(List<int> s) => base64.encode(ed25519PublicKey(s));

/// Puts a repo at /[dir]/ with the given extensions, signed by [signer] unless null.
void publish(String dir, Map<String, String> code, {List<int>? signer, List<String>? keys, Map<String, String>? claim}) {
  files.removeWhere((k, _) => k.startsWith('/$dir/'));
  final entries = [
    for (final MapEntry(key: name, value: js) in code.entries)
      {
        'id': claim?[name] ?? name,
        'name': name,
        'version': RegExp(r"version: '([^']+)'").firstMatch(js)![1],
        'url': 'files/$name.js',
        'sha256': sha256.convert(utf8.encode(js)).toString(),
      },
  ];
  for (final MapEntry(key: name, value: js) in code.entries) {
    files['/$dir/files/$name.js'] = utf8.encode(js);
  }
  final index = utf8.encode(jsonEncode({
    'name': 'Repo $dir',
    if (signer != null) 'keys': keys ?? [pub(signer)],
    'extensions': entries,
  }));
  files['/$dir/index.json'] = index;
  if (signer != null) files['/$dir/index.json.sig'] = utf8.encode(base64.encode(ed25519Sign(signer, index)));
}

final hits = <String>[];

void main() {
  keepTimerWaiting();
  late HttpServer server;
  late String base;
  final client = RepoClient();
  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((r) async {
      hits.add(r.uri.path);
      final body = files[r.uri.path];
      if (body == null) r.response.statusCode = 404;
      if (body != null) r.response.add(body);
      await r.response.close();
    });
    base = 'http://127.0.0.1:${server.port}';
  });
  tearDownAll(() => server.close(force: true));
  setUp(() {
    files.clear();
    hits.clear();
  });

  Matcher fails(String code) => throwsA(isA<RepoException>().having((e) => e.code, 'code', code));

  test('Ed25519 matches RFC 8032', () {
    // Test 1 and test 2 of section 7.1.
    final s1 = hex('9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60');
    expect(ed25519PublicKey(s1), hex('d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a'));
    expect(ed25519Sign(s1, []), hex('e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b'));
    final s2 = hex('4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb');
    final sig2 = ed25519Sign(s2, [0x72]);
    expect(sig2, hex('92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00'));
    expect(ed25519Verify(ed25519PublicKey(s2), [0x72], sig2), isTrue);
    expect(ed25519Verify(ed25519PublicKey(s2), [0x73], sig2), isFalse);
  });

  test('an https repo whose server redirects to plain http is refused', () async {
    final dir = await Directory.systemTemp.createTemp('repo-tls');
    addTearDown(() => dir.delete(recursive: true));
    if (!await makeCert(dir)) return markTestSkipped('needs openssl to make a certificate');
    final secure = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4, 0, SecurityContext()..useCertificateChain('${dir.path}/cert.pem')..usePrivateKey('${dir.path}/key.pem'));
    addTearDown(() => secure.close(force: true));
    secure.listen((r) async {
      await r.response.redirect(Uri.parse('$base${r.uri.path}'));
    });
    publish('a', {'one.site': ext('one.site', '1.0.0')});
    final tls = RepoClient(net: NetConfig(trustedCertificates: await File('${dir.path}/ca.pem').readAsBytes()));
    await expectLater(
        tls.fetch('https://127.0.0.1:${secure.port}/a/index.json'),
        throwsA(isA<RepoException>()
            .having((e) => e.code, 'code', RepoException.network)
            .having((e) => e.message, 'message', contains('insecure'))));
  });

  test('a signed repo: the index, its keys and a checked download', () async {
    publish('a', {'one.site': ext('one.site', '1.0.0'), 'two.site': ext('two.site', '2.1.0')}, signer: seed);
    final repo = await client.fetch('$base/a/');
    expect(repo.name, 'Repo a');
    expect(repo.url.toString(), '$base/a/index.json');
    expect(repo.signed, isTrue);
    expect(repo.keys, [pub(seed)]);
    expect(repo.extensions.map((e) => '${e.id} ${e.version}'), ['one.site 1.0.0', 'two.site 2.1.0']);
    expect(repo.extensions.first.url.toString(), '$base/a/files/one.site.js');
    final d = await client.download(repo.extensions.first);
    expect(d.manifest['id'], 'one.site');
    expect(d.code, ext('one.site', '1.0.0'));
    expect((await client.fetch('$base/a/index.json', pinned: [pub(seed)])).extensions, hasLength(2));
  });

  test('a repo says which key signed it, and an unsigned one names none', () async {
    publish('s', {'one.site': ext('one.site', '1.0.0')}, signer: seed);
    expect((await client.fetch('$base/s')).signer, pub(seed));
    publish('s', {'one.site': ext('one.site', '1.0.0')}, signer: seed, keys: [pub(otherSeed), pub(seed)]);
    expect((await client.fetch('$base/s')).signer, pub(seed));
    publish('u', {'one.site': ext('one.site', '1.0.0')});
    expect((await client.fetch('$base/u')).signer, isNull);
  });

  group('a signed index is kept', () {
    late Directory dir;
    late RepoClient keeping;
    final pinned = [pub(seed)];
    const index = '/k/index.json', sig = '/k/index.json.sig';
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('repo-kept');
      keeping = RepoClient(kept: dir);
      publish('k', {'one.site': ext('one.site', '1.0.0')}, signer: seed);
    });
    tearDown(() => dir.delete(recursive: true));
    Future<List<String>> versions([List<String>? by]) async => [for (final e in (await keeping.fetch('$base/k', pinned: by ?? pinned)).extensions) e.version];

    test('and downloaded again only once its signature changed', () async {
      expect(await versions(), ['1.0.0']);
      expect(hits, unorderedEquals([index, sig]));
      hits.clear();
      expect(await versions(), ['1.0.0']);
      expect(hits, [sig]);

      hits.clear();
      publish('k', {'one.site': ext('one.site', '1.0.1')}, signer: seed);
      expect(await versions(), ['1.0.1']);
      expect(hits, unorderedEquals([index, sig]));
    });

    test('but not used when the kept file was changed, nor for keys that did not sign it', () async {
      await versions();
      final f = dir.listSync().whereType<File>().single;
      f.writeAsStringSync(f.readAsStringSync().replaceFirst('1.0.0', '6.6.6'));
      hits.clear();
      expect(await versions(), ['1.0.0']);
      expect(hits, contains(index));

      hits.clear();
      await expectLater(versions([pub(otherSeed)]), fails('keyChanged'));
      expect(hits, contains(index));
      hits.clear();
      expect((await keeping.fetch('$base/k')).extensions, hasLength(1));
      expect(hits, contains(index), reason: 'a repo the user has not added yet has no keys to check a kept one by');
    });

    test('unless it is refused, or unsigned', () async {
      publish('k', {'one.site': ext('one.site', '1.0.0')}, signer: otherSeed);
      await expectLater(versions(), fails('keyChanged'));
      publish('k', {'one.site': ext('one.site', '1.0.0')});
      await keeping.fetch('$base/k');
      expect(dir.listSync(), isEmpty);
    });
  });

  test('pinned keys: a new key, a dropped signature or a changed index are refused', () async {
    publish('b', {'one.site': ext('one.site', '1.0.0')}, signer: seed);
    final pinned = (await client.fetch('$base/b')).keys;

    publish('b', {'one.site': ext('one.site', '1.0.1')}, signer: otherSeed);
    await expectLater(client.fetch('$base/b', pinned: pinned), fails('keyChanged'));
    publish('b', {'one.site': ext('one.site', '1.0.1')});
    await expectLater(client.fetch('$base/b', pinned: pinned), fails('unsigned'));

    publish('b', {'one.site': ext('one.site', '1.0.1')}, signer: seed);
    files['/b/index.json'] = utf8.encode(utf8.decode(files['/b/index.json']!).replaceFirst('Repo b', 'Repo B'));
    await expectLater(client.fetch('$base/b'), fails('badSignature'));
  });

  test('a key is replaced by an index the old key signs', () async {
    publish('c', {'one.site': ext('one.site', '1.0.0')}, signer: seed);
    final old = (await client.fetch('$base/c')).keys;
    publish('c', {'one.site': ext('one.site', '1.1.0')}, signer: seed, keys: [pub(seed), pub(otherSeed)]);
    final moved = await client.fetch('$base/c', pinned: old);
    expect(moved.keys, [pub(seed), pub(otherSeed)]);
    expect(moved.signer, pub(seed));
    publish('c', {'one.site': ext('one.site', '1.2.0')}, signer: otherSeed, keys: [pub(otherSeed)]);
    final now = await client.fetch('$base/c', pinned: moved.keys);
    expect(now.extensions.single.version, '1.2.0');
    expect(now.signer, pub(otherSeed));

    publish('c', {'one.site': ext('one.site', '1.3.0')}, signer: seed, keys: [pub(otherSeed)]);
    final last = await client.fetch('$base/c', pinned: old);
    expect(last.signer, pub(seed), reason: 'the old key signs the index that drops it');
    expect(last.keys, [pub(otherSeed)]);
  });

  test('downloads must match the index', () async {
    publish('d', {'one.site': ext('one.site', '1.0.0'), 'liar': ext('other.site', '1.0.0')}, signer: seed);
    final repo = await client.fetch('$base/d');
    files['/d/files/one.site.js'] = utf8.encode(ext('one.site', '6.6.6'));
    await expectLater(client.download(repo.extensions[0]), fails('hashMismatch'));
    await expectLater(client.download(repo.extensions[1]), fails('badExtension'));
  });

  test('unsigned repos work, and need no hashes', () async {
    publish('e', {'one.site': ext('one.site', '1.0.0')});
    final repo = await client.fetch('$base/e');
    expect(repo.signed, isFalse);
    expect(repo.keys, isEmpty);
    expect((await client.download(repo.extensions.single)).manifest['version'], '1.0.0');
    files['/e/index.json'] = utf8.encode(jsonEncode({'extensions': [{'id': 'x.y', 'version': '1.0.0', 'url': 'x.js'}]}));
    expect((await client.fetch('$base/e')).extensions.single.sha256, isNull);
    files['/e/index.json'] = utf8.encode(jsonEncode({'keys': [pub(seed)], 'extensions': []}));
    await expectLater(client.fetch('$base/e'), fails('badSignature'));
  });

  test('links: https, or http only to this device', () async {
    expect(() => RepoClient.indexUri('http://example.com/repo'), throwsA(isA<RepoException>()));
    expect(RepoClient.indexUri('https://example.com/repo').toString(), 'https://example.com/repo/index.json');
    expect(RepoClient.indexUri('https://example.com/x/repo.json').toString(), 'https://example.com/x/repo.json');
    expect(RepoClient.indexUri('http://localhost:8000/').toString(), 'http://localhost:8000/index.json');
    files['/f/index.json'] = utf8.encode(jsonEncode({'extensions': [{'id': 'x.y', 'version': '1.0.0', 'url': 'http://example.com/x.js'}]}));
    await expectLater(client.fetch('$base/f'), fails('badUrl'));
    await expectLater(client.fetch('$base/nothing/'), throwsA(isA<RepoException>()));
  });

  test('a repo in a folder', () async {
    final dir = await Directory.systemTemp.createTemp('repo');
    addTearDown(() => dir.delete(recursive: true));
    publish('g', {'one.site': ext('one.site', '1.0.0')}, signer: seed);
    for (final MapEntry(:key, :value) in files.entries) {
      File('${dir.path}${key.substring(2)}')
        ..createSync(recursive: true)
        ..writeAsBytesSync(value);
    }
    final repo = await client.fetch(dir.uri.toString(), pinned: [pub(seed)]);
    expect((await client.download(repo.extensions.single)).manifest['id'], 'one.site');
  });

  test('build says which extensions are for adults only', () async {
    final dir = await Directory.systemTemp.createTemp('repo');
    addTearDown(() => dir.delete(recursive: true));
    File('${dir.path}/adults.js').writeAsStringSync(
        "var extension = { manifest: { id: 'adults.site', name: 'Adults', version: '1.0.0', api: 1, adult: true }, hi() { return 1; } };");
    File('${dir.path}/any.js').writeAsStringSync(ext('any.site', '1.0.0'));
    expect(await tool.build(dir, null, 'Test'), 0);
    final repo = await client.fetch(dir.uri.toString());
    expect({for (final e in repo.extensions) e.id: e.entry['adult']}, {'adults.site': true, 'any.site': null});
  });

  test('build lists each extension\'s languages, so apps can offer them by language', () async {
    final dir = await Directory.systemTemp.createTemp('repo');
    addTearDown(() => dir.delete(recursive: true));
    File('${dir.path}/es.js').writeAsStringSync(
        "var extension = { manifest: { id: 'es.site', name: 'Es', version: '1.0.0', api: 1, languages: ['es'] }, hi() { return 1; } };");
    File('${dir.path}/any.js').writeAsStringSync(ext('any.site', '1.0.0'));
    expect(await tool.build(dir, null, 'Test'), 0);
    final index = jsonDecode(File('${dir.path}/index.json').readAsStringSync()) as Map;
    final byId = {for (final e in index['extensions'] as List) (e as Map)['id']: e};
    expect(byId['es.site']!['languages'], ['es']);
    expect((byId['any.site'] as Map).containsKey('languages'), isFalse);
    final repo = await client.fetch(dir.uri.toString());
    expect(repo.extensions.firstWhere((e) => e.id == 'es.site').entry['languages'], ['es']);
  });

  test('themes: build writes each site as a file for older apps, and lists the theme and configs', () async {
    final dir = await Directory.systemTemp.createTemp('repo');
    addTearDown(() => dir.delete(recursive: true));
    Directory('${dir.path}/themes').createSync();
    File('${dir.path}/themes/wp.js').writeAsStringSync('''
var theme = {
  manifest: { id: 'wp', name: 'WP', version: '1.2.0', fields: [{ key: 'path', type: 'text', label: 'Folder' }] },
  extension(c) {
    return { manifest: { id: c.id, name: c.name, version: c.version, icon: c.icon, hosts: [c.site.replace('https://', '')] },
      where() { return c.site + '/' + (c.path || 'manga'); } };
  },
};
''');
    File('${dir.path}/themes/wp.sites.json').writeAsStringSync(jsonEncode([
      {'file': 'alpha', 'id': 'com.alpha', 'name': 'Alpha', 'version': '1.2.3', 'site': 'https://alpha.com', 'languages': ['en'], 'icon': 'data:image/png;base64,AAAA'},
      {'id': 'com.beta', 'name': 'Beta', 'version': '1.2.0', 'site': 'https://beta.com', 'languages': ['es'], 'path': 'series'},
    ]));
    File('${dir.path}/plain.js').writeAsStringSync(ext('plain.site', '1.0.0'));
    expect(await tool.build(dir, seed, 'Test'), 0);
    expect(File('${dir.path}/alpha.js').existsSync(), isTrue);
    expect(File('${dir.path}/com.beta.js').existsSync(), isTrue);

    final repo = await client.fetch(dir.uri.toString(), pinned: [pub(seed)]);
    expect([for (final t in repo.themes) '${t.id} ${t.version}'], ['wp 1.2.0']);
    expect(repo.themes.single.fields.single['key'], 'path');
    final beta = repo.extensions.firstWhere((e) => e.id == 'com.beta');
    expect(beta.theme, 'wp');
    expect(beta.config, containsPair('path', 'series'));
    expect(beta.config!.containsKey('file'), isFalse);
    expect(repo.extensions.firstWhere((e) => e.id == 'plain.site').theme, isNull);
    final index = jsonDecode(File('${dir.path}/index.json').readAsStringSync()) as Map;
    final alphaEntry = (index['extensions'] as List).cast<Map>().firstWhere((e) => e['id'] == 'com.alpha');
    expect((alphaEntry['config'] as Map).containsKey('icon'), isFalse, reason: 'the entry has it once');
    expect(repo.extensions.firstWhere((e) => e.id == 'com.alpha').config!['icon'], 'data:image/png;base64,AAAA');
    expect(repo.extensions, hasLength(3), reason: 'the theme itself is not an extension');

    final t = await client.downloadTheme(repo.themes.single);
    final m = await Extension.readThemedManifest(t.code, beta.config!);
    expect(m['hosts'], ['beta.com']);
    final e = Extension(code: Extension.themedCode(t.code, beta.config!), manifest: m, cache: ExtensionCache());
    addTearDown(e.dispose);
    expect(await e.call('where'), 'https://beta.com/series');
    // The file for older apps is the same site.
    expect((await client.download(beta)).manifest['id'], 'com.beta');

    await expectLater(Extension.readThemedManifest(t.code, {...beta.config!, 'version': '9.9.9', 'id': 'x.y'}), completes,
        reason: 'the theme passes the config through');
    await expectLater(Extension.readThemeManifest('var theme = { manifest: { id: "x", name: "X", version: "1" } };'),
        throwsA(isA<ExtensionException>()));
  });

  test('versions and fingerprints', () {
    expect(compareVersions('1.2.10', '1.2.9'), 1);
    expect(compareVersions('1.0.0', '1.0.0'), 0);
    expect(compareVersions('1.0.0-beta', '1.0.0'), -1);
    expect(compareVersions('2.0', '1.9.9'), 1);
    // semver.org §11's example order
    const order = ['1.0.0-alpha', '1.0.0-alpha.1', '1.0.0-alpha.beta', '1.0.0-beta', '1.0.0-beta.2', '1.0.0-beta.11', '1.0.0-rc.1', '1.0.0'];
    for (var i = 1; i < order.length; i++) {
      expect(compareVersions(order[i - 1], order[i]), -1, reason: '${order[i - 1]} < ${order[i]}');
    }
    expect(compareVersions('1.0.0+20261207', '1.0.0'), 0);
    for (final v in ['1.2.3', '0.0.1', '1.2.3-beta.1', '1.2.3+build.5', '1.2.3-rc.1+exp']) {
      expect(isSemVer(v), isTrue, reason: v);
    }
    for (final v in ['1.2', '01.2.3', '1.2.3-', '1.2.3-01', 'v1.2.3', '1.2.3.4', '1.2.3 ']) {
      expect(isSemVer(v), isFalse, reason: v);
    }
    expect(keyFingerprint(pub(seed)), matches(RegExp(r'^([0-9a-f]{4} ){5}[0-9a-f]{4}$')));
  });
}
