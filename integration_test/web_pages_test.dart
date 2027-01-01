// The desktop web pages (linux/runner/web_pages.cc, Windows' WebView2) in the real app:
//   flutter test integration_test/web_pages_test.dart -d linux (or -d windows)
// On Linux without a desktop: xvfb-run -a, with GDK_BACKEND=x11.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/extensions/web_pages.dart';
import 'package:hon/ui/web_login.dart';
import 'package:integration_test/integration_test.dart';

const ch = MethodChannel('hon/web');

final _checks = BrowserChecks(DeviceWebPages(() => null));

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  late HttpServer server;
  late Uri base;
  var images = 0;
  final events = <(String, Map)>[];

  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = Uri.parse('http://127.0.0.1:${server.port}/');
    server.listen((r) async {
      final res = r.response;
      switch (r.uri.path) {
        case '/':
          res.headers.contentType = ContentType.html;
          res.cookies.add(Cookie('session', 'abc')..httpOnly = true);
          res.write('<img src="/img.png"><script>setTimeout(() => window.answer = {host: location.host}, 300)</script>');
        // A "Just a moment…" page whose script passes by itself, one that waits for a person,
        // and a site that lets a browser straight through.
        case '/check':
          res.headers.contentType = ContentType.html;
          if (r.cookies.any((c) => c.name == 'cf_clearance')) {
            res.write('<p>Welcome</p>');
          } else {
            res.write('<title>Just a moment...</title><script>window._cf_chl_opt = {};'
                'setTimeout(() => { document.cookie = "cf_clearance=passed; path=/"; location.reload(); }, 800)</script>');
          }
        case '/stuck':
          res.headers.contentType = ContentType.html;
          res.write('<title>Just a moment...</title><div class="cf-turnstile"></div>');
        case '/asks':
          res.headers.contentType = ContentType.html;
          res.write('<title>Just a moment...</title><img src="/img.png"><div class="cf-turnstile"></div><script>'
              'setTimeout(() => postMessage({source: "cloudflare-challenge", event: "init"}, "*"), 1000);'
              'setTimeout(() => postMessage({source: "cloudflare-challenge", event: "interactiveBegin"}, "*"), 2000)</script>');
        case '/open':
          res.headers.contentType = ContentType.html;
          res.write('<p>Nothing to check here</p>');
        case '/img.png':
          images++;
          res.headers.contentType = ContentType('image', 'png');
        default:
          res.statusCode = 404;
      }
      await res.close();
    });
  });
  tearDownAll(() => server.close(force: true));

  testWidgets('the engine is there', (t) async {
    expect(await ch.invokeMethod<String>('available'), isNull);
  });

  testWidgets('a hidden page runs given html as if it came from the site', (t) async {
    final got = await _checks.run((
      url: Uri.parse('https://hon.test/reader/'),
      html: '<script>window.key = {at: location.href, n: 6 * 7}</script>',
      expression: 'window.key',
      timeout: const Duration(seconds: 10),
    ));
    expect(jsonDecode(got!), {'at': 'https://hon.test/reader/', 'n': 42});
  });

  testWidgets("a page's scripts clean up as on a computer with 1 GB", (t) async {
    final id = await ch.invokeMethod<int>('open', {'url': '$base', 'hidden': true});
    addTearDown(() => ch.invokeMethod<void>('close', {'id': id}));
    // Answered by the page's own process, which is there by then.
    await ch.invokeMethod<String>('eval', {'id': id, 'js': '1'});
    final given = [
      for (final d in Directory('/proc').listSync())
        if (File('${d.path}/comm') case final f when f.existsSync() && f.readAsStringSync().startsWith('WebKitWebProc'))
          File('${d.path}/environ').readAsStringSync().split('\x00').where((v) => v.startsWith('JSC_forceRAMSize=')).firstOrNull,
    ];
    expect(given, contains('JSC_forceRAMSize=1073741824'));
  }, skip: !Platform.isLinux);

  testWidgets('a hidden page loads the site, skips its images, and gives up in time', (t) async {
    images = 0;
    final got = await _checks.run((url: base, html: null, expression: 'window.answer', timeout: const Duration(seconds: 10)));
    expect(jsonDecode(got!), {'host': '127.0.0.1:${server.port}'});
    expect(images, 0);
    final started = DateTime.now();
    final none = await _checks.run((url: base, html: null, expression: 'window.nothing', timeout: const Duration(seconds: 2)));
    expect(none, isNull);
    expect(DateTime.now().difference(started), lessThan(const Duration(seconds: 5)));
  });

  testWidgets('a browser check passes out of sight, or gives up on one that wants a person', (t) async {
    final pass = await _checks.hidden(base.resolve('/check'), timeout: const Duration(seconds: 15));
    expect(pass, isNotNull);
    expect(pass!.cookies.map((c) => '${c['name']}=${c['value']}'), contains('cf_clearance=passed'));
    expect(pass.userAgent, contains('AppleWebKit'));

    final through = await _checks.hidden(base.resolve('/open'), timeout: const Duration(seconds: 10));
    expect(through, isNotNull, reason: 'the site let the browser straight through');

    final started = DateTime.now();
    expect(await _checks.hidden(base.resolve('/stuck'), timeout: const Duration(seconds: 3)), isNull);
    expect(DateTime.now().difference(started), lessThan(const Duration(seconds: 6)));

    images = 0;
    final asked = DateTime.now();
    expect(await _checks.hidden(base.resolve('/asks'), timeout: const Duration(seconds: 25)), isNull);
    expect(DateTime.now().difference(asked), lessThan(const Duration(seconds: 12)), reason: 'it said it wants a person');
    if (Platform.isLinux) expect(images, 1, reason: 'checks wait for a page whose images load');
  });

  testWidgets('a window: its progress, its cookies (HttpOnly too), its User-Agent, and closing it', (t) async {
    // In place of web_login.dart's own handler.
    ch.setMethodCallHandler((c) async => events.add((c.method, c.arguments as Map)));
    images = 0;
    final id = (await ch.invokeMethod<int>('open', {'url': '$base', 'title': 'Sign in to Test'}))!;
    final until = DateTime.now().add(const Duration(seconds: 10));
    while (!events.any((e) => e.$1 == 'page' && (e.$2['value'] as Map)['finished'] == true) && DateTime.now().isBefore(until)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(events.where((e) => e.$1 == 'page').map((e) => (e.$2['value'] as Map)['url']), contains('$base'));
    expect(images, 1, reason: 'a window shows images');
    final cookies = (await ch.invokeMethod<List<Object?>>('cookies', {'id': id, 'url': '$base'}))!.cast<Map>();
    expect(cookies.map((c) => '${c['name']}=${c['value']}'), ['session=abc']);
    expect(await ch.invokeMethod<String>('userAgent', {'id': id}), contains('AppleWebKit'));
    await ch.invokeMethod('notice', {'id': id, 'text': "127.0.0.1 hasn't answered"});
    await ch.invokeMethod('notice', {'id': id, 'text': null});
    await ch.invokeMethod('close', {'id': id});
    await expectLater(ch.invokeMethod('eval', {'id': id, 'js': '1'}), throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'closed')));
  });

  testWidgets("a hidden page starts with the extension's cookies for the site", (t) async {
    final got = await _checks.run(
      (url: Uri.parse('https://hon.test/'), html: '<p>', expression: 'document.cookie || null', timeout: const Duration(seconds: 5)),
      cookie: 'theme=dark; pass=1',
    );
    // Secure cookies only reach https pages, which this one claims to be.
    expect(jsonDecode(got!), 'theme=dark; pass=1');
  });

  testWidgets('a page that shows nothing, a check, and a page are told apart', (t) async {
    Future<String?> state(String html) async {
      final id = (await ch.invokeMethod<int>('open', {'url': 'https://hon.test/', 'html': html, 'hidden': true}))!;
      await Future<void>.delayed(const Duration(milliseconds: 800));
      final v = await ch.invokeMethod<String>('eval', {'id': id, 'js': pageStateJs});
      await ch.invokeMethod('close', {'id': id});
      return v == null ? null : jsonDecode(v) as String;
    }

    expect(await state('<body><script>/* a check whose scripts never came */</script><div style="display:none">x</div>'), 'blank');
    expect(await state('<body><h1>Performing security verification</h1>'), 'check');
    expect(await state('<body><h1>Latest chapters</h1>'), 'page');
    expect(await state('<body><iframe style="width:300px;height:65px"></iframe>'), 'page');
    expect(await state('<head><title>Just a moment...</title></head><body><div id="challenge-running">Verifying</div>'), 'check');
    expect(await state('<head><title>Attention Required! | Cloudflare</title></head><body><div id="cf-error-details">You have been blocked</div>'), 'page');
    expect(await state('<body><pre>{"manga_list":[{"id":8997}]}</pre>'), 'page');
    // A challenge whose page was redrawn in another language still has Cloudflare's options.
    expect(await state('<head><title>Un momento…</title><script>window._cf_chl_opt={cType:"managed"}</script></head><body><h1>Verificando</h1>'), 'check');
  });

  testWidgets('each page has its own profile', (t) async {
    final a = (await ch.invokeMethod<int>('open', {'url': '$base', 'hidden': true}))!;
    await Future<void>.delayed(const Duration(seconds: 1));
    final b = (await ch.invokeMethod<int>('open', {'url': 'https://hon.test/', 'html': '<p>', 'hidden': true}))!;
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(await ch.invokeMethod<List<Object?>>('cookies', {'id': a, 'url': '$base'}), hasLength(1));
    expect(await ch.invokeMethod<List<Object?>>('cookies', {'id': b, 'url': '$base'}), isEmpty);
    await ch.invokeMethod('close', {'id': a});
    await ch.invokeMethod('close', {'id': b});
  });

  // WebKitGTK kept 100+ MB mapped in Hon until it quit. It lives in a helper process now.
  testWidgets('Linux: WebKitGTK stays out of Hon, its process goes when idle and comes back', (t) async {
    bool webkitInHon() => File('/proc/self/maps').readAsStringSync().contains('libwebkit');
    List<int> helpers() => [
          for (final d in Directory('/proc').listSync())
            if (int.tryParse(d.uri.pathSegments.where((s) => s.isNotEmpty).last) case final pid?)
              if (_helperOf(pid)) pid,
        ];
    final a = (await ch.invokeMethod<int>('open', {'url': '$base', 'hidden': true}))!;
    expect(helpers(), hasLength(1));
    expect(webkitInHon(), isFalse);
    await ch.invokeMethod('close', {'id': a});
    // Calls about a page the helper no longer has don't start a new one.
    await expectLater(ch.invokeMethod('eval', {'id': a, 'js': '1'}), throwsA(isA<PlatformException>()));
    final deadline = DateTime.now().add(const Duration(seconds: 40));
    while (helpers().isNotEmpty && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    expect(helpers(), isEmpty);
    final got = await _checks.run((url: base, html: null, expression: 'window.answer', timeout: const Duration(seconds: 10)));
    expect(jsonDecode(got!), {'host': '127.0.0.1:${server.port}'});
    expect(webkitInHon(), isFalse);
  }, skip: !Platform.isLinux, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('Linux: when the web page process dies, its pages close and the next one works', (t) async {
    events.clear();
    ch.setMethodCallHandler((c) async => events.add((c.method, c.arguments as Map)));
    final a = (await ch.invokeMethod<int>('open', {'url': '$base', 'hidden': true}))!;
    final helper = [
      for (final d in Directory('/proc').listSync())
        if (int.tryParse(d.path.split('/').last) case final p? when _helperOf(p)) p,
    ].single;
    Process.killPid(helper, ProcessSignal.sigkill);
    final until = DateTime.now().add(const Duration(seconds: 5));
    while (!events.any((e) => e.$1 == 'closed' && e.$2['id'] == a) && DateTime.now().isBefore(until)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(events.where((e) => e.$1 == 'closed').map((e) => e.$2['id']), [a]);
    await expectLater(ch.invokeMethod('eval', {'id': a, 'js': '1'}), throwsA(isA<PlatformException>()));
    final got = await _checks.run((url: base, html: null, expression: 'window.answer', timeout: const Duration(seconds: 10)));
    expect(jsonDecode(got!), {'host': '127.0.0.1:${server.port}'});
  }, skip: !Platform.isLinux);
}

bool _helperOf(int child) {
  try {
    final args = File('/proc/$child/cmdline').readAsStringSync().split('\x00');
    final parent = RegExp(r'PPid:\s+(\d+)').firstMatch(File('/proc/$child/status').readAsStringSync())?.group(1);
    return args.contains('--hon-web-helper') && parent == '$pid';
  } on FileSystemException {
    return false;
  }
}
