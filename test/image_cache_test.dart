import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/image_cache.dart';
import 'package:hon/core/net.dart';
import 'package:hon/core/settings.dart';
import 'package:path/path.dart' as p;

void main() {
  late HttpServer server;
  late Directory dir;
  late ImageCacheDisk cache;
  var hits = 0;
  final pages = {'/ch1/01.webp': utf8.encode('page one'), '/ch1/13.webp': utf8.encode('page thirteen')};

  Uri at(String path) => Uri.parse('http://127.0.0.1:${server.port}$path');

  setUp(() async {
    hits = 0;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((r) {
      hits++;
      final body = pages[r.uri.path];
      r.response.statusCode = body == null ? 404 : 200;
      if (body != null) r.response.add(body);
      r.response.close();
    });
    dir = await Directory.systemTemp.createTemp('hon_images');
    cache = ImageCacheDisk(dir, Net(), Settings());
  });

  tearDown(() async {
    await server.close(force: true);
    await dir.delete(recursive: true);
  });

  test('a cached page that came from another address than the source now gives is fetched again', () async {
    // How the iPad's chapter came to show page 13 as page 1: those bytes were kept under page 1.
    await cache.get('chapter#0', (_) async => at('/ch1/13.webp'));
    final shown = await cache.get('chapter#0', (_) async => at('/ch1/01.webp'), check: () async => at('/ch1/01.webp'));
    expect(utf8.decode(shown), 'page one');
    final again = await cache.get('chapter#0', (_) async => at('/ch1/01.webp'), check: () async => at('/ch1/01.webp'));
    expect(utf8.decode(again), 'page one');
    expect(hits, 2, reason: 'fetched again once, then read from the cache');
  });

  test('a page whose address still matches is read from the cache, whatever server or signature it has', () async {
    await cache.get('chapter#0', (_) async => at('/ch1/01.webp?token=a'));
    final other = Uri.parse('https://cdn2.example/ch1/01.webp?token=b');
    final shown = await cache.get('chapter#0', (_) async => other, check: () async => other);
    expect(utf8.decode(shown), 'page one');
    expect(hits, 1);
  });

  test('when the address can\'t be found (offline), the cached page is used', () async {
    await cache.get('chapter#0', (_) async => at('/ch1/01.webp'));
    final shown = await cache.get('chapter#0', (_) async => throw const SocketException('offline'),
        check: () async => throw const SocketException('offline'));
    expect(utf8.decode(shown), 'page one');
  });

  test('without a check (sources asked page by page) the cache is used without asking for the address', () async {
    await cache.get('chapter#0', (_) async => at('/ch1/13.webp'));
    var asked = 0;
    final shown = await cache.get('chapter#0', (_) async {
      asked++;
      return at('/ch1/01.webp');
    });
    expect(utf8.decode(shown), 'page thirteen');
    expect(asked, 0);
  });

  test('a page cached before files said where they came from is fetched again once', () async {
    final old = File(p.join(dir.path, sha1.convert('chapter#0'.codeUnits).toString()));
    await old.writeAsBytes(pages['/ch1/13.webp']!);
    final shown = await cache.get('chapter#0', (_) async => at('/ch1/01.webp'), check: () async => at('/ch1/01.webp'));
    expect(utf8.decode(shown), 'page one');
    await cache.get('chapter#0', (_) async => at('/ch1/01.webp'), check: () async => at('/ch1/01.webp'));
    expect(hits, 1);
  });

  test('an old cached page is still used when it can\'t be fetched again', () async {
    final old = File(p.join(dir.path, sha1.convert('chapter#0'.codeUnits).toString()));
    await old.writeAsBytes(pages['/ch1/13.webp']!);
    final shown = await cache.get('chapter#0', (_) async => at('/gone.webp'), check: () async => at('/gone.webp'));
    expect(utf8.decode(shown), 'page thirteen');
  });
}
