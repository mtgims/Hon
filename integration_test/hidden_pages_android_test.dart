// Android's hidden pages in their own process (WebService.kt, HiddenWeb.kt) in the real app:
//   tool/e2e.sh --android integration_test/hidden_pages_android_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/extensions/web_pages.dart';
import 'package:hon/platform/web_views.dart';
import 'package:hon/ui/web_login.dart';
import 'package:integration_test/integration_test.dart';

final _checks = BrowserChecks(DeviceWebPages(() => null));
final _site = Uri.parse('https://hon.test/reader/');

/// The pid of the pages' process, or null when it isn't running.
Future<String?> _webProcess() async {
  final r = await Process.run('/system/bin/pidof', ['io.reader.hon.e2e:web']);
  final pid = '${r.stdout}'.trim();
  return pid.isEmpty ? null : pid;
}

/// How many renderers WebView has on the device. An app can't see them: tool/e2e.sh runs what is
/// printed after "adb shell: ".
Future<int> _renderers() async {
  await Future<void>.delayed(const Duration(seconds: 2));
  final answers = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  debugPrint("adb shell: ps -A -o NAME | grep -c 'webview.*sandboxed' | nc 127.0.0.1 ${answers.port}");
  final shell = await answers.first.timeout(const Duration(seconds: 10));
  final count = await utf8.decodeStream(shell);
  shell.destroy();
  return int.parse(count.trim());
}

