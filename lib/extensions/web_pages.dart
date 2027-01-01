import 'dart:async';
import 'dart:convert';

import 'package:extension_engine/extension_engine.dart' show Awake, AwakeTimer, BrowserCheckPass, BrowserRun, OnScreen, passCookies, passKept;
import 'package:flutter/foundation.dart';

import '../core/l10n.dart';
import '../core/telemetry.dart';
import '../core/work.dart';

typedef PageCookie = ({String name, String value, String domain, String path});

/// Cookies for a jar, by host.
typedef SignedIn = Map<String, List<Map<String, Object?>>>;

/// Web views don't say when a cookie expires, so it is kept [passKept] like pasted ones.
/// Sent over HTTPS only, unless [secure] is off, for a check of a site that has none.
Map<String, Object?> jarCookie(PageCookie c, String host, {bool secure = true}) {
  final domain = c.domain.replaceFirst(RegExp(r'^\.'), '').toLowerCase();
  return {
    'name': c.name,
    'value': c.value,
    'domain': domain.isEmpty || !(host == domain || host.endsWith('.$domain')) ? host : domain,
    'path': c.path.startsWith('/') ? c.path : '/',
    'secure': secure,
    'maxAge': passKept.inSeconds,
  };
}


/// `check` while a browser check is showing, `blank` when there's nothing to read or press,
/// otherwise `page`. Cloudflare's "you have been blocked" counts as a page.
const pageStateJs = '(function(){var d=document,b=d.body,h=d.documentElement?d.documentElement.outerHTML:"";'
    'if(!/cf-error-details|you have been blocked/i.test(h)&&(typeof window._cf_chl_opt!=="undefined"||'
    'd.querySelector("script[src*=\'/cdn-cgi/challenge-platform/\']")&&/Just a moment|_cf_chl/.test(h)||'
    '/<title>(Just a moment|DDoS-Guard)|cf_chl_opt|cf-browser-verification|'
    'challenge-form|challenge-running|cf-turnstile|ddg-captcha|Performing security verification|Verifying you are human/i.test(h)))return "check";'
    'if(!b)return "blank";if((b.innerText||"").trim())return "page";'
    'var e=b.querySelectorAll("iframe,img,canvas,video,svg,input,button,textarea,select");'
    'for(var i=0;i<e.length;i++){var r=e[i].getBoundingClientRect();if(r.width>4&&r.height>4)return "page"}return "blank"})()';

/// [pageStateJs] for a page nobody sees, or `person` once Cloudflare's check wants one: its frame
/// tells the page so (the same signal Mihon listens for), and never passes by itself after.
const hiddenCheckJs = '(function(){var k=Symbol.for("hon.check");'
    'if(!window[k]){Object.defineProperty(window,k,{value:{person:false}});'
    'addEventListener("message",function(e){var d=e.data;'
    'if(d&&d.source==="cloudflare-challenge"&&d.event==="interactiveBegin")window[k].person=true})}'
    'return window[k].person?"person":$pageStateJs})()';

/// [pageStateJs]'s or [hiddenCheckJs]'s answer: web views return it as JSON text or as the bare string.
String? readPageState(Object? v) {
  if (v is! String) return null;
  try {
    final d = jsonDecode(v);
    if (d is String) return d;
  } on FormatException {
    // the bare string
  }
  return const {'check', 'blank', 'page', 'person'}.contains(v) ? v : null;
}

/// What a watched page shows: the expression's value as JSON text (or null), and its cookies.
typedef PageSeen = ({String? value, List<PageCookie> cookies});

/// A page nobody sees.
abstract class HiddenPage {
  Future<void> open(Uri url, String? html);

  /// The value as JSON text, or null.
  Future<String?> eval(String js);
  Future<void> close();
  Future<List<PageCookie>> cookies(Uri url);
  Future<String?> userAgent();

  /// [js]'s value and, given [url], the cookies for it: once, then each time either changes,
  /// looked at as the page loads and every [every]. Fails if the page stops working. Null where
  /// the page can't watch itself, and Hon asks it every [every] instead.
  Stream<PageSeen>? watch(String js, Uri? url, Duration every);
}

/// What the device can do with web pages.
abstract class WebPages {
  /// Why this device can't open web pages, or null when it can (also while [look] hasn't answered).
  String? get missing;

  /// Finds out [missing] where that takes a while (Linux and Windows look for their web engine).
  Future<void> look();

