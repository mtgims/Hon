import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:extension_engine/extension_engine.dart' show BrowserCheckPass, BrowserRun;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../core/l10n.dart';
import 'desktop.dart';
import 'widgets.dart';

bool? _available;

@visibleForTesting
set webLoginForTests(bool? v) => _available = v;

@visibleForTesting
Future<Map<String, List<Map<String, Object?>>>?> Function(Uri start)? fakeWebLogin;

@visibleForTesting
Future<BrowserCheckPass?> Function(Uri url, List<String> cookies)? fakeBrowserCheck;

@visibleForTesting
Future<BrowserCheckPass?> Function(Uri url, List<String> cookies, void Function() sawChallenge)? fakeHiddenCheck;

/// Linux and Windows open sign-in pages in a window of their own; without their web engine
/// the user pastes cookies instead.
bool get webLoginAvailable =>
    _available ?? (Platform.isAndroid || Platform.isIOS || Platform.isMacOS || (_desktop && _desktopMissing == null));

bool get _desktop => Platform.isLinux || Platform.isWindows;
String? _desktopMissing;
bool _desktopChecked = false;

@visibleForTesting
void forgetDesktopWebCheck() {
  _desktopChecked = false;
  _desktopMissing = null;
}

/// WebView2's own files on Windows (in Hon's cache). Pages leave nothing behind.
String? desktopWebDir;

String? get desktopWebMissing => _desktopMissing;

/// Looks for WebKitGTK or WebView2 off the main thread. Until it answers, assume it's there.
Future<void> checkDesktopWeb() async {
  if (!_desktop || _available != null || _desktopChecked) return;
  _desktopChecked = true;
  try {
    _desktopMissing = await _Desktop.ch.invokeMethod<String>('available');
  } on MissingPluginException {
    _desktopMissing = tr('This build of Hon has no web pages');
  }
}

/// Web views don't say when a cookie expires, so keep it a year like pasted ones.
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

/// Opens [start] and returns the cookies then held for each of [hosts], or null if the user
/// backed out. Finishes by itself once every cookie in [needed] is set. Cookies and storage
/// are wiped before and after.
Future<Map<String, List<Map<String, Object?>>>?> webLogin(BuildContext context,
        {required String name, required Uri start, required List<String> hosts, required List<String> needed}) async {
  if (fakeWebLogin != null) return fakeWebLogin!(start);
  final got = await Navigator.of(context, rootNavigator: true)
      .push(MaterialPageRoute<_Got>(builder: (_) => _WebLoginPage(name: name, start: start, hosts: hosts, needed: needed)));
  return got?.cookies;
}

/// Cloudflare's and DDoS-Guard's.
const _checkCookies = ['cf_clearance', '__ddg2_', '__ddg1_'];

/// Opens [url] for the user to pass the site's browser check, done once one of [cookies] is
/// set. Returns the cookies with the web view's User-Agent, or null if they backed out.
Future<BrowserCheckPass?> browserCheck(BuildContext context, {required String name, required Uri url, List<String> cookies = const []}) async {
  if (fakeBrowserCheck != null) return fakeBrowserCheck!(url, cookies);
  final needed = cookies.isEmpty ? _checkCookies : cookies;
  final got = await Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<_Got>(
      builder: (_) => _WebLoginPage(name: name, start: url, hosts: [url.host], needed: needed, check: true, pageIsEnough: cookies.isEmpty)));
  if (got == null || got.userAgent == null) return null;
  return (cookies: [for (final l in got.cookies.values) ...l], userAgent: got.userAgent!);
}

/// Tries the check in a page the user doesn't see, like Mihon: most checks only want a real
/// browser to run their script. Done once a check cookie is newly set, or, with [cookies]
/// empty (a check Hon ran into itself), once the page loads with no challenge, since sites
/// often let browsers straight through. Null after [timeout], when it usually wants a person.
Future<BrowserCheckPass?> hiddenBrowserCheck(Uri url,
    {List<String> cookies = const [], Duration timeout = const Duration(seconds: 30), void Function()? sawChallenge}) async {
  if (fakeHiddenCheck != null) return fakeHiddenCheck!(url, cookies, sawChallenge ?? () {});
  final needed = cookies.isEmpty ? _checkCookies : cookies;
  final page = Platform.isAndroid
      ? _AndroidHidden(check: true)
      : _desktop
          ? _DesktopHidden('')
          : _AppleHidden();
  // Android and Apple pages share the app's cookies, so an old one isn't a pass.
  final before = {for (final c in await page.cookies(url)) c.name: c.value};
  await page.open(url, null);
  try {
    var looks = 0;
    var sawCheck = false;
    final until = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(until)) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final now = await page.cookies(url);
      final state = _pageState(await page.eval(pageStateJs));
      if (state == 'check' && !sawCheck) {
        sawCheck = true;
        sawChallenge?.call();
      }
      looks = state == 'page' ? looks + 1 : 0;
      final fresh = now.any((c) => needed.contains(c.name) && before[c.name] != c.value);
      if (fresh || cookies.isEmpty && !sawCheck && looks >= 2) {
        final ua = await page.userAgent();
        if (ua == null || ua.isEmpty) return null;
        return (cookies: [for (final c in now) if (c.name.isNotEmpty) jarCookie(c, url.host)], userAgent: ua);
      }
    }
    return null;
  } finally {
    await page.close();
  }
}

