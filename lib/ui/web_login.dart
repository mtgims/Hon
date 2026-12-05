import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:extension_engine/extension_engine.dart' show BrowserCheckPass, BrowserRun;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import 'desktop.dart';
import 'widgets.dart';

bool? _available;

@visibleForTesting
set webLoginForTests(bool? v) => _available = v;

/// Replaces the web view in tests.
@visibleForTesting
Future<Map<String, List<Map<String, Object?>>>?> Function(Uri start)? fakeWebLogin;

/// Replaces the browser check page in tests.
@visibleForTesting
Future<BrowserCheckPass?> Function(Uri url, List<String> cookies)? fakeBrowserCheck;

/// Whether this device can show a sign-in page inside Hon. Linux and Windows
/// have no web view that can read cookies, so they paste them instead.
bool get webLoginAvailable => _available ?? (Platform.isAndroid || Platform.isIOS || Platform.isMacOS);

/// A web view cookie as a cookie jar entry for [host]. Web views don't say when
/// a cookie expires, so it is kept a year, as pasted ones are.
Map<String, Object?> jarCookie(WebViewCookie c, String host) {
  final domain = c.domain.replaceFirst(RegExp(r'^\.'), '').toLowerCase();
  return {
    'name': c.name,
    'value': c.value,
    'domain': domain.isEmpty || !(host == domain || host.endsWith('.$domain')) ? host : domain,
    'path': c.path.startsWith('/') ? c.path : '/',
    'secure': true,
    'maxAge': 365 * 86400,
  };
}

/// Opens [start] in a web view and returns the cookies it then holds for each
/// of [hosts], or null if the user backed out. Finishes on its own once every
/// cookie in [needed] is there. The web view's cookies and storage are wiped
/// before and after.
Future<Map<String, List<Map<String, Object?>>>?> webLogin(BuildContext context,
        {required String name, required Uri start, required List<String> hosts, required List<String> needed}) async {
  if (fakeWebLogin != null) return fakeWebLogin!(start);
  final got = await Navigator.of(context, rootNavigator: true)
      .push(MaterialPageRoute<_Got>(builder: (_) => _WebLoginPage(name: name, start: start, hosts: hosts, needed: needed)));
  return got?.cookies;
}

/// The cookies a browser check leaves (Cloudflare's, DDoS-Guard's).
const _checkCookies = ['cf_clearance', '__ddg2_', '__ddg1_'];

/// Opens [url] for the user to pass the site's browser check (Cloudflare's "Just a moment…",
/// or the site's own, done once one of [cookies] is set), and returns the cookies it left with
/// the web view's User-Agent; null if they backed out.
Future<BrowserCheckPass?> browserCheck(BuildContext context, {required String name, required Uri url, List<String> cookies = const []}) async {
  if (fakeBrowserCheck != null) return fakeBrowserCheck!(url, cookies);
  final needed = cookies.isEmpty ? _checkCookies : cookies;
  final got = await Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<_Got>(
      builder: (_) => _WebLoginPage(name: name, start: url, hosts: [url.host], needed: needed, check: true)));
  if (got == null || got.userAgent == null) return null;
  return (cookies: [for (final l in got.cookies.values) ...l], userAgent: got.userAgent!);
}

/// Replaces the hidden page in tests.
@visibleForTesting
Future<String?> Function(BrowserRun run)? fakeBrowserRun;

/// Runs `host.browser.run`: opens the page where the user doesn't see it and evaluates the
/// expression every quarter second until it gives a value, which comes back as JSON text.
Future<String?> browserRun(BrowserRun run) async {
  if (fakeBrowserRun != null) return fakeBrowserRun!(run);
  final js = '(function(){try{var v=(${run.expression});'
      'return v===undefined||v===null?null:JSON.stringify(v);}catch(e){return null;}})()';
  final page = Platform.isAndroid ? _AndroidHidden() : _AppleHidden();
  await page.open(run.url, run.html);
  try {
    final until = DateTime.now().add(run.timeout);
    while (DateTime.now().isBefore(until)) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      final v = await page.eval(js);
      if (v != null) return v;
    }
    return null;
  } finally {
    await page.close();
  }
}

abstract class _Hidden {
  Future<void> open(Uri url, String? html);

  /// What the wrapped expression returned: JSON text, or null.
  Future<String?> eval(String js);
  Future<void> close();
}

class _AndroidHidden implements _Hidden {
  static const _ch = MethodChannel('hon/hidden-web');
  int? _id;

  @override
  Future<void> open(Uri url, String? html) async => _id = await _ch.invokeMethod<int>('open', {'url': '$url', 'html': html});

