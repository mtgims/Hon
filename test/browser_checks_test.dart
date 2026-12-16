import 'package:flutter_test/flutter_test.dart';
import 'package:hon/extensions/web_pages.dart';

import 'fake_web_pages.dart';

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

    test("without a cookie asked for, a page that loads with no challenge is a pass; a blank one isn't", () async {
      expect(await checks(showing(FakeHiddenPage())).hidden(url, timeout: const Duration(seconds: 1)), isNotNull);
      expect(await checks(showing(FakeHiddenPage(state: 'blank'))).hidden(url, timeout: const Duration(milliseconds: 100)), isNull);
      expect(await checks(showing(FakeHiddenPage())).hidden(url, cookies: ['pass'], timeout: const Duration(milliseconds: 100)), isNull,
          reason: 'the cookie the extension named');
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
    final got = await checks(pages).run((url: url, html: '<p>', expression: 'window.key', timeout: const Duration(seconds: 1)), 'a=b');
    expect(got, '{"kid":"k"}');
    expect(n, 3);
    expect(asked, (false, 'a=b'), reason: 'a plain page, starting with the extension\'s cookies where pages keep their own');
    expect(page.opened, url);
    expect(page.closed, isTrue);
  });
}