/// 30 s like Mihon, then once more on a fresh page, but only if the first never got to show
/// its challenge (slow or VPN connection). One that sat on a challenge wants a person.
@visibleForTesting
List<Duration> hiddenTries = const [Duration(seconds: 30), Duration(seconds: 20)];
@visibleForTesting
Duration hiddenRetryPause = const Duration(seconds: 3);

/// Out of sight first, then on screen if it wants a person and [openWhenNeeded]. Otherwise it
/// fails and the user can open it from the error, which calls [show].
Future<BrowserCheckPass?> passBrowserCheck(BuildContext? Function() context, String name, Uri url, List<String> cookies,
    {required bool show, required bool openWhenNeeded}) async {
  await checkDesktopWeb();
  if (!webLoginAvailable) {
    throw StateError('${tr("{host} asks to check the browser first, and Hon can't show it here", {'host': url.host})}${desktopWebMissing == null ? '' : ': $desktopWebMissing'}. '
        '${tr("Or open the site in your browser and paste its cookies on the extension's page")}');
  }
  if (!show) {
    var challenged = false;
    for (final (i, time) in hiddenTries.indexed) {
      if (challenged) break;
      if (i > 0) await Future<void>.delayed(hiddenRetryPause);
      try {
        final pass = await hiddenBrowserCheck(url, cookies: cookies, timeout: time, sawChallenge: () => challenged = true);
        if (pass != null) return pass;
      } catch (_) {
        // Same as not passing.
      }
    }
    if (!openWhenNeeded) throw StateError(tr('{host} wants a person to pass its browser check. Open it to answer it', {'host': url.host}));
  }
  if (fakeBrowserCheck != null) return fakeBrowserCheck!(url, cookies);
  final c = context();
  if (c == null || !c.mounted) throw StateError(tr('{host} asks to check the browser first, and Hon is not showing a window', {'host': url.host}));
  return browserCheck(c, name: name, url: url, cookies: cookies);
}

@visibleForTesting
Future<String?> Function(BrowserRun run)? fakeBrowserRun;

/// `host.browser.run`: opens the page out of sight and evaluates the expression every 250 ms
/// until it gives a value, returned as JSON text. Desktop pages have their own profile and
/// start with [cookie] (a `Cookie` header); elsewhere they share the app's cookies.
Future<String?> browserRun(BrowserRun run, {String cookie = ''}) async {
  if (fakeBrowserRun != null) return fakeBrowserRun!(run);
  final js = '(function(){try{var v=(${run.expression});'
      'return v===undefined||v===null?null:JSON.stringify(v);}catch(e){return null;}})()';
  final page = Platform.isAndroid
      ? _AndroidHidden()
      : _desktop
          ? _DesktopHidden(cookie)
          : _AppleHidden();
  await page.open(run.url, run.html);
  try {
    final until = DateTime.now().add(run.timeout);
    while (DateTime.now().isBefore(until)) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      final v = await page.eval(js);
      if (v == null) continue;
      // Only JSON goes to the extension: WebKit on iOS once handed back the page's HTML here
      // (KuManga, 2026-12), which the extension's JSON.parse then failed on.
      try {
        jsonDecode(v);
        return v;
      } on FormatException {
        debugPrint('browser.run ${run.url.host}: not JSON, still waiting (${v.length > 80 ? '${v.substring(0, 80)}…' : v})');
      }
    }
    return null;
  } finally {
    await page.close();
  }
}

/// Native web views return the value as JSON, so the wrapped expression's text comes quoted.
String? _unquote(String? raw) {
  if (raw == null) return null;
  try {
    final v = jsonDecode(raw);
    return v is String ? v : null;
  } on FormatException {
    return null;
  }
}