  /// [check]: laid out and drawn, with images, as check scripts wait for a page that renders.
  /// [cookie]: a `Cookie` header to start with where pages don't share the app's cookies.
  /// [owner]: an extension's id when the page is given its sign-in: such pages get a profile of
  /// the extension's own where the device has profiles, so no other extension's page sees it.
  /// Empty: the shared profile.
  /// [plain]: its User-Agent leaves out that it's inside an app, where the engine says so.
  HiddenPage hidden({bool check = false, String cookie = '', String owner = '', bool plain = false});

  /// Opens [start] and returns the cookies then held for each of [hosts], or null if the user
  /// backed out. Finishes by itself once every cookie in [needed] is set. Cookies and storage
  /// are wiped before and after.
  Future<SignedIn?> signIn({required String name, required Uri start, required List<String> hosts, required List<String> needed});

  /// Opens [url] for the user to pass the site's browser check, done once one of [cookies] is
  /// set (or a page without a challenge loads, when [cookies] is empty). Null if they backed out.
  Future<BrowserCheckPass?> showCheck({required String name, required Uri url, List<String> cookies = const [], bool plain = false});
}

/// A device with no web pages.
class NoWebPages implements WebPages {
  const NoWebPages();
  @override
  String get missing => tr('This build of Hon has no web pages');
  @override
  Future<void> look() async {}
  @override
  HiddenPage hidden({bool check = false, String cookie = '', String owner = '', bool plain = false}) => throw StateError(missing);
  @override
  Future<SignedIn?> signIn({required String name, required Uri start, required List<String> hosts, required List<String> needed}) async => null;
  @override
  Future<BrowserCheckPass?> showCheck({required String name, required Uri url, List<String> cookies = const [], bool plain = false}) async => null;
}

/// Browser checks and `host.browser.run` on [pages].
class BrowserChecks {
  final WebPages pages;

  /// 30 s like Mihon, then once more on a fresh page, but only if the first never got to show
  /// its challenge (slow or VPN connection).
  final List<Duration> tries;
  final Duration retryPause;
  final Duration checkEvery, runEvery;

  /// The most one call to the web engine may take (opening a page, reading it): one that stops
  /// answering would otherwise hold up the extension's call, and its whole search, for good.
  final Duration answerWithin;

  /// Checks out of sight take turns, the last asked for first: each takes one or two of a phone's
  /// cores, and with more at once they take several times as long and some never end.
  final _turns = Pool(2, newestFirst: true);

  /// How long a site whose check asked for a person isn't tried out of sight again: it would only
  /// ask again, at the cost of a web page and the wait for it.
  final Duration personFor;
  final DateTime Function() _now;
  final _askedForPerson = <String, DateTime>{};

  bool _wantsPerson(String host) {
    final at = _askedForPerson[host];
    return at != null && _now().difference(at) < personFor;
  }

  /// The longest `host.browser.run` answer, in characters: as much as an extension may fetch.
  final int maxAnswer;
  BrowserChecks(this.pages,
      {this.tries = const [Duration(seconds: 30), Duration(seconds: 20)],
      this.retryPause = const Duration(seconds: 3),
      this.checkEvery = const Duration(milliseconds: 500),
      this.runEvery = const Duration(milliseconds: 250),
      this.answerWithin = const Duration(seconds: 15),
      this.personFor = const Duration(minutes: 30),
      DateTime Function()? now,
      this.maxAnswer = 16 << 20})
      : _now = now ?? DateTime.now;

  HiddenPage _hidden({bool check = false, String cookie = '', String owner = '', bool plain = false}) =>
      _Answering(pages.hidden(check: check, cookie: cookie, owner: owner, plain: plain), answerWithin);

  Future<void> _look() => _within('look', pages.look(), answerWithin, () {});

  /// [host]'s check, if it still waits its turn, is next.
  void hurry(String host) => _turns.hurry(host);

