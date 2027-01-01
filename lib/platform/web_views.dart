import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../core/l10n.dart';
import '../extensions/web_pages.dart';

/// A page nobody sees, in this device's web engine.
HiddenPage hiddenPage({bool check = false, String cookie = '', String owner = '', bool plain = false}) => Platform.isAndroid
    ? _AndroidHidden(check: check, cookie: cookie, owner: owner, plain: plain)
    : DesktopWeb.here
        ? _DesktopHidden(cookie, images: check)
        : _AppleHidden();

/// Why this device opens no web pages, or null.
String? get webPagesMissing => Platform.isAndroid || Platform.isIOS || Platform.isMacOS
    ? null
    : DesktopWeb.here
        ? DesktopWeb.missing
        : tr('This build of Hon has no web pages');

/// Native web views return the value as JSON, so the wrapped expression's text comes quoted.
String? unquote(String? raw) {
  if (raw == null) return null;
  try {
    final v = jsonDecode(raw);
    return v is String ? v : null;
  } on FormatException {
    return null;
  }
}

class _AndroidHidden implements HiddenPage {
  static const _ch = MethodChannel('hon/hidden-web');
  int? _id;

  /// Lay the page out and draw it (unseen) with images: check scripts wait for a page that renders.
  final bool check;

  /// A `Cookie` header: the page has a profile of its own and starts with these.
  final String cookie;

  /// The extension: its pages share a WebView profile of their own (WebService.kt).
  final String owner;
  final bool plain;
  _AndroidHidden({this.check = false, this.cookie = '', this.owner = '', this.plain = false});

  @override
  Future<void> open(Uri url, String? html) async => _id = await _ch.invokeMethod<int>('open', {
        'url': '$url',
        'html': html,
        'check': check,
        'plain': plain,
        'profile': owner,
        'cookies': [for (final part in cookie.split(';')) if (part.contains('=')) part.trim()],
      });

  @override
  Future<String?> eval(String js) async => unquote(await _ch.invokeMethod<String>('eval', {'id': _id, 'js': js}));

  @override
  Future<void> close() async {
    if (_id != null) await _ch.invokeMethod('close', {'id': _id});
  }

  @override
  Future<List<PageCookie>> cookies(Uri url) async =>
      _AndroidWeb.parseCookies(await _ch.invokeMethod<String>('cookies', {'id': _id, 'url': '$url', 'profile': owner}) ?? '', url);

  @override
  Future<String?> userAgent() => _ch.invokeMethod<String>('userAgent', {'id': _id});

  /// The page's process looks at it and says what changed (WebService.kt), by page id.
  static final _watches = <int, ({StreamController<PageSeen> out, Uri? url})>{};
  static var _told = false;

  @override
  Stream<PageSeen> watch(String js, Uri? url, Duration every) {
    final id = _id!;
    late final StreamController<PageSeen> out;
    out = StreamController<PageSeen>(
      onListen: () async {
        if (!_told) {
          _told = true;
          _ch.setMethodCallHandler((call) async {
            final a = call.arguments as Map;
            final w = _watches[a['id']];
            if (w == null) return;
            if (call.method == 'gone') {
              _watches.remove(a['id']);
              w.out.addError(StateError(tr('The hidden page stopped working')));
            } else {
              final at = w.url;
              w.out.add((value: unquote(a['value'] as String?), cookies: at == null ? const [] : _AndroidWeb.parseCookies('${a['cookies'] ?? ''}', at)));
            }
          });
        }
        _watches[id] = (out: out, url: url);
        try {
          await _ch.invokeMethod('watch', {'id': id, 'js': js, 'url': url?.toString(), 'every': every.inMilliseconds});
        } on PlatformException catch (e) {
          _watches.remove(id);
          out.addError(StateError(e.message ?? e.code));
        }
      },
      onCancel: () => _watches.remove(id),
    );
    return out.stream;
  }
}

/// Native pages on Linux (linux/runner/web_pages.cc) and Windows over one channel, reporting
/// by page id.
class DesktopWeb {
  static const ch = MethodChannel('hon/web');
  static bool get here => Platform.isLinux || Platform.isWindows;

  /// WebView2's own files on Windows (in Hon's cache). Pages leave nothing behind.
  static String? dir;