abstract class _Hidden {
  Future<void> open(Uri url, String? html);

  /// JSON text, or null.
  Future<String?> eval(String js);
  Future<void> close();

  Future<List<WebViewCookie>> cookies(Uri url);
  Future<String?> userAgent();
}

class _AndroidHidden implements _Hidden {
  static const _ch = MethodChannel('hon/hidden-web');
  int? _id;

  /// Lay the page out and draw it (unseen, under Hon) with images: check scripts wait for a
  /// page that renders.
  final bool check;
  _AndroidHidden({this.check = false});

  @override
  Future<void> open(Uri url, String? html) async => _id = await _ch.invokeMethod<int>('open', {'url': '$url', 'html': html, 'check': check});

  @override
  Future<String?> eval(String js) async => _unquote(await _ch.invokeMethod<String>('eval', {'id': _id, 'js': js}));

  @override
  Future<void> close() async {
    if (_id != null) await _ch.invokeMethod('close', {'id': _id});
  }

  @override
  Future<List<WebViewCookie>> cookies(Uri url) => _AndroidWeb.cookiesOf(url);

  @override
  Future<String?> userAgent() => _ch.invokeMethod<String>('userAgent', {'id': _id});
}

/// Native pages on Linux (linux/runner/web_pages.cc) and Windows over one channel, reporting
/// by page id.
class _Desktop {
  static const ch = MethodChannel('hon/web');
  static final _listeners = <int, void Function(String method, Object? value)>{};

  static Future<int> open(Uri url, {String? html, bool hidden = false, String? title,
      List<Map<String, String>> cookies = const [], void Function(String method, Object? value)? listen}) async {
    _handle();
    try {
      final id = (await ch.invokeMethod<int>('open', {'url': '$url', 'html': html, 'hidden': hidden, 'title': title, 'cookies': cookies, 'dir': desktopWebDir}))!;
      if (listen != null) _listeners[id] = listen;
      return id;
    } on PlatformException catch (e) {
      if (e.code == 'missing') _desktopMissing = e.message;
      throw StateError(e.message ?? e.code);
    }
  }

  static Future<void> close(int id) async {
    _listeners.remove(id);
    await ch.invokeMethod('close', {'id': id});
  }

  static bool _handling = false;
  static void _handle() {
    if (_handling) return;
    _handling = true;
    ch.setMethodCallHandler((call) async {
      final a = call.arguments as Map;
      _listeners[a['id'] as int]?.call(call.method, a['value']);
    });
  }
}

class _DesktopHidden implements _Hidden {
  final String cookie;
  int? _id;
  _DesktopHidden(this.cookie);

  @override
  Future<void> open(Uri url, String? html) async => _id = await _Desktop.open(url, html: html, hidden: true, cookies: [
        for (final part in cookie.split(';'))
          if (part.contains('='))
            {'name': part.substring(0, part.indexOf('=')).trim(), 'value': part.substring(part.indexOf('=') + 1).trim(), 'domain': url.host, 'path': '/'},
      ]);

  @override
  Future<String?> eval(String js) async {
    try {
      return _unquote(await _Desktop.ch.invokeMethod<String>('eval', {'id': _id, 'js': js}));
    } on PlatformException catch (e) {
      if (e.code == 'crashed') throw StateError(tr('The hidden page stopped working'));
      return null;
    }
  }

  @override
  Future<void> close() async {
    if (_id != null) await _Desktop.close(_id!);
  }

  @override
  Future<List<WebViewCookie>> cookies(Uri url) async => _id == null ? const [] : _desktopCookies(_id!, url);

  @override
  Future<String?> userAgent() async => _id == null ? null : _Desktop.ch.invokeMethod<String>('userAgent', {'id': _id});
}

Future<List<WebViewCookie>> _desktopCookies(int id, Uri url) async => [
      for (final c in await _Desktop.ch.invokeMethod<List<Object?>>('cookies', {'id': id, 'url': '$url'}) ?? const [])
        if (c is Map) WebViewCookie(name: '${c['name']}', value: '${c['value']}', domain: '${c['domain']}', path: '${c['path']}'),
    ];

class _AppleHidden implements _Hidden {
  final _web = PlatformWebViewController(const PlatformWebViewControllerCreationParams());
  final _jar = PlatformWebViewCookieManager(const PlatformWebViewCookieManagerCreationParams());

