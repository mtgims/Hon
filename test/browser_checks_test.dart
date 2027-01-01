import 'dart:async';

import 'package:extension_engine/extension_engine.dart' show BrowserCheckPass;
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/extensions/web_pages.dart';

import 'fake_web_pages.dart';

/// Reports the test sends.
class ControlledReports extends Stream<PageSeen> {
  final to = StreamController<PageSeen>();
  @override
  StreamSubscription<PageSeen> listen(void Function(PageSeen)? onData, {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      to.stream.listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);
}

void main() {
  final url = Uri.parse('https://site.test/');
  const clearance = (name: 'cf_clearance', value: 'new', domain: '.site.test', path: '/');
  BrowserChecks checks(FakeWebPages pages) => BrowserChecks(pages, checkEvery: const Duration(milliseconds: 5), runEvery: const Duration(milliseconds: 5));
  FakeWebPages showing(FakeHiddenPage page) => FakeWebPages(next: ({required check, required cookie}) => page);

  group('a check out of sight', () {
    test('passes once the site sets a new check cookie, with the page cookies for the jar and its browser', () async {
      final page = FakeHiddenPage(state: 'check', after: [clearance, (name: 'theme', value: 'dark', domain: 'site.test', path: '')]);
      final pass = await checks(showing(page)).hidden(url, timeout: const Duration(seconds: 1));
      expect(pass!.userAgent, 'Browser/1');
      expect(pass.cookies, [
        {'name': 'cf_clearance', 'value': 'new', 'domain': 'site.test', 'path': '/', 'secure': true, 'maxAge': 31536000},
        {'name': 'theme', 'value': 'dark', 'domain': 'site.test', 'path': '/', 'secure': true, 'maxAge': 31536000},
      ]);
      expect(page.closed, isTrue);
    });

    test('a check cookie the app already had is no pass', () async {
      const old = (name: 'cf_clearance', value: 'old', domain: 'site.test', path: '/');
      final page = FakeHiddenPage(state: 'check', before: [old], after: [old]);
      var challenged = false;
      expect(await checks(showing(page)).hidden(url, timeout: const Duration(milliseconds: 100), sawChallenge: () => challenged = true), isNull);
      expect(challenged, isTrue);
      expect(page.closed, isTrue);
    });

    test('a check that asks for a person ends at once, with no second try', () async {
      final pages = FakeWebPages(next: ({required check, required cookie}) => FakeHiddenPage(state: 'person'));
      for (final cookies in [const <String>[], const ['pass']]) {
        final slow = BrowserChecks(pages, tries: const [Duration(seconds: 20), Duration(seconds: 20)], checkEvery: const Duration(milliseconds: 5));
        pages.pages.clear();
        final took = Stopwatch()..start();
        await expectLater(slow.pass('Site', url, cookies, show: false, openWhenNeeded: false),
            throwsA(isA<StateError>().having((e) => e.message, 'message', 'site.test wants a person to pass its browser check. Open it to answer it')));
        expect(took.elapsed, lessThan(const Duration(seconds: 5)));
        expect(pages.pages.single.closed, isTrue);
      }
    });

    group('a site that asked for a person', () {
      late FakeWebPages pages;
      late BrowserChecks all;
      late DateTime now;
      setUp(() {
        now = DateTime(2027);
        pages = FakeWebPages(
            next: ({required check, required cookie}) => FakeHiddenPage(state: 'person'),
            checked: (_, _) async => (cookies: <Map<String, Object?>>[], userAgent: 'Shown'));
        all = BrowserChecks(pages, checkEvery: const Duration(milliseconds: 5), now: () => now);
      });
      Future<BrowserCheckPass?> ask(String host, {bool show = false, bool open = false}) =>
          all.pass('Site', Uri.parse('https://$host/'), const [], show: show, openWhenNeeded: open);
      final wantsPerson = throwsA(isA<StateError>().having((e) => e.message, 'message', contains('wants a person')));

      test("isn't tried out of sight for 30 minutes; others are", () async {
        await expectLater(ask('a.test'), wantsPerson);
        now = now.add(const Duration(minutes: 29));
        await expectLater(ask('a.test'), wantsPerson);
        expect(pages.pages, hasLength(1));
        await expectLater(ask('b.test'), wantsPerson);
        expect(pages.pages, hasLength(2));
        now = now.add(const Duration(minutes: 2));
        await expectLater(ask('a.test'), wantsPerson);
        expect(pages.pages, hasLength(3));
      });

      test('opens at once where checks open when needed', () async {
        await expectLater(ask('a.test'), wantsPerson);
        expect((await ask('a.test', open: true))?.userAgent, 'Shown');
        expect(pages.pages, hasLength(1));
      });

      test('is tried again once they passed it', () async {
        await expectLater(ask('a.test'), wantsPerson);
        expect((await ask('a.test', show: true))?.userAgent, 'Shown');
        await expectLater(ask('a.test'), wantsPerson);
        expect(pages.pages, hasLength(2));
      });

      test('is asked once by calls made side by side', () async {
        await Future.wait([for (var i = 0; i < 3; i++) expectLater(ask('a.test'), wantsPerson)]);
        expect(pages.pages, hasLength(1));
      });
    });

    test("without a cookie asked for, a page that loads with no challenge is a pass; a blank one isn't", () async {
      expect(await checks(showing(FakeHiddenPage())).hidden(url, timeout: const Duration(seconds: 1)), isNotNull);
      expect(await checks(showing(FakeHiddenPage(state: 'blank'))).hidden(url, timeout: const Duration(milliseconds: 100)), isNull);
      expect(await checks(showing(FakeHiddenPage())).hidden(url, cookies: ['pass'], timeout: const Duration(milliseconds: 100)), isNull,
          reason: 'the cookie the extension named');
    });

    test("a check that ran out of time doesn't say a person is wanted", () async {
      final pages = FakeWebPages(next: ({required check, required cookie}) => FakeHiddenPage(state: 'check'));
      final short = BrowserChecks(pages, tries: const [Duration(milliseconds: 100)], checkEvery: const Duration(milliseconds: 5));
      await expectLater(short.pass('Site', url, const [], show: false, openWhenNeeded: false),
          throwsA(isA<StateError>().having((e) => e.message, 'message', "site.test's browser check didn't finish. Try again, or open it to pass it yourself")));
    });

    group('two at once', () {
      late FakeWebPages pages;
      late BrowserChecks all;
      List<String> opened() => [for (final p in pages.pages) p.opened!.host];
      Future<BrowserCheckPass?> ask(String host) =>
          all.pass(host, Uri.parse('https://$host/'), const [], show: false, openWhenNeeded: false);
      void passes(int page) => (pages.pages[page].reports as ControlledReports).to.add((value: 'check', cookies: const [clearance]));

      setUp(() {
        pages = FakeWebPages(next: ({required check, required cookie}) => FakeHiddenPage(reports: ControlledReports()));
        all = BrowserChecks(pages, tries: const [Duration(seconds: 1)]);
      });

      test('the others wait, the last asked for first, or one asked for again', () async {
        final asked = <Future<Object?>>[];
        for (final h in ['a.test', 'b.test', 'c.test', 'd.test', 'e.test']) {
          asked.add(ask(h));
          await pumpEventQueue();
        }
        expect(opened(), ['a.test', 'b.test']);
        all.hurry('c.test');
        for (var i = 0; i < 5; i++) {
          passes(i);
          await pumpEventQueue();
        }
        expect(opened(), ['a.test', 'b.test', 'c.test', 'e.test', 'd.test']);
        await Future.wait(asked);
      });

      test("waiting for a turn doesn't count toward a check's limit", () async {
        final first = [ask('a.test'), ask('b.test')];
        for (final f in first) {
          f.ignore();
        }
        await pumpEventQueue();
        final late = ask('c.test');
        await Future.wait([for (final f in first) f.then((_) {}, onError: (Object _) {})]);
        await Future<void>.delayed(const Duration(milliseconds: 500));
        expect(opened(), ['a.test', 'b.test', 'c.test']);
        passes(2);
        expect(await late, isNotNull);
      });
    });

    group('a page that stops answering ends the check at its limits', () {
      BrowserChecks quick(FakeWebPages pages) => BrowserChecks(pages,
          tries: const [Duration(milliseconds: 200), Duration(milliseconds: 100)],
          retryPause: Duration.zero,
          checkEvery: const Duration(milliseconds: 5),
          answerWithin: const Duration(milliseconds: 100));

      Future<void> endsSoon(Future<Object?> f) async {
        final at = DateTime.now();
        await f.then((_) {}, onError: (Object _) {});
        expect(DateTime.now().difference(at), lessThan(const Duration(seconds: 2)));
      }

      for (final call in ['eval', 'cookies', 'close']) {
        test('$call never answers', () async {
          final pages = FakeWebPages(next: ({required check, required cookie}) => FakeHiddenPage(state: 'check', silent: {call}));
          await endsSoon(quick(pages).pass('Site', url, const [], show: false, openWhenNeeded: false));
        });
      }

      test('open answers too late: no pass, and the page is closed once it opens', () async {
        final late = Completer<void>();
        final page = FakeHiddenPage(state: 'check', opening: late.future);
        await endsSoon(quick(showing(page)).hidden(url, timeout: const Duration(milliseconds: 200)));
        expect(page.closed, isFalse);
        late.complete();
        await pumpEventQueue();
        expect(page.closed, isTrue);
      });

      test('browser.run whose page never answers fails instead of waiting', () async {
        final pages = FakeWebPages(next: ({required check, required cookie}) => FakeHiddenPage(silent: {'eval'}));
        await endsSoon(quick(pages).run((url: url, html: null, expression: '1', timeout: const Duration(seconds: 30))));
        await expectLater(quick(pages).run((url: url, html: null, expression: '1', timeout: const Duration(seconds: 30))),
            throwsA(isA<TimeoutException>().having((e) => e.message, 'message', 'The web page stopped answering')));
      });
    });

    test('a device without web pages says so', () async {
      final pages = FakeWebPages(missing: 'This needs WebKitGTK');
      await expectLater(checks(pages).pass('Site', url, const [], show: false, openWhenNeeded: false),
          throwsA(isA<StateError>().having((e) => e.message, 'message', contains('This needs WebKitGTK'))));
      await expectLater(checks(pages).run((url: url, html: null, expression: '1', timeout: const Duration(seconds: 1))),
          throwsA(isA<StateError>().having((e) => e.message, 'message', "site.test needs a web page to run in: This needs WebKitGTK")));
    });
  });

  test('browser.run waits for a JSON answer, passing over what isn\'t JSON, and closes the page', () async {
    var n = 0;
    (bool, String)? asked;
    final page = FakeHiddenPage(answer: (_) => switch (++n) { 1 => null, 2 => '<html>', _ => '{"kid":"k"}' });
    final pages = FakeWebPages(next: ({required check, required cookie}) {
      asked = (check, cookie);
      return page;
    });
    final got = await checks(pages).run((url: url, html: '<p>', expression: 'window.key', timeout: const Duration(seconds: 1)), cookie: 'a=b');
    expect(got, '{"kid":"k"}');
    expect(n, 3);
    expect(asked, (false, 'a=b'), reason: 'a plain page, starting with the extension\'s cookies where pages keep their own');
    expect(page.opened, url);
    expect(page.closed, isTrue);
  });

  group('a page that says what changed', () {
    test('a check passes on the cookie it reports, and Hon never asks the page itself', () async {
      final reports = StreamController<PageSeen>();
      final page = FakeHiddenPage(reports: reports.stream);
      final passing = checks(showing(page)).hidden(url, timeout: const Duration(seconds: 5));
      await pumpEventQueue();
      expect(page.watched, [(hiddenCheckJs, url)]);
      reports.add((value: 'check', cookies: const []));
      reports.add((value: 'check', cookies: const [clearance]));
      final pass = await passing;
      expect(pass!.cookies.single['value'], 'new');
      expect(page.evals, 0);
      expect(page.closed, isTrue);
    });

    test('with no cookie asked for, a page passes once it stays a page; one a challenge comes up on does not', () async {
      final calm = StreamController<PageSeen>();
      final pages = checks(showing(FakeHiddenPage(reports: calm.stream)));
      final passing = pages.hidden(url, timeout: const Duration(seconds: 5));
      calm.add((value: 'page', cookies: const []));
      expect(await passing, isNotNull);

      final turning = StreamController<PageSeen>();
      final failing = checks(showing(FakeHiddenPage(reports: turning.stream))).hidden(url, timeout: const Duration(milliseconds: 400));
      turning.add((value: 'page', cookies: const []));
      turning.add((value: 'check', cookies: const []));
      expect(await failing, isNull);
    });

    test('browser.run returns the first JSON it reports', () async {
      final reports = StreamController<PageSeen>();
      final page = FakeHiddenPage(reports: reports.stream);
      final running = checks(showing(page)).run((url: url, html: null, expression: 'window.key', timeout: const Duration(seconds: 5)));
      await pumpEventQueue();
      expect(page.watched.single.$2, isNull, reason: 'no cookies wanted');
      reports.add((value: null, cookies: const []));
      reports.add((value: '{"kid":"k"}', cookies: const []));
      expect(await running, '{"kid":"k"}');
      expect(page.evals, 0);
    });

    test("one that never reports ends at the call's limit", () async {
      final started = DateTime.now();
      final page = FakeHiddenPage(reports: StreamController<PageSeen>().stream);
      expect(await checks(showing(page)).run((url: url, html: null, expression: '1', timeout: const Duration(seconds: 1))), isNull);
      expect(await checks(showing(FakeHiddenPage(reports: StreamController<PageSeen>().stream))).hidden(url, timeout: const Duration(seconds: 1)), isNull);
      expect(DateTime.now().difference(started), lessThan(const Duration(seconds: 4)));
      expect(page.closed, isTrue);
    });

    test('a page whose process ended fails the call', () async {
      final reports = StreamController<PageSeen>();
      final page = FakeHiddenPage(reports: reports.stream);
      final running = checks(showing(page)).run((url: url, html: null, expression: '1', timeout: const Duration(seconds: 5)));
      await pumpEventQueue();
      reports.addError(StateError('The hidden page stopped working'));
      await expectLater(running, throwsA(isA<StateError>().having((e) => e.message, 'message', 'The hidden page stopped working')));
      expect(page.closed, isTrue);
    });
  });

  test('an answer over the limit fails with its size instead of reaching the extension', () async {
    final page = FakeHiddenPage(answer: (_) => '"${'x' * (1 << 20)}"');
    final small = BrowserChecks(showing(page), runEvery: const Duration(milliseconds: 5), maxAnswer: 1 << 20);
    await expectLater(small.run((url: url, html: null, expression: 'big', timeout: const Duration(seconds: 1))),
        throwsA(isA<StateError>().having((e) => e.message, 'message', "site.test's page gave an answer over 1 MB")));
  });

  test('a page Hon asks is asked no more once the call is over', () async {
    final page = FakeHiddenPage(answer: (_) => null);
    expect(await checks(showing(page)).run((url: url, html: null, expression: '1', timeout: const Duration(milliseconds: 200))), isNull);
    final asked = page.evals;
    expect(asked, greaterThan(0));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(page.evals, asked);
  });

  test("a run's page opens under the owner it was given, a check's in the shared profile", () async {
    final pages = FakeWebPages(next: ({required check, required cookie}) => FakeHiddenPage(answer: (_) => '1'));
    await checks(pages).pass('Site', url, const [], show: false, openWhenNeeded: true);
    await checks(pages).run((url: url, html: null, expression: '1', timeout: const Duration(seconds: 1)), owner: 'site.two');
    expect(pages.owners, ['', 'site.two']);
  });

  test('a check only a person passes goes to them at once, without a page out of sight first', () async {
    final pages = FakeWebPages(checked: (_, _) async => (cookies: <Map<String, Object?>>[], userAgent: 'Shown'));
    await expectLater(checks(pages).pass('Site', url, const ['cards'], show: false, openWhenNeeded: false, person: true),
        throwsA(isA<StateError>().having((e) => e.message, 'message', contains('wants a person'))));
    expect((await checks(pages).pass('Site', url, const ['cards'], show: false, openWhenNeeded: true, person: true))?.userAgent, 'Shown');
    expect(pages.pages, isEmpty);
  });

  test('an extension that asks for plain pages gets them for checks, shown ones and runs', () async {
    final pages = FakeWebPages(
        next: ({required check, required cookie}) => FakeHiddenPage(answer: (_) => '1'), checked: (_, _) async => (cookies: <Map<String, Object?>>[], userAgent: 'Shown'));
    await checks(pages).pass('Site', url, const [], show: true, openWhenNeeded: false, plain: true);
    await checks(pages).run((url: url, html: null, expression: '1', timeout: const Duration(seconds: 1)), plain: true);
    await checks(pages).hidden(url, timeout: const Duration(milliseconds: 100), plain: true);
    expect(pages.plains, [true, true, true]);
  });
}
