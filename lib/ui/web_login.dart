import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';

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
        {required String name, required Uri start, required List<String> hosts, required List<String> needed, required String userAgent}) =>
    fakeWebLogin?.call(start) ??
    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute(
        builder: (_) => _WebLoginPage(name: name, start: start, hosts: hosts, needed: needed, userAgent: userAgent)));

Future<void> _wipe(WebViewController? web) async {
  try {
    await WebViewCookieManager().clearCookies();
    await web?.clearCache();
    await web?.clearLocalStorage();
  } catch (_) {}
}

class _WebLoginPage extends StatefulWidget {
  final String name, userAgent;
  final Uri start;
  final List<String> hosts, needed;
  const _WebLoginPage({required this.name, required this.start, required this.hosts, required this.needed, required this.userAgent});
  @override
  State<_WebLoginPage> createState() => _WebLoginPageState();
}

class _WebLoginPageState extends State<_WebLoginPage> {
  late final WebViewController web;
  final cookies = WebViewCookieManager();
  Timer? poll;
  String? error;
  Uri? at;
  int progress = 0;
  bool ready = false, done = false;

  @override
  void initState() {
    super.initState();
    web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(NavigationDelegate(
        onProgress: (v) => mounted ? setState(() => progress = v) : null,
        onPageStarted: (u) => mounted ? setState(() => at = Uri.tryParse(u)) : null,
        onPageFinished: (u) {
          if (mounted) setState(() => at = Uri.tryParse(u));
          _check();
        },
        onWebResourceError: (e) {
          if (mounted && (e.isForMainFrame ?? false)) setState(() => error = e.description);
        },
      ));
    _start();
  }

  Future<void> _start() async {
    try {
      await web.setUserAgent(widget.userAgent);
      await _wipe(web);
      await web.loadRequest(widget.start);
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
            for (final c in await cookies.getCookies(domain: Uri.parse('https://$h/')))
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
    unawaited(_wipe(web));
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
        Expanded(child: ready ? WebViewWidget(controller: web) : const Center(child: CircularProgressIndicator())),
      ]),
    );
  }
}