  @override
  Future<List<WebViewCookie>> cookies(Uri url) => _jar.getCookies(url);

  @override
  Future<String?> userAgent() => _web.getUserAgent();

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

abstract class _Web {
  void Function(int percent)? onProgress;
  void Function(Uri? at, {required bool finished})? onPage;
  void Function(String error)? onError;

  /// Desktop: the user closed the page's window.
  void Function()? onClosed;

  factory _Web() => Platform.isAndroid
      ? _AndroidWeb()
      : _desktop
          ? _DesktopWeb()
          : _AppleWeb();

  /// Wipes cookies and storage, then opens [url]. Keeps the engine's own User-Agent: Cloudflare
  /// loops forever when it doesn't match the engine.
  Future<void> start(Uri url, String title);
  Widget view(BuildContext context);
  Future<void> reload();
  Future<List<WebViewCookie>> cookies(Uri url);
  Future<String?> userAgent();

  Future<void> wipe();

  /// Shows [text] with a reload button; null hides it. Desktop windows show it themselves since
  /// the page in Hon is behind them.
  Future<void> notice(String text, {required bool warning});

  /// Desktop: reloaded from the page's window.
  void Function()? onReloaded;

  /// [pageStateJs]; null where that can't be asked.
  Future<String?> pageState();
}

/// `check` while a browser check is showing, `blank` when there's nothing to read or press,
/// otherwise `page`. Cloudflare's "you have been blocked" counts as a page.
@visibleForTesting
const pageStateJs = '(function(){var d=document,b=d.body,h=d.documentElement?d.documentElement.outerHTML:"";'
    'if(!/cf-error-details|you have been blocked/i.test(h)&&(typeof window._cf_chl_opt!=="undefined"||'
    'd.querySelector("script[src*=\'/cdn-cgi/challenge-platform/\']")&&/Just a moment|_cf_chl/.test(h)||'
    '/<title>(Just a moment|DDoS-Guard)|cf_chl_opt|cf-browser-verification|'
    'challenge-form|challenge-running|cf-turnstile|ddg-captcha|Performing security verification|Verifying you are human/i.test(h)))return "check";'
    'if(!b)return "blank";if((b.innerText||"").trim())return "page";'
    'var e=b.querySelectorAll("iframe,img,canvas,video,svg,input,button,textarea,select");'
    'for(var i=0;i<e.length;i++){var r=e[i].getBoundingClientRect();if(r.width>4&&r.height>4)return "page"}return "blank"})()';

/// Web views return this as JSON text or as the bare string.
String? _pageState(Object? v) {
  if (v is! String) return null;
  try {
    final d = jsonDecode(v);
    if (d is String) return d;
  } on FormatException {
    // the bare string
  }
  return const {'check', 'blank', 'page'}.contains(v) ? v : null;
}

class _AppleWeb implements _Web {
  @override
  void Function(int)? onProgress;
  @override
  void Function()? onReloaded;

  @override
  Future<String?> pageState() async => _pageState(await web.runJavaScriptReturningResult(pageStateJs));

  @override
  Future<void> notice(String text, {required bool warning}) async {}

  @override
  void Function()? onClosed;
  @override
  void Function(Uri?, {required bool finished})? onPage;
  @override
  void Function(String)? onError;

  final web = PlatformWebViewController(const PlatformWebViewControllerCreationParams());
  final jar = PlatformWebViewCookieManager(const PlatformWebViewCookieManagerCreationParams());