  /// Why there are no pages: WebKitGTK or WebView2 missing. Null until [look] says so.
  static String? missing;
  static bool _looked = false;

  /// Looks for WebKitGTK or WebView2 off the main thread. Until it answers, assume it's there.
  static Future<void> look() async {
    if (!here || _looked) return;
    _looked = true;
    try {
      missing = await ch.invokeMethod<String>('available');
    } on MissingPluginException {
      missing = tr('This build of Hon has no web pages');
    }
  }

  @visibleForTesting
  static void forget() {
    _looked = false;
    missing = null;
  }

  static final _listeners = <int, void Function(String method, Object? value)>{};

  static Future<int> open(Uri url, {String? html, bool hidden = false, bool images = true, String? title,
      List<Map<String, String>> cookies = const [], void Function(String method, Object? value)? listen}) async {
    _handle();
    try {
      final id = (await ch.invokeMethod<int>('open', {'url': '$url', 'html': html, 'hidden': hidden, 'images': images, 'title': title, 'cookies': cookies, 'dir': dir}))!;
      if (listen != null) _listeners[id] = listen;
      return id;
    } on PlatformException catch (e) {
      if (e.code == 'missing') missing = e.message;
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

class _DesktopHidden implements HiddenPage {
  final String cookie;
  final bool images;
  int? _id;
  _DesktopHidden(this.cookie, {required this.images});

  @override
  Future<void> open(Uri url, String? html) async => _id = await DesktopWeb.open(url, html: html, hidden: true, images: images, cookies: [
        for (final part in cookie.split(';'))
          if (part.contains('='))
            {'name': part.substring(0, part.indexOf('=')).trim(), 'value': part.substring(part.indexOf('=') + 1).trim(), 'domain': url.host, 'path': '/'},
      ]);

  @override
  Future<String?> eval(String js) async {
    try {
      return unquote(await DesktopWeb.ch.invokeMethod<String>('eval', {'id': _id, 'js': js}));
    } on PlatformException catch (e) {
      if (e.code == 'crashed') throw StateError(tr('The hidden page stopped working'));
      return null;
    }
  }

  @override
  Future<void> close() async {
    if (_id != null) await DesktopWeb.close(_id!);
  }

  @override
  Future<List<PageCookie>> cookies(Uri url) async => _id == null ? const <PageCookie>[] : await _desktopCookies(_id!, url);

  @override
  Future<String?> userAgent() async => _id == null ? null : DesktopWeb.ch.invokeMethod<String>('userAgent', {'id': _id});

  @override
  Stream<PageSeen>? watch(String js, Uri? url, Duration every) => null;
}

Future<List<PageCookie>> _desktopCookies(int id, Uri url) async => [
      for (final c in await DesktopWeb.ch.invokeMethod<List<Object?>>('cookies', {'id': id, 'url': '$url'}) ?? const [])
        if (c is Map) (name: '${c['name']}', value: '${c['value']}', domain: '${c['domain']}', path: '${c['path']}'),
    ];

PageCookie _page(WebViewCookie c) => (name: c.name, value: c.value, domain: c.domain, path: c.path);

class _AppleHidden implements HiddenPage {
  // Let go on close: WebKit releases the page and its content process once Dart drops it.
  PlatformWebViewController? _web = PlatformWebViewController(const PlatformWebViewControllerCreationParams());
  final _jar = PlatformWebViewCookieManager(const PlatformWebViewCookieManagerCreationParams());

  @override
  Future<List<PageCookie>> cookies(Uri url) async => [for (final c in await _jar.getCookies(url)) _page(c)];

  @override
  Future<String?> userAgent() async => _web?.getUserAgent();

  @override
  Future<void> open(Uri url, String? html) async {
    final web = _web;
    if (web == null) return;
    await web.setJavaScriptMode(JavaScriptMode.unrestricted);
    if (html != null) {
      await web.loadHtmlString(html, baseUrl: '$url');
    } else {
      await web.loadRequest(LoadRequestParams(uri: url));
    }
  }

  @override
  Future<String?> eval(String js) async {
    try {
      final v = await _web?.runJavaScriptReturningResult(js);
      return v is String ? v : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> close() async {
    final web = _web;
    _web = null;
    try {
      // Stops its scripts now, not whenever it's collected.
      await web?.loadHtmlString('<html></html>');
    } catch (_) {}
  }

  @override
  Stream<PageSeen>? watch(String js, Uri? url, Duration every) => null;
}

abstract class WebView {
  void Function(int percent)? onProgress;
  void Function(Uri? at, {required bool finished})? onPage;
  void Function(String error)? onError;

  /// Desktop: the user closed the page's window.
  void Function()? onClosed;

  /// [plain] as for [WebPages.hidden]: only Android's engine says it's inside an app.
  factory WebView({bool plain = false}) => Platform.isAndroid
      ? _AndroidWeb(plain)
      : DesktopWeb.here
          ? _DesktopWeb()
          : _AppleWeb();

  /// Wipes cookies and storage, then opens [url]. Keeps the engine's own User-Agent: Cloudflare
  /// loops forever when it doesn't match the engine.
  Future<void> start(Uri url, String title);
  /// Null where the page is in a window of its own.
  Widget? view(BuildContext context);

  /// Brings the page's own window to the front.
  Future<void> present();
  Future<void> reload();
  Future<List<PageCookie>> cookies(Uri url);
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

class _AppleWeb implements WebView {
  @override
  void Function(int)? onProgress;
  @override
  void Function()? onReloaded;

  @override
  Future<String?> pageState() async => readPageState(await web.runJavaScriptReturningResult(pageStateJs));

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
  Future<void> present() async {}

  @override
  Widget view(BuildContext context) => PlatformWebViewWidget(PlatformWebViewWidgetCreationParams(controller: web)).build(context);

  @override
  Future<void> reload() => web.reload();

  @override
  Future<List<PageCookie>> cookies(Uri url) async => [for (final c in await jar.getCookies(url)) _page(c)];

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
class _AndroidWeb implements WebView {
  _AndroidWeb(this.plain);
  final bool plain;

  @override
  void Function(int)? onProgress;
  @override
  void Function()? onReloaded;

  @override
  Future<String?> pageState() async => readPageState(await _view?.invokeMethod<String>('eval', pageStateJs));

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
  Future<void> present() async {}

  @override
  Widget view(BuildContext context) => AndroidView(
        viewType: 'hon/login-web',
        creationParams: {'url': _url.toString(), 'plain': plain},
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
  Future<List<PageCookie>> cookies(Uri url) => cookiesOf(url);

  /// Shared by every web view in the app.
  static Future<List<PageCookie>> cookiesOf(Uri url) async => parseCookies(await _jar.invokeMethod<String>('get', url.toString()) ?? '', url);

  /// Android's "a=1; b=2" for [url].
  static List<PageCookie> parseCookies(String raw, Uri url) => [
      for (final part in raw.split(';'))
        if (part.trim().isNotEmpty)
          (
            name: part.split('=').first.trim(),
            value: part.contains('=') ? part.substring(part.indexOf('=') + 1).trim() : '',
            domain: url.host,
            path: '/',
          ),
      ];

  @override
  Future<void> wipe() async {
    try {
      await _jar.invokeMethod('clear');
    } catch (_) {}
  }
}

/// Linux and Windows: a separate window, since Flutter can't embed a web view there. Each gets a
/// fresh profile that's deleted when it closes.
class _DesktopWeb implements WebView {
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
  Future<String?> pageState() async => readPageState(await _call<String>('eval', {'js': pageStateJs}));

  @override
  Future<void> start(Uri url, String title) async {
    _id = await DesktopWeb.open(url, title: title, listen: (method, v) {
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
      _id == null ? null : DesktopWeb.ch.invokeMethod<T>(method, {'id': _id, ...args});

  @override
  Widget? view(BuildContext context) => null;

  @override
  Future<void> present() async => _call<void>('present');

  @override
  Future<void> reload() async => _call<void>('reload');

  @override
  Future<List<PageCookie>> cookies(Uri url) async => _id == null ? const <PageCookie>[] : await _desktopCookies(_id!, url);

  @override
  Future<String?> userAgent() => _call<String>('userAgent');

  @override
  Future<void> wipe() async {
    final id = _id;
    _id = null;
    if (id != null) await DesktopWeb.close(id);
  }
}
