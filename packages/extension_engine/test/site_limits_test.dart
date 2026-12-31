import 'dart:async';
import 'dart:io';

import 'package:extension_engine/extension_engine.dart';
import 'package:test/test.dart';

RateLimit limit(String host, int requests, double seconds, {bool images = false, bool? signedIn}) =>
    RateLimit(host, requests, Duration(milliseconds: (seconds * 1000).round()), images: images, signedIn: signedIn);

Uri at(String host, [String path = '/']) => Uri.parse('https://$host$path');

/// Limits on a clock that only moves when told, so how busy the machine is changes nothing.
class Stepped {
  Stepped(List<RateLimit> limits, {bool Function()? signedIn}) {
    l = SiteLimits(limits, signedIn: signedIn, now: () => _now);
    addTearDown(l.close);
  }
  late final SiteLimits l;
  var _now = DateTime(2026, 1, 1, 12);

  /// Whether [wait] is over by now.
  Future<bool> over(Future<void> wait) async {
    var over = false;
    unawaited(wait.then((_) => over = true));
    await Future<void>.delayed(Duration.zero);
    return over;
  }

  void pass(int ms) {
    _now = _now.add(Duration(milliseconds: ms));
    // Makes it look at its queue now.
    l.retryAfter('nobody.test', const Duration(milliseconds: 1));
  }
}