  @override
  Future<void> start(Uri url, String title) async {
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

/// Android's own WebView (LoginWebView.kt). webview_flutter's Android side needs androidx.webkit,
/// which is only on Google's Maven.
class _AndroidWeb implements _Web {
  @override
  void Function(int)? onProgress;
  @override
  void Function()? onReloaded;

  @override
  Future<String?> pageState() async => _pageState(await _view?.invokeMethod<String>('eval', pageStateJs));

  @override
  Future<void> notice(String text, {required bool warning}) async {}

  @override
  void Function()? onClosed;
  @override
  void Function(Uri?, {required bool finished})? onPage;
  @override
  void Function(String)? onError;

  static const _jar = MethodChannel('hon/login-cookies');
  MethodChannel? _view;
  Uri? _url;

  @override
  Future<void> start(Uri url, String title) async {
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
  Future<List<WebViewCookie>> cookies(Uri url) => cookiesOf(url);

  /// Shared by every web view in the app.
  static Future<List<WebViewCookie>> cookiesOf(Uri url) async {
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

/// Linux and Windows: a separate window, since Flutter can't embed a web view there. Each gets a
/// fresh profile that's deleted when it closes.
class _DesktopWeb implements _Web {
  @override
  void Function(int)? onProgress;
  @override
  void Function(Uri?, {required bool finished})? onPage;
  @override
  void Function(String)? onError;
  @override
  void Function()? onClosed;
  @override
  void Function()? onReloaded;

  int? _id;

  @override
  Future<void> notice(String text, {required bool warning}) async => _call<void>('notice', {'text': text, 'warning': warning});

  @override
  Future<String?> pageState() async => _pageState(await _call<String>('eval', {'js': pageStateJs}));

  @override
  Future<void> start(Uri url, String title) async {
    _id = await _Desktop.open(url, title: title, listen: (method, v) {
      switch (method) {
        case 'progress':
          onProgress?.call(v as int);
        case 'page':
          final m = v as Map;
          onPage?.call(Uri.tryParse('${m['url']}'), finished: m['finished'] == true);
        case 'error':
          onError?.call('$v');
        case 'reloaded':
          onReloaded?.call();
        case 'closed':
          _id = null;
          onClosed?.call();
      }
    });
  }

  Future<T?> _call<T>(String method, [Map<String, Object?> args = const {}]) async =>
      _id == null ? null : _Desktop.ch.invokeMethod<T>(method, {'id': _id, ...args});

  @override
  Widget view(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.open_in_new, size: 40, color: Palette(context).muted),
          const SizedBox(height: 12),
          Text(tr('The page is open in its own window'), style: t.titleMedium, textAlign: TextAlign.center),
          const SizedBox(height: 4),
          Text(tr('Close that window to cancel.'), style: t.bodySmall?.copyWith(color: Palette(context).muted), textAlign: TextAlign.center),
          const SizedBox(height: 16),
          OutlinedButton(onPressed: () => _call<void>('present'), child: Text(tr('Show the window'))),
        ]),
      ),
    );
  }

  @override
  Future<void> reload() async => _call<void>('reload');

  @override
  Future<List<WebViewCookie>> cookies(Uri url) async => _id == null ? const [] : _desktopCookies(_id!, url);

  @override
  Future<String?> userAgent() => _call<String>('userAgent');

  @override
  Future<void> wipe() async {
    final id = _id;
    _id = null;
    if (id != null) await _Desktop.close(id);
  }
}

class _WebLoginPage extends StatefulWidget {
  final String name;
  final Uri start;
  final List<String> hosts, needed;

  /// Done once any of [needed] is set, not all.
  final bool check;

  /// Also done once a page without a challenge loads, for checks Hon ran into itself. Sites often
  /// let a browser straight through and no clearance cookie ever comes.
  final bool pageIsEnough;
  const _WebLoginPage(
      {required this.name, required this.start, required this.hosts, required this.needed, this.check = false, this.pageIsEnough = false});
  @override
  State<_WebLoginPage> createState() => _WebLoginPageState();
}

class _WebLoginPageState extends State<_WebLoginPage> {
  final web = _Web();
  Timer? poll;
  String? error, shown;

  /// Polls in a row (2 s apart) that found a blank page. A VPN or blocker often stalls the check
  /// scripts and leaves the page empty with no error.
  int blankPolls = 0;
  static const blankFor = 5;
  bool get stalled => blankPolls >= blankFor;

  /// Polls since the page opened or reloaded. Past [waitFor] a check is reported as stuck,
  /// whatever the page shows.
  int polls = 0;
  static const waitFor = 10;

  /// Polls in a row that saw a loaded page with no challenge. It takes two, so a page between
  /// two steps of a check doesn't end it.
  int pageLooks = 0;
  bool loaded = false;

  /// Once a challenge showed, only its cookie ends the check: the page can look like anything
  /// while the user answers it.
  bool sawCheck = false;

