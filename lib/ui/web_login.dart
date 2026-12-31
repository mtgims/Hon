import 'dart:async';

import 'package:extension_engine/extension_engine.dart' show BrowserCheckPass, passCookies;
import 'package:material_ui/material_ui.dart';

import '../core/l10n.dart';
import '../extensions/web_pages.dart';
import '../platform/web_views.dart';
import 'kit/kit.dart';
import 'widgets.dart';

/// Web pages on this device: hidden ones from its web engine, sign-in and browser checks shown
/// over [context]'s navigator.
class DeviceWebPages implements WebPages {
  final BuildContext? Function() context;
  DeviceWebPages(this.context);

  @override
  String? get missing => webPagesMissing;

  @override
  Future<void> look() => DesktopWeb.look();

  @override
  HiddenPage hidden({bool check = false, String cookie = '', String owner = '', bool plain = false}) => hiddenPage(check: check, cookie: cookie, owner: owner, plain: plain);

  NavigatorState _navigator(String host) {
    final c = context();
    if (c == null || !c.mounted) throw StateError(tr('{host} asks to check the browser first, and Hon is not showing a window', {'host': host}));
    return Navigator.of(c, rootNavigator: true);
  }

  @override
  Future<SignedIn?> signIn({required String name, required Uri start, required List<String> hosts, required List<String> needed}) async {
    final got = await _navigator(start.host)
        .push(MaterialPageRoute<_Got>(builder: (_) => _WebLoginPage(name: name, start: start, hosts: hosts, needed: needed)));
    return got?.cookies;
  }

  @override
  Future<BrowserCheckPass?> showCheck({required String name, required Uri url, List<String> cookies = const [], bool plain = false}) async {
    final needed = cookies.isEmpty ? passCookies : cookies;
    final got = await _navigator(url.host).push(MaterialPageRoute<_Got>(
        builder: (_) => _WebLoginPage(name: name, start: url, hosts: [url.host], needed: needed, check: true, pageIsEnough: cookies.isEmpty, plain: plain)));
    if (got == null || got.userAgent == null) return null;
    return (cookies: [for (final l in got.cookies.values) ...l], userAgent: got.userAgent!);
  }
}

typedef _Got = ({Map<String, List<Map<String, Object?>>> cookies, String? userAgent});

class _WebLoginPage extends StatefulWidget {
  final String name;
  final Uri start;
  final List<String> hosts, needed;

  /// Done once any of [needed] is set, not all.
  final bool check;

  /// Also done once a page without a challenge loads, for checks Hon ran into itself. Sites often
  /// let a browser straight through and no clearance cookie ever comes.
  final bool pageIsEnough;

  /// As for [WebPages.hidden].
  final bool plain;
  const _WebLoginPage(
      {required this.name, required this.start, required this.hosts, required this.needed, this.check = false, this.pageIsEnough = false, this.plain = false});
  @override
  State<_WebLoginPage> createState() => _WebLoginPageState();
}

class _WebLoginPageState extends State<_WebLoginPage> {
  late final web = WebView(plain: widget.plain);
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
              if (c.name.isNotEmpty) jarCookie(c, h, secure: !(widget.check && widget.start.isScheme('http'))),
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
        if (ready && progress < 100) ProgressBar(value: progress / 100, height: 2),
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
                ? Listener(onPointerDown: (_) => touched = DateTime.now(), child: web.view(context) ?? _OwnWindow(web))
                : const Center(child: Spinner())),
      ]),
    );
  }
}


/// Where the page would be, while it's in a window of its own (Linux and Windows).
class _OwnWindow extends StatelessWidget {
  final WebView web;
  const _OwnWindow(this.web);

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme, muted = Palette(context).muted;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.open_in_new, size: 40, color: muted),
          const SizedBox(height: 12),
          Text(tr('The page is open in its own window'), style: t.titleMedium, textAlign: TextAlign.center),
          const SizedBox(height: 4),
          Text(tr('Close that window to cancel.'), style: t.bodySmall?.copyWith(color: muted), textAlign: TextAlign.center),
          const SizedBox(height: 16),
          OutlinedButton(onPressed: web.present, child: Text(tr('Show the window'))),
        ]),
      ),
    );
  }
}