/// What [page] answers, once it has loaded.
Future<String?> _asked(HiddenPage page, String js) async {
  for (var i = 0; i < 50; i++) {
    if (await page.eval('document.readyState == "complete" && location.href == "$_site" ? JSON.stringify($js) : null') case final v?) return v;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  return null;
}

Future<String?> _run(String html, String expression, {Duration timeout = const Duration(seconds: 10), String cookie = '', String owner = ''}) =>
    _checks.run((url: _site, html: html, expression: expression, timeout: timeout), cookie: cookie, owner: owner);

bool _sameCookies(PageSeen a, PageSeen b) => '${a.cookies}' == '${b.cookies}';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a page runs given html as if it came from the site, in a process of its own', (t) async {
    final got = await _run('<script>setTimeout(() => window.key = {at: location.href, n: 6 * 7}, 300)</script>', 'window.key');
    expect(jsonDecode(got!), {'at': '$_site', 'n': 42});
    expect(await _webProcess(), isNotNull);
  });

  testWidgets("a page starts with the extension's cookies", (t) async {
    // Android refuses the last one's name on a cookie not marked secure.
    final got = await _run('<p>', 'document.cookie || null', cookie: 'theme=dark; pass=1; __Host-pass=1');
    expect(jsonDecode(got!), 'theme=dark; pass=1; __Host-pass=1');
  });

  testWidgets("the extension's cookies count for the whole site, not only the page's folder", (t) async {
    // A site of its own: where the WebView has no profiles, every page shares one cookie store.
    Future<String?> cookies(String path, {String given = ''}) => _checks.run(
        (url: Uri.parse('https://whole.test$path'), html: '<p>', expression: 'document.cookie || "none"', timeout: const Duration(seconds: 10)), cookie: given, owner: 'whole.site');
    expect(await cookies('/chapter/9/', given: 'cf_clearance=1'), '"cf_clearance=1"');
    expect(await cookies('/build/script.js'), '"cf_clearance=1"');
  });

  testWidgets('a plain page is the same browser without the marks of an app', (t) async {
    Future<String> agent({required bool plain}) async {
      final page = hiddenPage(plain: plain);
      await page.open(_site, '<p>');
      addTearDown(page.close);
      return (await page.userAgent())!;
    }
    final app = await agent(plain: false), plain = await agent(plain: true);
    expect(app, contains('; wv)'));
    expect(plain, app.replaceFirst('; wv)', ')').replaceFirst(' Version/4.0', ''));
  });

  testWidgets('a page says what changed, once per change: a check, then the cookie its script set', (t) async {
    final page = hiddenPage(check: true);
    await page.open(_site, '<title>Just a moment...</title><script>window._cf_chl_opt = {};'
        'setTimeout(() => { document.cookie = "cf_clearance=passed; path=/; secure"; delete window._cf_chl_opt; '
        'document.documentElement.innerHTML = "<head><title>Welcome</title></head><body><p>Welcome</p></body>"; }, 800)</script>');
    final seen = <PageSeen>[];
    final passed = Completer<void>();
    final sub = page.watch(pageStateJs, _site, const Duration(milliseconds: 100))!.listen((s) {
      seen.add(s);
      if (s.cookies.any((c) => c.name == 'cf_clearance') && !passed.isCompleted) passed.complete();
    });
    await passed.future.timeout(const Duration(seconds: 10));
    await Future<void>.delayed(const Duration(milliseconds: 600));
    await sub.cancel();
    await page.close();
    final states = [for (final s in seen) s.value];
    expect(states.indexOf('check'), lessThan(states.lastIndexOf('page')), reason: '$states');
    expect(states.last, 'page');
    expect(seen.last.cookies.map((c) => '${c.name}=${c.value}'), contains('cf_clearance=passed'));
    for (var i = 1; i < seen.length; i++) {
      expect(seen[i].value == seen[i - 1].value && _sameCookies(seen[i], seen[i - 1]), isFalse,
          reason: 'only changes are told, not every look: $states');
    }
  });

  testWidgets('a check right after one that passed starts without its pass, where the WebView has profiles', (t) async {
    if (await const MethodChannel('hon/hidden-web').invokeMethod<bool>('apart') != true) {
      markTestSkipped('This WebView has no profiles: every hidden page shares one cookie store');
      return;
    }
    Future<(String?, String)> look(String html) async {
      final page = hiddenPage(check: true);
      await page.open(_site, html);
      await Future<void>.delayed(const Duration(seconds: 2));
      final seen = (await page.eval('JSON.stringify(document.cookie)'), (await page.cookies(_site)).map((c) => '${c.name}=${c.value}').join('; '));
      await page.close();
      return seen;
    }

    expect(await look('<script>document.cookie = "pass=1; path=/; secure"</script>'), ('"pass=1"', 'pass=1'));
    expect(await look('<p>'), ('""', ''));
  });

  testWidgets('pages right after one another, and beside one that closes, all work', (t) async {
    for (final check in [true, false]) {
      for (var i = 0; i < 5; i++) {
        final page = hiddenPage(check: check, owner: 'site.one');
        await page.open(_site, '<p>');
        expect(await _asked(page, '1 + 1'), '2', reason: 'check: $check, page $i');
        await page.close();
      }
      final one = hiddenPage(check: check, owner: 'site.one'), two = hiddenPage(check: check, owner: 'site.one');
      await one.open(_site, '<p>');
      await two.open(_site, '<p>');
      expect(await _asked(two, 'window.kept = 3'), '3');
      await one.close();
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(await _asked(two, 'window.kept'), '3');
      await two.close();
    }
  });

  testWidgets("a closed check's renderer ends with it, where the WebView has profiles", (t) async {
    if (await const MethodChannel('hon/hidden-web').invokeMethod<bool>('apart') != true) {
      markTestSkipped('This WebView has no profiles: every hidden page shares one renderer');
      return;
    }
    // Two at once and open a while, as a search runs them: otherwise WebView uses theirs again.
    Future<void> checks() async {
      final two = [for (var i = 0; i < 2; i++) hiddenPage(check: true)];
      for (final page in two) {
        await page.open(_site, '<p>');
      }
      await Future<void>.delayed(const Duration(seconds: 2));
      for (final page in two) {
        await page.close();
      }
    }

    // Without what the tests before this one left.
    if (await _webProcess() case final pid?) await Process.run('/system/bin/kill', ['-9', pid]);
    final before = await _renderers();
    for (var i = 0; i < 4; i++) {
      await checks();
    }
    // WebView may hold one ready, and one may still be ending.
    expect(await _renderers(), lessThanOrEqualTo(before + 2), reason: '$before before eight checks');
  });

  testWidgets('html and answers bigger than one message between processes go across whole', (t) async {
    final filler = 'x' * (3 << 20);
    final got = await _run('<div id="big">$filler</div><script>window.done = true</script>',
        'window.done && {length: document.getElementById("big").textContent.length, back: "y".repeat(3 << 20)}');
    final answer = jsonDecode(got!) as Map;
    expect(answer['length'], 3 << 20);
    expect((answer['back'] as String).length, 3 << 20);
  });

  testWidgets('when the pages\' process ends, what waits on it fails at once, and the next page starts it again', (t) async {
    final waiting = _run('<p>', 'window.never', timeout: const Duration(seconds: 40));
    String? pid;
    for (var i = 0; i < 50 && pid == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      pid = await _webProcess();
    }
    expect(pid, isNotNull);
    final started = DateTime.now();
    await Process.run('/system/bin/kill', ['-9', pid!]);
    await expectLater(waiting, throwsA(isA<StateError>().having((e) => e.message, 'message', 'The hidden page stopped working')));
    expect(DateTime.now().difference(started), lessThan(const Duration(seconds: 5)));

    expect(jsonDecode((await _run('<p>', '1 + 1'))!), 2);
    final again = await _webProcess();
    expect(again, isNot(pid));
  });

  testWidgets('the process ends a little after the last page closes', (t) async {
    expect(jsonDecode((await _run('<p>', '"done"'))!), 'done');
    expect(await _webProcess(), isNotNull);
    await Future<void>.delayed(const Duration(seconds: 20));
    expect(await _webProcess(), isNull);
  });

  testWidgets("one extension's pages never see another's cookies, where the WebView has profiles", (t) async {
    final apart = await const MethodChannel('hon/hidden-web').invokeMethod<bool>('apart');
    Future<String> sees(String owner, [String cookie = '']) async =>
        jsonDecode((await _run('<p>', '"[" + document.cookie + "]"', cookie: cookie, owner: owner))!) as String;
    expect(await sees('site.one', 'session=one'), '[session=one]');
    if (apart != true) {
      markTestSkipped('This WebView has no profiles: every hidden page shares one cookie store');
      return;
    }
    expect(await sees('site.two'), '[]', reason: 'another extension, the same site, at once');
    expect(await sees('site.one'), '[session=one]', reason: "the extension's own pages share theirs");
  });
}
