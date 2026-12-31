import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:extension_engine/extension_engine.dart' show BrowserCheckPass;
import 'package:hon/core/app.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart';
import 'package:hon/extensions/web_pages.dart';
import 'package:hon/platform/web_views.dart';
import 'package:hon/ui/web_login.dart';
import 'package:material_ui/material_ui.dart';

const ch = MethodChannel('hon/web');

/// Linux and Windows' own web pages (linux/runner/web_pages.cc), with the native side faked.
/// The real one: integration_test/web_pages_test.dart.
void main() {
  final desktop = Platform.isLinux || Platform.isWindows;
  final calls = <MethodCall>[];
  var cookies = <Map<String, String>>[];
  Object? Function(MethodCall c)? answer;

  setUp(() {
    calls.clear();
    cookies = [];
    answer = null;
    DesktopWeb.forget();
  });

  Future<BuildContext> start(WidgetTester t, {Size size = const Size(1400, 860), String layout = 'desktop', String style = 'auto'}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() async {
      final d = await Directory.systemTemp.createTemp();
      addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
      app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
    });
    app.settings
      ..set('ui.layout', layout)
      ..set('ui.style', style)
      ..set('theme.motion', 'off');
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(ch, (c) async {
      calls.add(c);
      final a = answer?.call(c);
      if (a != null) return a;
      return switch (c.method) {
        'open' => 7,
        'cookies' => cookies,
        'userAgent' => 'WebKitGTK/1',
        _ => null,
      };
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(ch, null));
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    return t.element(find.byType(Scaffold).first);
  }

  Future<void> fromNative(WidgetTester t, String method, Object? args) =>
      t.binding.defaultBinaryMessenger.handlePlatformMessage(ch.name, ch.codec.encodeMethodCall(MethodCall(method, args)), (_) {});

  for (final (name, size, layout, style) in const [
    ('1400', Size(1400, 860), 'desktop', 'auto'),
    ('940', Size(940, 700), 'desktop', 'auto'),
    ('640', Size(640, 700), 'desktop', 'auto'),
    ('tablet, iOS style', Size(1024, 1366), 'touch', 'ios'),
    ('phone', Size(390, 844), 'touch', 'auto'),
  ]) {
  testWidgets('a browser check opens a window of its own and closes it once passed: $name', (t) async {
    final context = await start(t, size: size, layout: layout, style: style);
    BrowserCheckPass? got;
    var done = false;
    DeviceWebPages(() => context).showCheck(name: 'Comix', url: Uri.parse('https://comix.to/')).then((v) {
      got = v;
      done = true;
    });
    await t.pumpAndSettle();
    final open = calls.firstWhere((c) => c.method == 'open').arguments as Map;
    expect(open['url'], 'https://comix.to/');
    expect(open['title'], 'Browser check for Comix');
    expect(open['hidden'], false);
    expect(find.text('Browser check for Comix'), findsOneWidget);
    expect(find.text('The page is open in its own window'), findsOneWidget);

    await t.tap(find.text('Show the window'));
    await t.pump();
    expect(calls.map((c) => c.method), contains('present'));

    await t.pump(const Duration(seconds: 2));
    expect(done, isFalse, reason: 'no check cookie yet');
    cookies = [{'name': 'cf_clearance', 'value': 'ok', 'domain': '.comix.to', 'path': '/'}];
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    expect(done, isTrue);
    expect(got!.userAgent, 'WebKitGTK/1');
    expect(got!.cookies.single, containsPair('domain', 'comix.to'));
    expect(calls.where((c) => c.method == 'close').map((c) => (c.arguments as Map)['id']), [7], reason: 'the window goes with the page');
    expect(find.text('The page is open in its own window'), findsNothing);
    expect(t.takeException(), isNull);
  }, skip: !desktop);
  }

  testWidgets('a pass is kept to HTTPS, except from a site that has none, and a sign-in always', (t) async {
    final context = await start(t);
    cookies = [{'name': 'cf_clearance', 'value': 'ok', 'domain': 'example.test', 'path': '/'}];
    for (final scheme in ['https', 'http']) {
      final web = DeviceWebPages(() => context), url = Uri.parse('$scheme://example.test/');
      final pass = web.showCheck(name: 'Example', url: url);
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 2));
      await t.pumpAndSettle();
      expect((await pass)!.cookies.single['secure'], scheme == 'https');
      final signedIn = web.signIn(name: 'Example', start: url, hosts: ['example.test'], needed: ['cf_clearance']);
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 2));
      await t.pumpAndSettle();
      expect((await signedIn)!['example.test']!.single['secure'], isTrue);
    }
  }, skip: !desktop);

  testWidgets('closing the window cancels', (t) async {
    final context = await start(t);
    var done = false;
    Object? got = 1;
    DeviceWebPages(() => context).signIn(name: 'Example', start: Uri.parse('https://example.com/login'), hosts: ['example.com'], needed: ['sid'])
        .then((v) {
      got = v;
      done = true;
    });
    await t.pumpAndSettle();
    expect(find.text('Sign in to Example'), findsOneWidget);
    await fromNative(t, 'progress', {'id': 7, 'value': 40});
    await t.pump();
    expect(t.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, 0.4);
    await fromNative(t, 'closed', {'id': 7});
    await t.pumpAndSettle();
    expect(done, isTrue);
    expect(got, isNull);
    expect(calls.where((c) => c.method == 'close'), isEmpty, reason: 'it is already gone');
  }, skip: !desktop);

  testWidgets("the window says what it's for, and what went wrong: a blank page, a check not passed, a failure", (t) async {
    var blank = true;
    final context = await start(t);
    // What the page shows: nothing, or a challenge that doesn't pass.
    answer = (c) => c.method == 'eval' ? jsonEncode(blank ? 'blank' : 'check') : null;
    DeviceWebPages(() => context).showCheck(name: 'Comix', url: Uri.parse('https://comix.to/'));
    await t.pump();
    await t.pump();
    List<Map> notices() => [for (final c in calls) if (c.method == 'notice') c.arguments as Map];
    Map last() => notices().last;

    expect(last()['text'], 'comix.to checks that a browser is visiting before it answers Comix. Pass the check below: this window closes by itself once it has passed.');
    expect(last()['warning'], false);

    // Loaded or not: Cloudflare's page counts as loaded while its scripts stall.
    await fromNative(t, 'page', {'id': 7, 'value': {'url': 'https://comix.to/', 'finished': true}});
    await t.pump(const Duration(seconds: 8));
    expect(last()['warning'], false, reason: 'still within reason');
    await t.pump(const Duration(seconds: 2));
    expect(last()['text'], contains('comix.to has shown a blank page for 10 seconds. A VPN'));
    expect(last()['warning'], true);
    expect(find.textContaining('blank page'), findsOneWidget, reason: "on Hon's page too");

    await fromNative(t, 'reloaded', {'id': 7});
    await t.pump();
    expect(last()['warning'], false, reason: 'back to what to do');
    expect(find.textContaining('blank page'), findsNothing);

    // Something shows, but the check doesn't pass: say so after 20 s anyway.
    blank = false;
    await t.pump(const Duration(seconds: 18));
    expect(last()['warning'], false);
    await t.pump(const Duration(seconds: 2));
    expect(last()['text'], startsWith("Not passed yet. If there's nothing to click, a VPN"));
    expect(find.textContaining('Not passed yet'), findsOneWidget);

    await fromNative(t, 'error', {'id': 7, 'value': 'Error resolving “comix.to”'});
    await t.pump();
    expect(last()['text'], 'Error resolving “comix.to”. Reload to try again.');
    await t.tap(find.text('Reload'));
    await t.pump();
    expect(last()['warning'], false);
    expect(calls.last.method, 'reload');
    await t.pumpWidget(const SizedBox());
  }, skip: !desktop);

  testWidgets('a check the site never shows ends once a page without one has loaded', (t) async {
    var state = 'blank';
    final context = await start(t);
    answer = (c) => c.method == 'eval' ? jsonEncode(state) : null;
    BrowserCheckPass? got;
    var done = false;
    DeviceWebPages(() => context).showCheck(name: 'MangaDot', url: Uri.parse('https://mangadot.net/')).then((v) {
      got = v;
      done = true;
    });
    await t.pump();
    await t.pump();
    await fromNative(t, 'page', {'id': 7, 'value': {'url': 'https://mangadot.net/', 'finished': true}});
    await t.pump(const Duration(seconds: 6));
    expect(done, isFalse, reason: 'nothing shown yet');

    // The site let the browser through without a challenge, so no clearance cookie comes.
    state = 'page';
    cookies = [{'name': 'session', 'value': 's', 'domain': 'mangadot.net', 'path': '/'}];
    await t.pump(const Duration(seconds: 2));
    expect(done, isFalse, reason: 'one look could catch the challenge between two steps');
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    expect(done, isTrue);
    expect(got!.userAgent, 'WebKitGTK/1');
    expect(got!.cookies.single, containsPair('name', 'session'));
    await t.pumpWidget(const SizedBox());
  }, skip: !desktop);

  testWidgets('once a challenge has shown, only its cookie ends the check, whatever the page shows next', (t) async {
    var state = 'check';
    final context = await start(t);
    answer = (c) => c.method == 'eval' ? jsonEncode(state) : null;
    var done = false;
    DeviceWebPages(() => context).showCheck(name: 'MangaDot', url: Uri.parse('https://mangadot.net/')).then((_) => done = true);
    await t.pump();
    await t.pump();
    await fromNative(t, 'page', {'id': 7, 'value': {'url': 'https://mangadot.net/', 'finished': true}});
    await t.pump(const Duration(seconds: 2));
    // A captcha the probe doesn't recognise (translated, or redrawn by the challenge's scripts).
    state = 'page';
    await t.pump(const Duration(seconds: 12));
    expect(done, isFalse, reason: 'the user may be answering it');
    cookies = [{'name': 'cf_clearance', 'value': 'ok', 'domain': '.mangadot.net', 'path': '/'}];
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    expect(done, isTrue);
    await t.pumpWidget(const SizedBox());
  }, skip: !desktop);

  testWidgets("an extension's own check still waits for the cookie it named", (t) async {
    final context = await start(t);
    answer = (c) => c.method == 'eval' ? jsonEncode('page') : null;
    var done = false;
    DeviceWebPages(() => context).showCheck(name: 'Site', url: Uri.parse('https://site.test/'), cookies: ['pass']).then((_) => done = true);
    await t.pump();
    await t.pump();
    await fromNative(t, 'page', {'id': 7, 'value': {'url': 'https://site.test/', 'finished': true}});
    await t.pump(const Duration(seconds: 10));
    expect(done, isFalse);
    await t.pumpWidget(const SizedBox());
  }, skip: !desktop);

  testWidgets('sign-in pages explain themselves and never hurry the user', (t) async {
    final context = await start(t);
    answer = (c) => c.method == 'eval' ? 'false' : null;
    DeviceWebPages(() => context).signIn(name: 'Example', start: Uri.parse('https://example.com/login'), hosts: ['example.com'], needed: ['sid']);
    await t.pump();
    await t.pump(const Duration(minutes: 2));
    final notices = [for (final c in calls) if (c.method == 'notice') c.arguments as Map];
    expect(notices.single['text'], "Sign in to Example below. This window closes by itself once you're signed in; Hon keeps only the cookies for example.com.");
    await t.pumpWidget(const SizedBox());
  }, skip: !desktop);

  testWidgets("a hidden page gets the extension's cookies and is closed after", (t) async {
    await start(t);
    var evals = 0;
    answer = (c) => c.method == 'eval' && ++evals == 3 ? jsonEncode('{"kid":"k"}') : null;
    final got = await t.runAsync(() => BrowserChecks(DeviceWebPages(() => null)).run(
          (url: Uri.parse('https://comix.to/'), html: '<p>', expression: 'window.key', timeout: const Duration(seconds: 5)),
          cookie: 'cf_clearance=ok; theme=a=b',
        ));
    expect(got, '{"kid":"k"}');
    final open = calls.firstWhere((c) => c.method == 'open').arguments as Map;
    expect(open['hidden'], true);
    expect(open['html'], '<p>');
    expect(open['cookies'], [
      {'name': 'cf_clearance', 'value': 'ok', 'domain': 'comix.to', 'path': '/'},
      {'name': 'theme', 'value': 'a=b', 'domain': 'comix.to', 'path': '/'},
    ]);
    expect(calls.last.method, 'close');
  }, skip: !desktop);

  testWidgets('without the web engine, Hon says how to get it and offers pasting instead', (t) async {
    await start(t);
    app.useWeb(DeviceWebPages(() => null));
    answer = (c) => c.method == 'available' ? 'This needs WebKitGTK' : null;
    expect(webPagesMissing, isNull, reason: 'assumed until asked');
    await t.runAsync(DesktopWeb.look);
    expect(webPagesMissing, isNotNull);
    expect(DesktopWeb.missing, 'This needs WebKitGTK');
    expect(
        () => app.extensions.browserRun!((url: Uri.parse('https://comix.to/'), html: null, expression: '1', timeout: const Duration(seconds: 1)), cookie: '', owner: 'checked.site', plain: false),
        throwsA(isA<StateError>().having((e) => e.message, 'message', contains('This needs WebKitGTK'))));
  }, skip: !desktop);
}