  @override
  Future<String?> eval(String js) async {
    // Android hands back the value as JSON, so a string comes quoted.
    final raw = await _ch.invokeMethod<String>('eval', {'id': _id, 'js': js});
    if (raw == null) return null;
    try {
      final v = jsonDecode(raw);
      return v is String ? v : null;
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> close() async {
    if (_id != null) await _ch.invokeMethod('close', {'id': _id});
  }
}

class _AppleHidden implements _Hidden {
  final _web = PlatformWebViewController(const PlatformWebViewControllerCreationParams());

  @override
  Future<void> open(Uri url, String? html) async {
    await _web.setJavaScriptMode(JavaScriptMode.unrestricted);
    if (html != null) {
      await _web.loadHtmlString(html, baseUrl: '$url');
    } else {
      await _web.loadRequest(LoadRequestParams(uri: url));
    }
  }

  @override
  Future<String?> eval(String js) async {
    try {
      final v = await _web.runJavaScriptReturningResult(js);
      return v is String ? v : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> close() async {
    try {
      await _web.loadHtmlString('<html></html>');
    } catch (_) {}
  }
}

typedef _Got = ({Map<String, List<Map<String, Object?>>> cookies, String? userAgent});

/// What the sign-in page needs from a web view.
abstract class _Web {
  void Function(int percent)? onProgress;
  void Function(Uri? at, {required bool finished})? onPage;
  void Function(String error)? onError;

  factory _Web() => Platform.isAndroid ? _AndroidWeb() : _AppleWeb();

  /// Wipes cookies and storage, then opens [url] once [view] is on screen. The web view keeps
  /// its own User-Agent: Cloudflare loops forever when it doesn't match the engine underneath.
  Future<void> start(Uri url);
  Widget view(BuildContext context);
  Future<void> reload();
  Future<List<WebViewCookie>> cookies(Uri url);
  Future<String?> userAgent();

  /// Removes everything the page left: cookies, cache and storage.
  Future<void> wipe();
}

/// WebKit on iOS and macOS, through webview_flutter's own implementation.
class _AppleWeb implements _Web {
  @override
  void Function(int)? onProgress;
  @override
  void Function(Uri?, {required bool finished})? onPage;
  @override
  void Function(String)? onError;

  final web = PlatformWebViewController(const PlatformWebViewControllerCreationParams());
  final jar = PlatformWebViewCookieManager(const PlatformWebViewCookieManagerCreationParams());

  @override
  Future<void> start(Uri url) async {
    final nav = PlatformNavigationDelegate(const PlatformNavigationDelegateCreationParams());
    await nav.setOnProgress((v) => onProgress?.call(v));
    await nav.setOnPageStarted((u) => onPage?.call(Uri.tryParse(u), finished: false));
    await nav.setOnPageFinished((u) => onPage?.call(Uri.tryParse(u), finished: true));
    await nav.setOnWebResourceError((e) => (e.isForMainFrame ?? false) ? onError?.call(e.description) : null);
    await web.setJavaScriptMode(JavaScriptMode.unrestricted);
    await web.setPlatformNavigationDelegate(nav);
    await wipe();
    await web.loadRequest(LoadRequestParams(uri: url));
  }

  @override
  Widget view(BuildContext context) => PlatformWebViewWidget(PlatformWebViewWidgetCreationParams(controller: web)).build(context);

  @override
  Future<void> reload() => web.reload();

  @override
  Future<List<WebViewCookie>> cookies(Uri url) => jar.getCookies(url);

  @override
  Future<String?> userAgent() => web.getUserAgent();

  @override
  Future<void> wipe() async {
    try {
      await jar.clearCookies();
      await web.clearCache();
      await web.clearLocalStorage();
    } catch (_) {}
  }
}

/// Android's own WebView, shown by LoginWebView.kt. webview_flutter's Android side needs
/// androidx.webkit, which only Google's Maven serves; this needs nothing beyond Android.
class _AndroidWeb implements _Web {
  @override
  void Function(int)? onProgress;
  @override
  void Function(Uri?, {required bool finished})? onPage;
  @override
  void Function(String)? onError;

  static const _jar = MethodChannel('hon/login-cookies');
  MethodChannel? _view;
  Uri? _url;

  @override
  Future<void> start(Uri url) async {
    _url = url;
    await wipe();
  }

  @override
  Widget view(BuildContext context) => AndroidView(
        viewType: 'hon/login-web',
        creationParams: {'url': _url.toString()},
        creationParamsCodec: const StandardMessageCodec(),
        onPlatformViewCreated: (id) {
          _view = MethodChannel('hon/login-web/$id')
            ..setMethodCallHandler((call) async {
              final a = call.arguments;
              switch (call.method) {
                case 'progress':
                  onProgress?.call(a as int);
                case 'page':
                  final m = a as Map;
                  onPage?.call(Uri.tryParse('${m['url']}'), finished: m['finished'] == true);
                case 'error':
                  onError?.call('$a');
              }
            });
        },
      );

  @override
  Future<void> reload() async => _view?.invokeMethod('reload');

  @override
  Future<String?> userAgent() async => _view?.invokeMethod<String>('userAgent');

  @override
  Future<List<WebViewCookie>> cookies(Uri url) async {
    final raw = await _jar.invokeMethod<String>('get', url.toString()) ?? '';
    return [
      for (final part in raw.split(';'))
        if (part.trim().isNotEmpty)
          WebViewCookie(
            name: part.split('=').first.trim(),
            value: part.contains('=') ? part.substring(part.indexOf('=') + 1).trim() : '',
            domain: url.host,
          ),
    ];
  }

  @override
  Future<void> wipe() async {
    try {
      await _jar.invokeMethod('clear');
    } catch (_) {}
  }
}

class _WebLoginPage extends StatefulWidget {
  final String name;
  final Uri start;
  final List<String> hosts, needed;

  /// A browser check: done once any of [needed] is there, rather than all.
  final bool check;
  const _WebLoginPage({required this.name, required this.start, required this.hosts, required this.needed, this.check = false});
  @override
  State<_WebLoginPage> createState() => _WebLoginPageState();
}

class _WebLoginPageState extends State<_WebLoginPage> {
  final web = _Web();
  Timer? poll;
  String? error;
  Uri? at;
  int progress = 0;
  bool ready = false, done = false;

  @override
  void initState() {
    super.initState();
    web.onProgress = (v) {
      if (mounted) setState(() => progress = v);
    };
    web.onPage = (u, {required finished}) {
      if (mounted) setState(() => at = u);
      if (finished) _check();
    };
    web.onError = (e) {
      if (mounted) setState(() => error = e);
    };
    _start();
  }

  Future<void> _start() async {
    try {
      await web.start(widget.start);
    } catch (e) {
      error = '$e';
    }
    if (!mounted) return;
    setState(() => ready = true);
    poll = Timer.periodic(const Duration(seconds: 2), (_) => _check());
  }

  Future<Map<String, List<Map<String, Object?>>>> _collect() async => {
        for (final h in widget.hosts)
          h: [
            for (final c in await web.cookies(Uri.parse('https://$h/')))
              if (c.name.isNotEmpty) jarCookie(c, h),
          ],
      };

  Future<void> _check() async {
    if (done || !ready) return;
    try {
      final got = await _collect();
      final names = {for (final l in got.values) for (final c in l) c['name']};
      final there = widget.check ? widget.needed.any(names.contains) : widget.needed.every(names.contains);
      if (widget.needed.isNotEmpty && there) await _finish(got);
    } catch (_) {}
  }

  Future<void> _done() async {
    try {
      await _finish(await _collect());
    } catch (e) {
      if (mounted) toast(context, '$e');
    }
  }

  Future<void> _finish(Map<String, List<Map<String, Object?>>> got) async {
    if (done || !mounted) return;
    done = true;
    String? ua;
    try {
      ua = await web.userAgent();
    } catch (_) {}
    if (mounted) Navigator.of(context).pop<_Got>((cookies: got, userAgent: ua));
  }

  @override
  void dispose() {
    poll?.cancel();
    unawaited(web.wipe());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette(context);
    final host = at == null ? null : '${at!.scheme == 'https' ? '' : '${at!.scheme}://'}${at!.host}';
    return Pane(
      title: widget.check ? 'Browser check for ${widget.name}' : 'Sign in to ${widget.name}',
      subtitle: host,
      onBack: () => Navigator.of(context).maybePop(),
      actions: [
        BarAction(Icons.refresh, 'Reload', ready ? web.reload : null, iconOnly: true),
        BarAction(Icons.check, 'Done', ready ? _done : null),
      ],
      body: Column(children: [
        Material(
          color: p.s.surfaceContainerHigh,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(
                widget.check
                    ? '${widget.hosts.join(', ')} checks that a browser is visiting before it answers ${widget.name}. Pass the check here: '
                        'Hon keeps its cookie in your keyring and closes this page. Press Done if it does not.'
                    : 'Hon keeps only the cookies for ${widget.hosts.join(', ')}, in your keyring, and closes this page once you are signed in. '
                        'Press Done if it does not.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.muted)),
          ),
        ),
        if (ready && progress < 100) LinearProgressIndicator(value: progress / 100, minHeight: 2),
        if (error != null)
          Material(
            color: p.s.errorContainer,
            child: ListTile(
              dense: true,
              leading: const Icon(Icons.error_outline),
              title: Text(error!),
              trailing: TextButton(
                  onPressed: () {
                    setState(() => error = null);
                    web.reload();
                  },
                  child: const Text('Retry')),
            ),
          ),
        Expanded(child: ready ? web.view(context) : const Center(child: CircularProgressIndicator())),
      ]),
    );
  }
}