  /// Touch screens: don't close the page under the user's finger.
  DateTime? touched;
  static const touchCalm = Duration(seconds: 10);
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
      if (!mounted) return;
      setState(() {
        at = u;
        if (finished) loaded = true;
      });
      if (finished) _check();
    };
    web.onError = (e) {
      if (mounted) setState(() => error = e);
      _notify();
    };
    web.onReloaded = _reloaded;
    web.onClosed = () {
      if (mounted && !done) Navigator.of(context).maybePop();
    };
    _start();
  }

  Future<void> _start() async {
    try {
      await web.start(widget.start, widget.check ? tr('Browser check for {site}', {'site': widget.name}) : tr('Sign in to {site}', {'site': widget.name}));
    } catch (e) {
      error = '$e';
    }
    if (!mounted) return;
    setState(() => ready = true);
    _notify();
    poll = Timer.periodic(const Duration(seconds: 2), (_) => _check(look: true));
  }

  String? get _notice {
    final host = at?.host.isNotEmpty == true ? at!.host : widget.start.host;
    if (error != null) return '$error. ${tr('Reload to try again.')}';
    if (stalled) return tr('{host} has shown a blank page for {s} seconds. A VPN, proxy or blocker can stop it: try without it, then Reload.', {'host': host, 's': blankFor * 2});
    if (widget.check && polls >= waitFor) {
      return tr("Not passed yet. If there's nothing to click, a VPN, proxy or blocker may be stopping the check: try without it, then Reload.");
    }
    return null;
  }

  String get _guide {
    final hosts = widget.hosts.join(', ');
    return widget.check
        ? tr('{hosts} checks that a browser is visiting before it answers {site}. Pass the check below: this window closes by itself once it has passed.', {'hosts': hosts, 'site': widget.name})
        : tr("Sign in to {site} below. This window closes by itself once you're signed in; Hon keeps only the cookies for {hosts}.", {'site': widget.name, 'hosts': hosts});
  }

  void _notify() {
    final warning = _notice;
    final text = warning ?? _guide;
    if (text == shown) return;
    shown = text;
    unawaited(web.notice(text, warning: warning != null).catchError((_) {}));
  }

  void _reloaded() {
    if (mounted) {
      setState(() {
        error = null;
        blankPolls = 0;
        polls = 0;
        pageLooks = 0;
        loaded = false;
      });
    }
    _notify();
  }

  void _reload() {
    _reloaded();
    web.reload();
  }

  Future<Map<String, List<Map<String, Object?>>>> _collect() async => {
        for (final h in widget.hosts)
          h: [
            for (final c in await web.cookies(Uri.parse('https://$h/')))
              if (c.name.isNotEmpty) jarCookie(c, h),
          ],
      };

  /// Finishes once the cookies are there. With [look], also counts blank polls.
  Future<void> _check({bool look = false}) async {
    if (done || !ready) return;
    try {
      final got = await _collect();
      final names = {for (final l in got.values) for (final c in l) c['name']};
      final there = widget.check ? widget.needed.any(names.contains) : widget.needed.every(names.contains);
      if (widget.needed.isNotEmpty && there) return await _finish(got);
    } catch (_) {}
    if (!look) return;
    String? state;
    try {
      state = await web.pageState();
    } catch (_) {}
    if (!mounted || done) return;
    setState(() {
      polls++;
      if (state != null) blankPolls = state == 'blank' ? blankPolls + 1 : 0;
      if (state == 'check') sawCheck = true;
      pageLooks = state == 'page' && loaded ? pageLooks + 1 : 0;
    });
    final calm = touched == null || DateTime.now().difference(touched!) > touchCalm;
    if (widget.check && widget.pageIsEnough && !sawCheck && calm && pageLooks >= 2) {
      try {
        return await _finish(await _collect());
      } catch (_) {}
    }
    _notify();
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
      title: widget.check ? tr('Browser check for {site}', {'site': widget.name}) : tr('Sign in to {site}', {'site': widget.name}),
      subtitle: host,
      onBack: () => Navigator.of(context).maybePop(),
      actions: [
        BarAction(Icons.refresh, tr('Reload'), ready ? _reload : null, iconOnly: true),
        BarAction(Icons.check, tr('Done'), ready ? _done : null),
      ],
      body: Column(children: [
        Material(
          color: p.s.surfaceContainerHigh,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(
                widget.check ? tr('Pass the check, then press Done if this page stays open') : tr('Sign in, then press Done if this page stays open'),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.muted)),
          ),
        ),
        if (ready && progress < 100) LinearProgressIndicator(value: progress / 100, minHeight: 2),
        if (_notice case final notice?)
          Material(
            color: p.s.errorContainer,
            child: ListTile(
              dense: true,
              leading: const Icon(Icons.error_outline),
              title: Text(notice),
              trailing: TextButton(onPressed: _reload, child: Text(tr('Reload'))),
            ),
          ),
        Expanded(
            child: ready
                ? Listener(onPointerDown: (_) => touched = DateTime.now(), child: web.view(context))
                : const Center(child: CircularProgressIndicator())),
      ]),
    );
  }
}
