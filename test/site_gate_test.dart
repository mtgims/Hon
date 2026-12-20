import 'dart:io';

import 'package:extension_engine/extension_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/image_cache.dart';
import 'package:hon/core/net.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/work.dart';

/// One source's limits, as an extension keeps them (Extension.slot, Extension.retryAfter).
class _OneSource implements SiteGate {
  final SiteLimits limits;
  _OneSource(List<RateLimit> l) : limits = SiteLimits(l);
  @override
  Future<void> slot(String source, Uri u, {bool later = false, bool Function()? wanted}) =>
      source == 'site' ? limits.slot(u, app: true, later: later, wanted: wanted) : Future.value();
  @override
  void retryAfter(String source, String host, Duration wait) {
    if (source == 'site') limits.retryAfter(host, wait);
  }
}

void main() {
  late HttpServer server;
  late String base;
  final hits = <String>[];
  var busyOnce = false;

  setUp(() async {
    hits.clear();
    busyOnce = false;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((r) async {
      hits.add(r.uri.path);
      switch (r.uri.path) {
        case '/from':
          r.response.statusCode = 302;
          r.response.headers.set('location', '/page.jpg');
        case '/busy.jpg' when !busyOnce:
          busyOnce = true;
          r.response.statusCode = 429;
          r.response.headers.set('retry-after', '1');
        default:
          r.response.headers.contentType = ContentType('image', 'jpeg');
          r.response.add([0xff, 0xd8, 0xff, 0xd9]);
      }
      await r.response.close();
    });
  });
  tearDown(() => server.close(force: true));

  test('a page image waits for its source\'s limit marked images, on every redirect hop', () async {
    final gate = _OneSource([RateLimit('127.0.0.1', 1, const Duration(milliseconds: 300), images: true)]);
    addTearDown(gate.limits.close);
    final net = Net()..gate = gate;
    final sw = Stopwatch()..start();
    final r = await net.get(Uri.parse('$base/from'), source: 'site');
    expect(r.status, 200);
    expect(hits, ['/from', '/page.jpg']);
    expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(299), reason: 'the hop to /page.jpg took a second slot');
    sw.reset();
    await net.get(Uri.parse('$base/page.jpg'));
    expect(sw.elapsedMilliseconds, lessThan(200), reason: 'a request without a source isn\'t held');
  });

  test('a 429 holds back the source\'s next requests there until its Retry-After', () async {
    final gate = _OneSource(const []);
    addTearDown(gate.limits.close);
    final net = Net()..gate = gate;
    final sw = Stopwatch()..start();
    expect((await net.get(Uri.parse('$base/busy.jpg'), source: 'site', maxRetries: 0)).status, 429);
    expect(sw.elapsedMilliseconds, lessThan(500), reason: 'the request that got it doesn\'t sleep; the gate holds the next ones');
    final r = await net.get(Uri.parse('$base/other.jpg'), source: 'site');
    expect(r.status, 200);
    expect(sw.elapsedMilliseconds, inInclusiveRange(900, 1600));
  });

  test('an image nobody wants any more while it waits for its slot is never asked for', () async {
    final gate = _OneSource([RateLimit('127.0.0.1', 1, const Duration(seconds: 5), images: true)]);
    addTearDown(gate.limits.close);
    final net = Net()..gate = gate;
    final dir = await Directory.systemTemp.createTemp('hon-gate');
    addTearDown(() => dir.delete(recursive: true));
    final images = ImageCacheDisk(dir, net, Settings());
    await images.get('first', (_) async => Uri.parse('$base/1.jpg'), source: 'site');
    final unseen = Stop();
    final second = images.get('second', (_) async => Uri.parse('$base/2.jpg'), source: 'site', stop: unseen);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    unseen.stop();
    final sw = Stopwatch()..start();
    await expectLater(second, throwsA(isA<Stopped>()));
    expect(sw.elapsedMilliseconds, lessThan(1000));
    expect(hits, ['/1.jpg']);
  });
}