  /// Tries the check in a page the user doesn't see, like Mihon: most checks only want a real
  /// browser to run their script. Done once a check cookie is newly set, or, with [cookies]
  /// empty (a check Hon ran into itself), once the page loads with no challenge, since sites
  /// often let browsers straight through. Null once it asks for a person ([wantsPerson]), or
  /// after [timeout].
  Future<BrowserCheckPass?> hidden(Uri url,
      {List<String> cookies = const [], Duration timeout = const Duration(seconds: 30), void Function()? sawChallenge, void Function()? wantsPerson, bool plain = false}) async {
    final needed = cookies.isEmpty ? passCookies : cookies;
    final page = _hidden(check: true, plain: plain);
    // Apple pages share the app's cookies, and an Android one keeps its process's, so an old one isn't a pass.
    final before = {for (final c in await page.cookies(url)) c.name: c.value};
    await page.open(url, null);
    final done = Completer<BrowserCheckPass?>();
    var sawCheck = false;
    var latest = const <PageCookie>[];
    AwakeTimer? settled;
    void finish(List<PageCookie>? now) {
      if (done.isCompleted) return;
      done.complete(now == null
          ? null
          : page.userAgent().then((ua) => ua == null || ua.isEmpty
              ? null
              : (cookies: [for (final c in now) if (c.name.isNotEmpty) jarCookie(c, url.host, secure: !url.isScheme('http'))], userAgent: ua)));
    }

    final until = Awake.timer(timeout, () => finish(null));
    final watching = _seen(page, hiddenCheckJs, url, checkEvery).listen((seen) {
      latest = seen.cookies;
      final state = readPageState(seen.value);
      if ((state == 'check' || state == 'person') && !sawCheck) {
        sawCheck = true;
        sawChallenge?.call();
      }
      settled?.cancel();
      if (seen.cookies.any((c) => needed.contains(c.name) && before[c.name] != c.value)) return finish(seen.cookies);
      if (state == 'person') {
        wantsPerson?.call();
        return finish(null);
      }
      // A page that stays a page, with no challenge coming up on it.
      if (cookies.isEmpty && !sawCheck && state == 'page') settled = Awake.timer(checkEvery * 2, () => finish(latest));
    }, onError: (Object e, StackTrace s) {
      if (!done.isCompleted) done.completeError(e, s);
    });
    try {
      return await done.future;
    } finally {
      until.cancel();
      settled?.cancel();
      unawaited(watching.cancel());
      await page.close();
    }
  }

  Stream<PageSeen> _seen(HiddenPage page, String js, Uri? url, Duration every) => page.watch(js, url, every) ?? _asking(page, js, url, every);

