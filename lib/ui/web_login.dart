import 'dart:async';
import 'dart:io';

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
        {required String name, required Uri start, required List<String> hosts, required List<String> needed}) =>
    fakeWebLogin?.call(start) ??
    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute(
        builder: (_) => _WebLoginPage(name: name, start: start, hosts: hosts, needed: needed)));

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
  const _WebLoginPage({required this.name, required this.start, required this.hosts, required this.needed});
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
      if (widget.needed.isNotEmpty && widget.needed.every(names.contains)) _finish(got);
    } catch (_) {}
  }

  Future<void> _done() async {
    try {
      _finish(await _collect());
    } catch (e) {
      if (mounted) toast(context, '$e');
    }
  }

  void _finish(Map<String, List<Map<String, Object?>>> got) {
    if (done || !mounted) return;
    done = true;
    Navigator.of(context).pop(got);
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
      title: 'Sign in to ${widget.name}',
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
                'Hon keeps only the cookies for ${widget.hosts.join(', ')}, in your keyring, and closes this page once you are signed in. '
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