void main() {
  keepTimerWaiting();
  test('the app\'s requests count only against limits marked images', () async {
    final s = Stepped([limit('pages.test', 1, 0.3), limit('img.test', 1, 0.3, images: true)]);
    expect(await s.over(s.l.slot(at('pages.test'), app: true)), isTrue);
    expect(await s.over(s.l.slot(at('pages.test'), app: true)), isTrue);
    expect(await s.over(s.l.slot(at('img.test'), app: true)), isTrue);
    final second = s.l.slot(at('img.test'), app: true);
    s.pass(299);
    expect(await s.over(second), isFalse);
    s.pass(1);
    expect(await s.over(second), isTrue);
  });

  test('tells how long requests were held back by the limits, however many waited, and not by a Retry-After', () async {
    final s = Stepped([limit('a.test', 1, 0.2)]);
    await s.l.slot(at('a.test'));
    expect(s.l.held, Duration.zero);
    final both = Future.wait([s.l.slot(at('a.test')), s.l.slot(at('a.test'))]);
    s
      ..pass(200)
      ..pass(200);
    expect(await s.over(both), isTrue);
    expect(s.l.held, const Duration(milliseconds: 400));
    s.pass(250);
    s.l.retryAfter('a.test', const Duration(milliseconds: 300));
    final after = s.l.slot(at('a.test'));
    s.pass(300);
    expect(await s.over(after), isTrue);
    expect(s.l.held, const Duration(milliseconds: 400));
  });

  test('a wait of more than five minutes is refused at once, and to those already waiting; a shorter one is waited out', () async {
    var now = DateTime(2026, 1, 1, 12);
    final l = SiteLimits(const [], now: () => now);
    addTearDown(l.close);
    l.retryAfter('a.test', const Duration(minutes: 5));
    final waiting = l.slot(at('a.test'), app: true);
    expect(l.waitingUntil, DateTime(2026, 1, 1, 12, 5));
    final refused = throwsA(isA<SiteWait>().having((e) => (e.host, e.until), 'host and until', ('a.test', DateTime(2026, 1, 1, 13))));
    final told = expectLater(waiting, refused);
    l.retryAfter('a.test', const Duration(hours: 1));
    await told;
    await expectLater(l.slot(at('a.test')), refused);
    await l.slot(at('b.test'));
    now = DateTime(2026, 1, 1, 13);
    await l.slot(at('a.test'));
  });

  test('the extension\'s requests and the app\'s share one window', () async {
    final l = SiteLimits([limit('img.test', 1, 0.3, images: true)]);
    addTearDown(l.close);
    await l.slot(at('img.test'));
    final sw = Stopwatch()..start();
    await l.slot(at('img.test'), app: true);
    expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(299));
  });

  test('what is on screen goes before what can wait, first come first served within each', () async {
    final l = SiteLimits([limit('a.test', 1, 0.1, images: true)]);
    addTearDown(l.close);
    await l.slot(at('a.test'));
    final order = <String>[];
    await Future.wait([
      l.slot(at('a.test'), app: true, later: true).then((_) => order.add('later 1')),
      l.slot(at('a.test'), app: true, later: true).then((_) => order.add('later 2')),
      l.slot(at('a.test')).then((_) => order.add('now 1')),
      l.slot(at('a.test'), app: true).then((_) => order.add('now 2')),
    ]);
    expect(order, ['now 1', 'now 2', 'later 1', 'later 2']);
  });

  test('a wait nobody wants any more gives up without taking a slot', () async {
    final s = Stepped([limit('a.test', 1, 3600, images: true)]);
    await s.l.slot(at('a.test'));
    var wanted = true;
    final dropped = s.l.slot(at('a.test'), app: true, wanted: () => wanted), next = s.l.slot(at('a.test'), app: true);
    Timer(const Duration(milliseconds: 50), () => wanted = false);
    await expectLater(dropped, throwsA(isA<SlotDropped>()));
    expect(await s.over(next), isFalse);
    s.pass(3600000);
    expect(await s.over(next), isTrue, reason: 'the next one gets the slot it left');
  });

  test('a Retry-After holds back the extension\'s and the app\'s requests to that host, limited or not', () async {
    final s = Stepped(const []);
    s.l.retryAfter('busy.test', const Duration(milliseconds: 300));
    final app = s.l.slot(at('busy.test'), app: true), own = s.l.slot(at('busy.test'));
    expect(await s.over(s.l.slot(at('other.test'), app: true)), isTrue);
    s.pass(299);
    expect([await s.over(app), await s.over(own)], [false, false]);
    s.pass(1);
    expect([await s.over(app), await s.over(own)], [true, true]);
  });

  test('the sign-in at the moment of the request picks the window', () async {
    var signed = false;
    final s = Stepped([limit('a.test', 1, 0.6, signedIn: false), limit('a.test', 1, 0.1, signedIn: true)], signedIn: () => signed);
    await s.l.slot(at('a.test'));
    final out = s.l.slot(at('a.test'));
    s.pass(599);
    expect(await s.over(out), isFalse);
    s.pass(1);
    expect(await s.over(out), isTrue);
    signed = true;
    expect(await s.over(s.l.slot(at('a.test'))), isTrue);
    final signedIn = s.l.slot(at('a.test'));
    s.pass(99);
    expect(await s.over(signedIn), isFalse);
    s.pass(1);
    expect(await s.over(signedIn), isTrue);
  });

  test('a stopped worker\'s waits are given up', () async {
    final l = SiteLimits([limit('a.test', 1, 5)]);
    addTearDown(l.close);
    await l.slot(at('a.test'), owner: 'worker 1');
    final waiting = l.slot(at('a.test'), owner: 'worker 1');
    l.drop('worker 1');
    await expectLater(waiting, throwsA(isA<SlotDropped>()));
  });

  test('a replay waits for no limit, but still for a Retry-After', () async {
    final l = SiteLimits([limit('a.test', 1, 5)], enabled: false);
    addTearDown(l.close);
    await l.slot(at('a.test'));
    await l.slot(at('a.test')).timeout(const Duration(milliseconds: 200));
    l.retryAfter('a.test', const Duration(milliseconds: 200));
    final sw = Stopwatch()..start();
    await l.slot(at('a.test'));
    expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(199));
  });

  test('Retry-After is read in seconds or as a date, a day at most', () {
    final now = DateTime.utc(2026, 12, 16, 12);
    expect(retryAfter('120'), const Duration(seconds: 120));
    expect(retryAfter(' 0 '), const Duration(seconds: 1));
    expect(retryAfter('3600'), const Duration(hours: 1));
    expect(retryAfter('99999999'), const Duration(days: 1));
    expect(retryAfter('Wed, 16 Dec 2026 12:00:30 GMT', now: now), const Duration(seconds: 30));
    expect(retryAfter(null), isNull);
    expect(retryAfter('soon'), isNull);
  });

  test('a manifest\'s images flag must be true or false', () {
    expect(RateLimit.fromJson({'host': 'a.com', 'requests': 1, 'seconds': 1, 'images': true})!.images, isTrue);
    expect(RateLimit.fromJson({'host': 'a.com', 'requests': 1, 'seconds': 1})!.images, isFalse);
    expect(RateLimit.fromJson({'host': 'a.com', 'requests': 1, 'seconds': 1, 'images': 'yes'}), isNull);
  });

  test('a limit on a host the extension doesn\'t list is left out', () {
    final limits = Extension.rateLimitsOf({
      'hosts': ['site.test'],
      'fetchHosts': ['cdn.test'],
      'rateLimits': [
        {'host': 'api.site.test', 'requests': 1, 'seconds': 1},
        {'host': 'cdn.test', 'requests': 1, 'seconds': 1, 'images': true},
        {'host': 'com', 'requests': 1, 'seconds': 60, 'images': true},
        {'host': 'elsewhere.test', 'requests': 1, 'seconds': 60},
      ],
    });
    expect([for (final l in limits) l.host], ['api.site.test', 'cdn.test']);
  });

  test('every redirect hop waits for its own slot', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((r) async {
      if (r.uri.path == '/from') {
        r.response.statusCode = 302;
        r.response.headers.set('location', '/to');
      }
      await r.response.close();
    });
    final t = DartTransport();
    addTearDown(t.close);
    final asked = <String>[];
    final (_, res) = await sendFollowing(t, 'GET', Uri.parse('http://127.0.0.1:${server.port}/from'), (_) => {},
        timeout: const Duration(seconds: 5), before: (u) async => asked.add(u.path));
    await res.drain();
    expect(asked, ['/from', '/to']);
  });
}