  /// Out of sight first, then on screen if it wants a person and [openWhenNeeded]. Otherwise it
  /// fails and the user can open it from the error, which asks with [show]. A site that asked for
  /// a person isn't tried out of sight for [personFor], or until they passed it. The time on screen
  /// goes through [onScreen]. [person]: only a person passes it, so there's nothing to try first.
  Future<BrowserCheckPass?> pass(String name, Uri url, List<String> cookies,
      {required bool show, required bool openWhenNeeded, bool person = false, bool plain = false, OnScreen? onScreen}) async {
    await _look();
    if (pages.missing case final missing?) {
      throw StateError('${tr("{host} asks to check the browser first, and Hon can't show it here", {'host': url.host})}: $missing. '
          '${tr("Or open the site in your browser and paste its cookies on the extension's page")}');
    }
    if (!show) {
      var challenged = false, asked = person || _wantsPerson(url.host);
      for (final (i, time) in tries.indexed) {
        if (challenged || asked) break;
        if (i > 0) await Future<void>.delayed(retryPause);
        try {
          final pass = await _turns.run(() async {
            // Another call for this site may have found out while this one waited its turn.
            if (asked = _wantsPerson(url.host)) return null;
            return hidden(url, cookies: cookies, timeout: time, sawChallenge: () => challenged = true, wantsPerson: () {
              asked = true;
              _askedForPerson[url.host] = _now();
            }, plain: plain);
          }, apart: {url.host});
          if (pass != null) return pass;
        } catch (_) {
          // Same as not passing.
        }
      }
      if (!openWhenNeeded) {
        throw StateError(asked
            ? tr('{host} wants a person to pass its browser check. Open it to answer it', {'host': url.host})
            : tr("{host}'s browser check didn't finish. Try again, or open it to pass it yourself", {'host': url.host}));
      }
    }
    Future<BrowserCheckPass?> shown() async {
      final pass = await pages.showCheck(name: name, url: url, cookies: cookies, plain: plain);
      if (pass != null) _askedForPerson.remove(url.host);
      return pass;
    }

    return onScreen == null ? shown() : onScreen(shown);
  }

  /// `host.browser.run`: opens the page out of sight and evaluates the expression until it gives
  /// a value, returned as JSON text. Desktop and Android pages have their own profile and start with [cookie]
  /// (a `Cookie` header); on Apple devices they share the app's cookies. [owner]: as for [WebPages.hidden].
  Future<String?> run(BrowserRun run, {String cookie = '', String owner = '', bool plain = false}) async {
    await _look();
    if (pages.missing case final missing?) throw StateError('${tr('{host} needs a web page to run in', {'host': run.url.host})}: $missing');
    final js = '(function(){try{var v=(${run.expression});'
        'return v===undefined||v===null?null:JSON.stringify(v);}catch(e){return null;}})()';
    final page = _hidden(cookie: cookie, owner: owner, plain: plain);
    await page.open(run.url, run.html);
    final done = Completer<String?>();
    final until = Awake.timer(run.timeout, () {
      if (!done.isCompleted) done.complete(null);
    });
    final watching = _seen(page, js, null, runEvery).listen((seen) {
      final v = seen.value;
      if (v == null || done.isCompleted) return;
      if (v.length > maxAnswer) {
        return done.completeError(StateError(tr("{host}'s page gave an answer over {mb} MB", {'host': run.url.host, 'mb': '${maxAnswer >> 20}'})));
      }
      // Only JSON goes to the extension: WebKit on iOS can hand back the page's HTML here.
      try {
        jsonDecode(v);
        done.complete(v);
      } on FormatException {
        debugPrint('browser.run ${run.url.host}: not JSON, still waiting (${v.length > 80 ? '${v.substring(0, 80)}…' : v})');
      }
    }, onError: (Object e, StackTrace s) {
      if (!done.isCompleted) done.completeError(e, s);
    });
    try {
      return await done.future;
    } finally {
      until.cancel();
      unawaited(watching.cancel());
      await page.close();
    }
  }
}

/// [page] asked every [every], reporting only what changed. Stops asking once nobody listens.
Stream<PageSeen> _asking(HiddenPage page, String js, Uri? url, Duration every) {
  var stopped = false;
  late final StreamController<PageSeen> out;
  Future<void> ask() async {
    PageSeen? last;
    try {
      while (!stopped) {
        await Future<void>.delayed(every);
        if (stopped) return;
        final cookies = url == null ? const <PageCookie>[] : await page.cookies(url);
        if (stopped) return;
        final value = await page.eval(js);
        if (stopped) return;
        final now = (value: value, cookies: cookies);
        if (last == null || !_same(last, now)) out.add(last = now);
      }
    } catch (e, s) {
      if (!stopped) out.addError(e, s);
    }
  }

  out = StreamController<PageSeen>(onListen: () => unawaited(ask()), onCancel: () => stopped = true);
  return out.stream;
}

bool _same(PageSeen a, PageSeen b) => a.value == b.value && listEquals(a.cookies, b.cookies);

/// [page] with every call given at most [limit], so a page that stops answering fails the call
/// instead of holding up whoever waits on it. One that opens too late is closed when it does.
class _Answering implements HiddenPage {
  _Answering(this.page, this.limit);
  final HiddenPage page;
  final Duration limit;
  var _gone = false;

  @override
  Future<void> open(Uri url, String? html) {
    final opening = page.open(url, html);
    return _within('open', opening, limit, () {
      _gone = true;
      unawaited(opening.then((_) => page.close(), onError: (Object _) {}));
    });
  }

  @override
  Future<String?> eval(String js) => _within('eval', page.eval(js), limit);

  @override
  Future<void> close() async {
    if (_gone) return;
    _gone = true;
    // Best effort: a page that never closes can't hold up the caller.
    await _within('close', page.close(), limit).catchError((Object _) {}, test: (e) => e is TimeoutException);
  }

  @override
  Future<List<PageCookie>> cookies(Uri url) => _within('cookies', page.cookies(url), limit);

  @override
  Future<String?> userAgent() => _within('userAgent', page.userAgent(), limit);

  @override
  Stream<PageSeen>? watch(String js, Uri? url, Duration every) => page.watch(js, url, every);
}

/// [call] names it in Hon Test's telemetry when it took a second or more, or never answered.
Future<T> _within<T>(String call, Future<T> f, Duration limit, [void Function()? onLate]) {
  final took = Stopwatch()..start();
  return Awake.within(f, limit, onTimeout: () {
    Telemetry.log('page', {'call': call, 'ms': took.elapsedMilliseconds, 'error': 'no answer', 'running': Telemetry.running()});
    onLate?.call();
    throw TimeoutException(tr('The web page stopped answering'), limit);
  }).whenComplete(() {
    if (took.elapsed >= const Duration(seconds: 1) && took.elapsed < limit) Telemetry.log('page', {'call': call, 'ms': took.elapsedMilliseconds, 'running': Telemetry.running()});
  });
}
