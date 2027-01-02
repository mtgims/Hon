import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:qjs/qjs.dart';

import 'awake.dart';
import 'credentials.dart';
import 'home.dart';
import 'limits.dart';
import 'net.dart';
import 'repo.dart' show isSemVer;
import 'steps.dart';
import 'storage.dart';

/// [code] is one of the constants below, or whatever the script passed to
/// `host.error(code, message)` (`login`, say).
class ExtensionException implements Exception {
  final String code;
  final String message;

  final String? details;
  ExtensionException(this.code, this.message, {this.details});

  static const script = 'script', timeout = 'timeout', stopped = 'stopped', outOfMemory = 'outOfMemory', load = 'load';

  @override
  String toString() => message;
}

/// Cookies a passed check left, and the browser's User-Agent, which the site ties them to.
typedef BrowserCheckPass = ({List<Map<String, Object?>> cookies, String userAgent});

/// Open [url] in a hidden page (or [html] as if served from it) and evaluate [expression]
/// until it isn't null, for at most [timeout]. The answer is that value as JSON text.
typedef BrowserRun = ({Uri url, String? html, String expression, Duration timeout});

class SelfTestResult {
  final String name;
  final ExtensionException? error;
  final Duration took;
  SelfTestResult(this.name, this.error, this.took);

  bool get passed => error == null;
}

/// Outlives engines; each extension only sees its own keys. Memory only.
class ExtensionCache {
  final int maxEntries;
  final _m = <String, ({Object? value, DateTime expires})>{};
  ExtensionCache({this.maxEntries = 2000});

  Object? get(String key) {
    final hit = _m[key];
    if (hit == null) return null;
    if (hit.expires.isBefore(DateTime.now())) {
      _m.remove(key);
      return null;
    }
    return hit.value;
  }

  void set(String key, Object? value, Duration ttl) {
    _m.remove(key);
    _m[key] = (value: value, expires: DateTime.now().add(ttl));
    if (_m.length > maxEntries) _m.remove(_m.keys.first);
  }
}

/// `host` as JS sees it, loaded before the extension's code.
const _hostJs = r'''
(function () {
  var op = __qjs.op;
  function error(code, message) {
    var e = new Error(String(message === undefined ? code : message));
    e.code = String(code);
    return e;
  }
  function Response(r) {
    this.status = r.status;
    this.ok = r.status >= 200 && r.status < 300;
    this.url = r.url;
    this.headers = r.headers;
    this.page = r.page;
  }
  Response.prototype.text = function () { return op('body', [this.page]); };
  Response.prototype.json = function () { return op('json', [this.page]); };
  Response.prototype.bytes = function (output) { return op('bytes', [this.page, output || 'bytes']); };
  Response.prototype.select = function (selector, fields) { return host.select(this, selector, fields); };
  function target(t) { return t instanceof Response ? t.page : t; }
  globalThis.host = {
    settings: {},
    fetch: function (url, options) {
      options = options || {};
      return op('fetch', [String(url), options]).then(function (r) {
        // Cloudflare and the like: the app may pass it in a browser, then retry once.
        if (!r.check || options.browserCheck === false) return new Response(r);
        return op('browserCheck', [r.checkAt || r.url, []]).then(function (passed) {
          return op('checkPassed', [r.url, passed.cookies, passed.userAgent]);
        }).then(function () {
          return op('fetch', [String(url), options]);
        }).then(function (again) {
          if (again.check) throw error('browserCheck', 'The site still asks to check the browser after it was passed');
          return new Response(again);
        });
      });
    },
    browser: {
      run: function (options) {
        return op('browserRun', [options || {}]).then(function (json) { return json == null ? null : JSON.parse(json); });
      },
      check: function (url, options) {
        var names = (options && options.cookies) || [];
        return op('browserCheck', [String(url), names, !!(options && options.person)]).then(function (passed) {
          return op('checkPassed', [String(url), passed.cookies, passed.userAgent]);
        });
      },
    },
    select: function (from, selector, fields) {
      return op('select', fields ? [target(from), String(selector), fields] : [target(from), String(selector)]);
    },
    cache: {
      get: function (key) { return op('cacheGet', [String(key)]); },
      set: function (key, value, seconds) { return op('cacheSet', [String(key), value === undefined ? null : value, seconds || 600]); },
    },
    files: {
      read: function (path, output) { return op('filesRead', [String(path), output || 'utf8']); },
      list: function () { return op('filesList', []); },
    },
    storage: {
      get: function (key) { return op('storageGet', [String(key)]); },
      set: function (key, value) { return op('storageSet', [String(key), value === undefined ? null : value]); },
      remove: function (key) { return op('storageSet', [String(key), null]); },
      keys: function () { return op('storageKeys', []); },
    },
    cookies: {
      get: function (url) { return op('cookieGet', [String(url)]); },
      set: function (url, cookie) { return op('cookieSet', [String(url), cookie]); },
      clear: function (url) { return op('cookieClear', url === undefined ? [] : [String(url)]); },
    },
    sleep: function (ms) { return op('sleep', [ms]); },
    crypto: {
      digest: function (algorithm, data, output) { return op('cryptoDigest', [{ algorithm: algorithm, data: data, output: output }]); },
      hmac: function (algorithm, key, data, output) { return op('cryptoHmac', [{ algorithm: algorithm, key: key, data: data, output: output }]); },
      pbkdf2: function (options) { return op('cryptoPbkdf2', [options]); },
      encrypt: function (options) { return op('cryptoEncrypt', [options]); },
      decrypt: function (options) { return op('cryptoDecrypt', [options]); },
      encode: function (data, output) { return op('cryptoEncode', [{ data: data, output: output }]); },
      random: function (length, output) { return op('cryptoRandom', [{ length: length, output: output }]); },
      inflate: function (data, format, output) { return op('cryptoInflate', [{ data: data, format: format, output: output }]); },
    },
    log: __qjs.log,
    error: error,
  };
  globalThis.__methods = function () {
    var out = [], seen = {};
    for (var o = extension; o && o !== Object.prototype; o = Object.getPrototypeOf(o)) {
      Object.getOwnPropertyNames(o).forEach(function (k) {
        if (!seen[k] && k !== 'constructor' && typeof extension[k] === 'function') { seen[k] = 1; out.push(k); }
      });
    }
    return out;
  };
  globalThis.__selfTest = {
    names: function () {
      var t = typeof extension === 'object' && extension !== null ? extension.tests : null;
      return t && typeof t === 'object' ? Object.keys(t).filter(function (k) { return typeof t[k] === 'function'; }) : [];
    },
    run: function (name) { return Promise.resolve(extension.tests[name].call(extension)).then(function () { return null; }); },
  };
})();
''';

final _idPattern = RegExp(r'^[a-z0-9][a-z0-9._-]{1,99}$');
final _hostPattern = RegExp(r'^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*$');
final _methodPattern = RegExp(r'^[A-Za-z_$][\w$]*$');

/// Engines with no call running, oldest first. Past [max], the one idle the longest stops at once
/// instead of after its idle timeout: a search of every source would otherwise keep every
/// engine up together, which phones with little memory can't hold.
class IdleEngines {
  final int max;
  final _idle = <Extension>{};
  IdleEngines({this.max = 8});

  /// Shared by every extension made without its own.
  static final shared = IdleEngines();

  void _rest(Extension e) {
    _idle.add(e);
    while (_idle.length > max) {
      final oldest = _idle.first;
      _idle.remove(oldest);
      unawaited(oldest.shutdown());
    }
  }

  void _busy(Extension e) => _idle.remove(e);
}

/// A JavaScript file that sets a global `extension`. The engine starts on the first call and
/// stops after [idleTimeout] without one, or sooner when [idleEngines] has too many waiting, so
/// unused extensions cost nothing.
class _Running {
  bool abandoned = false;
}

/// Runs [wait], time a person spends on a check page, without counting it against any call.
typedef OnScreen = Future<T> Function<T>(Future<T> Function() wait);

Duration _seconds(Duration d) => Duration(seconds: d.inSeconds);

String _time(Duration d) => d >= const Duration(minutes: 2) && d.inSeconds % 60 == 0
    ? '${d.inMinutes} min'
    : '${d.inMilliseconds % 1000 == 0 ? d.inSeconds : d.inMilliseconds / 1000} s';

/// What an engine runs: the script, and the package's data files by path under `files/`, for
/// `host.files`.
typedef ExtensionCode = ({String code, Map<String, Uint8List> files});

class Extension {
  final Future<ExtensionCode> Function() _load;

  /// Kept for the next starts, a search has hundreds: in UTF-8, half a string's size.
  ({Uint8List code, Map<String, Uint8List> files})? _code;
  final Map<String, Object?> manifest;
  final ExtensionCache cache;
  final NetConfig net;
  final JsLimits limits;
  /// The most a call may work. Waits that end by themselves (a rate limit, a check in a page
  /// nobody sees) don't count against it.
  final Duration callTimeout;

  /// The most a call may take, those waits included. Only time a person spends on a check page
  /// is left out.
  final Duration callCeiling;
  final Duration idleTimeout;
  final IdleEngines idleEngines;
  final void Function(String line)? onLog;

  /// Gets the whole jar on every change. It holds sign-ins, so store it with credentials.
  final void Function(List<Map<String, Object?>> cookies)? onCookies;

  /// Passes a browser check for [url], usually in a real browser, and returns what it left, or
  /// null. [cookies] names the cookies that mean it passed, for `host.browser.check`; empty for
  /// Cloudflare and DDoS-Guard. Without this, those requests fail with `browserCheck`. Whatever
  /// waits on a person (a check page on screen) goes through [onScreen]; the rest must end by
  /// itself.
  final Future<BrowserCheckPass?> Function(Uri url, List<String> cookies, OnScreen onScreen, {required bool person})? onBrowserCheck;

  /// Told when one more request waits on [host]'s check, already asked for.
  final void Function(String host)? onCheckAgain;

  /// Runs `host.browser.run` and returns the JSON text of its value, or null if none came in
  /// time. Without this the call fails with `browser`.
  final Future<String?> Function(BrowserRun run)? onBrowserRun;

  /// Gets [agents] whenever a passed check adds one.
  final void Function(Map<String, String> agents)? onAgents;

  /// Told when a request to [host] met a browser check: [passAge] is how long ago the pass it
  /// carried was earned (null without one, or when that isn't known), [agent] the User-Agent sent.
  final void Function(String host, {required bool hadPass, Duration? passAge, required String agent})? onChallenge;

  /// Unusual answers this extension's requests met, by kind: `refused` (401, 403, 451),
  /// `blocked` (Cloudflare's page for a network the site refuses),
  /// `limited` (429), `challenged` (a browser check), `unavailable` (5xx), `timeouts`,
  /// `unreachable`, and `elsewhere` (redirected off its hosts). Counted, never notified.
  final netTrouble = <String, int>{};

  /// What this extension waited on lately, for a call that failed or took long.
  final steps = Steps();

  /// The running engine's open steps, by its own ids.
  final _workerSteps = <int, int>{};
  Map<String, String> _agents;
  final _checks = <String, Future<BrowserCheckPass>>{};

  /// Check pages a person is on right now: no call's time runs meanwhile. A script's requests
  /// don't say which call made them, so this holds for all of them.
  int _userWaits = 0;

  /// Checks being passed out of sight, and requests held back by a rate limit or Retry-After:
  /// they don't count against [callTimeout], only against [callCeiling].
  int _checkWaits = 0, _slotWaits = 0;

  Future<T> _onScreen<T>(Future<T> Function() wait) async {
    _userWaits++;
    try {
      return await wait();
    } finally {
      _userWaits--;
    }
  }
  final ExtensionStorage storage;
  Map<String, Object?> _settings;
  Map<String, String> _secrets;
  CookieJar _jar;
  final String _nonce = Credentials.newNonce();
  Map<String, Object?>? _stored;
  final _storedSizes = <String, int>{};
  Future<void>? _loadingStore;

  JsWorker? _worker;
  int _gen = 0;

  /// The manifest's rate limits and the sites' Retry-After, for this extension's requests and
  /// the app's requests for it alike.
  late final SiteLimits siteLimits =
      SiteLimits([...rateLimitsOf(manifest), ...net.rateLimits], signedIn: () => signedIn, enabled: net.rateLimited);
  ReceivePort? _slotPort;
  SendPort? _workerPort;

  /// How long requests are held back by rate limits, until the last one waiting may start.
  Duration get waiting {
    final w = siteLimits.waitingUntil?.difference(DateTime.now());
    return w == null || w.isNegative ? Duration.zero : w;
  }

  /// Until when a site asked for no requests, when that's longer than any request waits.
  DateTime? get asksToWaitUntil {
    final soon = DateTime.now().add(SiteLimits.patience);
    final long = [for (final t in siteLimits.blocked.values) if (t.isAfter(soon)) t];
    return long.isEmpty ? null : long.reduce((a, b) => a.isAfter(b) ? a : b);
  }

  /// [SiteLimits.held].
  Duration get heldBack => siteLimits.held;

  final _onCheck = <void Function()>[];

  /// Calls [f] each time a browser check starts, and at once if one is under way. Returns what
  /// takes it back.
  void Function() onCheck(void Function() f) {
    _onCheck.add(f);
    if (_checkWaits > 0) f();
    return () => _onCheck.remove(f);
  }

  /// Completes when the app may send its own request to [u] (a page image, a cover, a download),
  /// counted against limits marked `images` and held back by Retry-After. [later] for what nobody
  /// is looking at yet. Fails with [SlotDropped] once [wanted] turns false, and with [SiteWait]
  /// while the host asked for a long wait.
  Future<void> slot(Uri u, {bool later = false, bool Function()? wanted}) =>
      siteLimits.slot(u, app: true, later: later, wanted: wanted);

  /// A Retry-After the app got from [host]: this extension's requests wait for it too.
  void retryAfter(String host, Duration wait) {
    siteLimits.retryAfter(host, wait);
    _workerPort?.send(['block', host.toLowerCase(), DateTime.now().add(wait).millisecondsSinceEpoch]);
  }

  SendPort _slots() {
    final port = _slotPort ??= ReceivePort()
      ..listen((m) {
        if (m is! List) return;
        switch (m) {
          case ['hello', final SendPort worker]:
            _workerPort = worker;
          case ['slot', final int id, final String url, final SendPort worker]:
            _slotWaits++;
            final u = Uri.parse(url), step = steps.begin('rate limit', u.host);
            siteLimits.slot(u, owner: worker).then((_) {
              steps.end(step);
              worker.send([id, null]);
            }, onError: (Object e) {
              steps.end(step, 'dropped');
              worker.send([id, e is SiteWait ? ['wait', '$e'] : 'dropped']);
            }).whenComplete(() => _slotWaits--);
          case ['blocked', final String host, final int ms]:
            siteLimits.retryAfter(host, Duration(milliseconds: ms));
        }
      });
    return port.sendPort;
  }

  /// Where to run its engine, asked at each start; null, or a home that's lost, is beside the
  /// app's isolate.
  final Future<ExtensionHome?> Function()? home;

  /// Reads the long answers of its calls ([JsWorker.spawn]).
  final JsAnswerReader? readLong;

  Future<JsWorker>? _starting;
  Timer? _idle;
  int _inFlight = 0;
  bool _disposed = false;

  /// Give the script as [code] (with [files]), or as [load], which is called when the engine
  /// first starts, so an extension nobody calls is never read. A [load] that throws fails that
  /// call and is tried again on the next.
  Extension({
    String? code,
    Map<String, Uint8List> files = const {},
    Future<ExtensionCode> Function()? load,
    required this.manifest,
    required this.cache,
    Map<String, Object?> settings = const {},
    Map<String, String> secrets = const {},
    List<Map<String, Object?>> cookies = const [],
    ExtensionStorage? storage,
    this.net = const NetConfig(),
    this.home,
    this.readLong,
    this.limits = const JsLimits(),
    this.callTimeout = const Duration(seconds: 60),
    this.callCeiling = const Duration(minutes: 10),
    this.idleTimeout = const Duration(minutes: 2),
    IdleEngines? idleEngines,
    this.onLog,
    this.onCookies,
    this.onBrowserCheck,
    this.onCheckAgain,
    this.onBrowserRun,
    this.onAgents,
    this.onChallenge,
    Map<String, String> agents = const {},
  })  : assert((code == null) != (load == null), 'code or load, not both'),
        _code = code == null ? null : (code: utf8.encode(code), files: files),
        _load = load ?? (() => throw StateError('no code')),
        idleEngines = idleEngines ?? IdleEngines.shared,
        _agents = {...agents},
        _settings = settings,
        _secrets = secrets,
        _jar = CookieJar.fromJson(cookies),
        storage = storage ?? MemoryStorage();

  String get id => manifest['id'] as String;
  String get name => '${manifest['name'] ?? id}';
  bool get running => _worker != null;

  /// Hosts (and subdomains) that may get secrets and sign-in cookies, over HTTPS only.
  List<String> get hosts => hostsOf(manifest);

  /// Every host `host.fetch` may reach: [hosts] plus `fetchHosts`, which never get secrets.
  List<String> get reach => reachOf(manifest);

  /// Their values live in [secrets], never in [settings].
  List<String> get secretKeys => secretKeysOf(manifest);

  List<String> get loginCookies => [for (final c in ((manifest['login'] as Map?)?['cookies'] as List?) ?? const []) '$c'];

  /// Password settings that make up the sign-in, like an API key.
  List<String> get loginSecrets => [for (final c in ((manifest['login'] as Map?)?['secrets'] as List?) ?? const []) '$c'];

  /// With manifest defaults filled in, without password settings.
  Map<String, Object?> get settings {
    final secret = secretKeys.toSet();
    return {
      for (final s in (manifest['settings'] as List?) ?? const [])
        if (s is Map && s['key'] is String && s.containsKey('default') && !secret.contains(s['key'])) s['key'] as String: s['default'],
      for (final e in _settings.entries)
        if (!secret.contains(e.key)) e.key: e.value,
    };
  }

  /// Stops a running engine, so it applies from the next call.
  set settings(Map<String, Object?> value) {
    _settings = value;
    _restart();
  }

  /// Scripts only see placeholders, filled in on HTTPS requests to [hosts].
  Map<String, String> get secrets => {..._secrets};

  set secrets(Map<String, String> value) {
    _secrets = value;
    _restart();
  }

  List<Map<String, Object?>> get cookies => _jar.toJson();

  /// User-Agents of the browsers that passed checks, by host. Requests there use them so the
  /// clearance cookie stays valid.
  Map<String, String> get agents => {..._agents};

  /// For requests the app makes itself, when a check there set one.
  String? agentFor(Uri uri) {
    final h = uri.host.toLowerCase();
    for (final e in _agents.entries) {
      if (h == e.key || h.endsWith('.${e.key}')) return e.value;
    }
    return null;
  }

  /// Every `login.secrets` setting filled in, or every `login.cookies` cookie set for one of [hosts].
  bool get signedIn {
    final keys = loginSecrets;
    if (keys.isNotEmpty && keys.every((k) => (_secrets[k] ?? '').isNotEmpty)) return true;
    final names = loginCookies;
    if (names.isEmpty) return false;
    final creds = _credentials();
    final present = {for (final c in _jar.all) if (creds.isLoginCookie(c.name, c.domain)) c.name};
    return names.every(present.contains);
  }

  /// Adds cookies as if [url] set them, each `{name, value, domain?, path?, secure?, expires?
  /// (ms since epoch), maxAge? (s)}`, as from a web sign-in or a pasted cookie. Throws
  /// [FormatException] for one [url] couldn't set. Restarts the engine.
  void addCookies(String url, List<Map<String, Object?>> cookies) {
    final uri = Uri.parse(url);
    var changed = false;
    for (final c in cookies) {
      changed = _jar.put(uri, c) || changed;
    }
    if (changed) _cookiesChanged();
  }

  /// All cookies, or the ones a request to [url] would carry.
  void clearCookies([String? url]) {
    if (_jar.clear(url == null ? null : Uri.parse(url))) _cookiesChanged();
  }

  /// User-Agent for [host] and its subdomains, as a passed check sets it; empty forgets it.
  void setAgent(String host, String userAgent) {
    final h = host.toLowerCase(), ua = userAgent.trim();
    if (ua.contains('\n') || ua.contains('\r')) throw const FormatException('A User-Agent is one line');
    if (ua.isEmpty ? _agents.remove(h) == null : _agents[h] == ua) return;
    if (ua.isNotEmpty) _agents[h] = ua;
    _restart();
    onAgents?.call({..._agents});
  }

  void _cookiesChanged() {
    _restart();
    onCookies?.call(_jar.toJson());
  }

  void _restart() {
    _gen++;
    unawaited(shutdown());
  }

  /// `extension[method](...args)`, returning its JSON result. Once [cancel] completes the call
  /// fails with `stopped` at once; its script stops as soon as no call that's still wanted runs.
  Future<Object?> call(String method, [List<Object?> args = const [], Future<void>? cancel]) async {
    if (!_methodPattern.hasMatch(method)) throw ArgumentError.value(method, 'method');
    return _run('extension.$method', args, cancel);
  }

  /// Calls whose script is still running, each with whether anyone still waits for it.
  final _running = <_Running>{};

  Future<Object?> _run(String path, List<Object?> args, [Future<void>? cancel]) async {
    _idle?.cancel();
    idleEngines._busy(this);
    _inFlight++;
    try {
      final w = await _start();
      return await _timed(w.call(path, args), path, cancel);
    } on JsException catch (e) {
      throw _wrap(e);
    } finally {
      _inFlight--;
      _scheduleIdle();
    }
  }

  /// Gives up a call past [callTimeout] or [callCeiling]. A call that timed out or was
  /// cancelled is given up at once.
  Future<Object?> _timed(Future<Object?> call, String path, Future<void>? cancel) {
    final c = Completer<Object?>();
    final running = _Running();
    _running.add(running);
    void giveUp(Exception e) {
      if (c.isCompleted) return;
      running.abandoned = true;
      c.completeError(e);
      _stopAbandoned();
    }

    var used = Duration.zero, all = Duration.zero;
    const tick = Duration(milliseconds: 250);
    late final AwakeTimer timer;
    timer = Awake.periodic(tick, () {
      if (_userWaits > 0) return;
      all += tick;
      if (_checkWaits == 0 && _slotWaits == 0) used += tick;
      final limit = used >= callTimeout ? callTimeout : (all >= callCeiling ? callCeiling : null);
      if (limit != null) {
        timer.cancel();
        final w = steps.longestOpen;
        final waiting = w == null ? '' : ', waiting on ${w.what} for ${_time(_seconds(steps.now - w.start))}';
        giveUp(ExtensionException(ExtensionException.timeout, 'The extension took too long$waiting',
            details: '$path took longer than ${_time(limit)}$waiting'));
      }
    });
    cancel?.then((_) => giveUp(JsException(JsStatus.stopped, '$path was stopped')));
    call.then((v) {
      if (!c.isCompleted) c.complete(v);
    }, onError: (Object e, StackTrace st) {
      if (!c.isCompleted) c.completeError(e, st);
    }).whenComplete(() {
      timer.cancel();
      _running.remove(running);
      _stopAbandoned();
    });
    return c.future;
  }

  /// A script can't drop one of its calls and keep the others, so it is stopped (and starts
  /// again, the same code) only once every call it is running is one nobody waits for.
  void _stopAbandoned() {
    if (_running.isEmpty || _running.any((r) => !r.abandoned)) return;
    _worker?.stop();
    if (_workerPort case final p?) siteLimits.drop(p);
  }

  /// Including inherited ones.
  Future<Set<String>> methods() async => {for (final m in await _run('__methods', const []) as List) '$m'};

  /// For requests the app makes itself (images): what a browser would send from this jar, with
  /// sign-in cookies over HTTPS only.
  String cookieHeader(Uri uri) => _jar.hasFor(uri.host) ? [for (final c in _sent(uri, _credentials())) '${c.name}=${c.value}'].join('; ') : '';

  /// Whether [cookieHeader] for [uri] carries a sign-in cookie (`login.cookies`).
  bool sendsSignIn(Uri uri) {
    final creds = _credentials();
    return _sent(uri, creds).any((c) => creds.isLoginCookie(c.name, c.domain));
  }

  Iterable<({String name, String value, String domain})> _sent(Uri uri, Credentials creds) => [
        for (final c in _jar.matching(uri))
          if (!creds.mentions(c.value) && (uri.isScheme('https') || !creds.isLoginCookie(c.name, c.domain))) (name: c.name, value: c.value, domain: c.domain),
      ];

  /// Runs the extension's `tests` in order (all, or [only]); a test passes unless it throws.
  /// They usually hit the live site, so only run them when the user asks.
  Future<List<SelfTestResult>> selfTest({Iterable<String>? only}) async {
    final names = [for (final n in (await _run('__selfTest.names', const []) as List)) '$n'];
    final results = <SelfTestResult>[];
    for (final name in names.where((n) => only == null || only.contains(n))) {
      final sw = Stopwatch()..start();
      try {
        await _run('__selfTest.run', [name]);
        results.add(SelfTestResult(name, null, sw.elapsed));
      } on ExtensionException catch (e) {
        results.add(SelfTestResult(name, e, sw.elapsed));
      }
    }
    return results;
  }

  /// Interrupts every running call; the engine stays up.
  void stop() => _worker?.stop();

  /// The next call starts a fresh engine.
  Future<void> shutdown() async {
    _idle?.cancel();
    idleEngines._busy(this);
    JsWorker? w = _worker;
    if (w == null && _starting != null) {
      try {
        w = await _starting;
      } catch (_) {}
    }
    _worker = null;
    _starting = null;
    // Its waiting requests went with it.
    if (_workerPort case final p?) siteLimits.drop(p);
    _workerPort = null;
    _dropWorkerSteps();
    await w?.dispose();
  }

  Future<void> dispose() async {
    _disposed = true;
    await shutdown();
    siteLimits.close();
    _slotPort?.close();
  }

  Future<JsWorker> _start() {
    if (_disposed) throw StateError('Extension disposed');
    final w = _worker;
    if (w != null && !w.closed) return Future.value(w);
    final starting = _starting;
    if (starting != null) return starting;
    final gen = ++_gen;
    return _starting = (_code != null ? Future.value(_code!) : _load().then((c) => _code = (code: utf8.encode(c.code), files: c.files))).then((c) async => _spawnWith(c, gen, await home?.call())).then((w) {
      _worker = w;
      _starting = null;
      return w;
    }, onError: (Object e) {
      _starting = null;
      throw e;
    });
  }

  Future<JsWorker> _spawnWith(({Uint8List code, Map<String, Uint8List> files}) c, int gen, ExtensionHome? home) {
    if (_disposed) throw StateError('Extension disposed');
    _dropWorkerSteps();
    final creds = _credentials();
    final shown = {
      ...settings,
      for (final (i, k) in secretKeys.indexed) k: (_secrets[k] ?? '').isEmpty ? '' : creds.placeholder(i),
    };
    final setup = NetSetup(net.copyWith(rateLimits: siteLimits.limits), _jar.toJson(), creds,
        agents: _agents,
        reach: reach,
        files: c.files,
        slots: _slots(),
        blocked: {for (final e in siteLimits.blocked.entries) e.key: e.value.millisecondsSinceEpoch});
    return _spawn(c.code, manifest, shown, setup, limits, _host, onLog, home: home, readLong: readLong, onLocal: (m) {
      if (gen != _gen || m is! List) return;
      switch (m.firstOrNull) {
        case 'step':
          _workerStep(m);
        case 'cookies':
          _jar = CookieJar.fromJson(m[1]);
          onCookies?.call(_jar.toJson());
        case 'agents':
          _agents = (m[1] as Map).cast<String, String>();
          onAgents?.call({..._agents});
        case 'net':
          final kind = '${m[1]}';
          netTrouble[kind] = (netTrouble[kind] ?? 0) + 1;
        case 'challenge':
          if (m case [_, final String host, final bool hadPass, final int? age, final String agent]) {
            onChallenge?.call(host, hadPass: hadPass, passAge: age == null ? null : Duration(seconds: age), agent: agent);
          }
      }
    });
  }

  void _workerStep(List<Object?> m) {
    switch (m) {
      case ['step', 'begin', final int id, final String kind, final String host, final int ms]:
        _workerSteps[id] = steps.begin(kind, host, ago: Duration(milliseconds: ms));
      case ['step', 'end', final int id, final String? outcome]:
        if (_workerSteps.remove(id) case final s?) steps.end(s, outcome);
      case ['step', 'done', final String kind, final String host, final int ms, final String outcome]:
        steps.done(kind, host, Duration(milliseconds: ms), outcome);
    }
  }

  void _dropWorkerSteps() {
    for (final s in _workerSteps.values) {
      steps.end(s, 'the engine stopped');
    }
    _workerSteps.clear();
  }

  Credentials _credentials() => Credentials(
      nonce: _nonce,
      hosts: hosts,
      values: [for (final k in secretKeys) _secrets[k] ?? ''],
      loginCookies: loginCookies);

  Future<Object?> _host(String op, List<Object?> args) async {
    switch (op) {
      case 'storageGet':
        return (await _store())['${args[0]}'];
      case 'storageKeys':
        return [...(await _store()).keys];
      case 'storageSet':
        final values = await _store();
        final key = '${args[0]}', value = args.elementAtOrNull(1);
        if (key.isEmpty || key.length > 200) throw JsHostError('badKey', 'Storage keys are 1 to 200 characters');
        final size = value == null ? 0 : key.length + jsonEncode(value).length;
        final total = _storedSizes.values.fold(0, (a, b) => a + b) - (_storedSizes[key] ?? 0) + size;
        if (total > storage.maxBytes) {
          throw JsHostError('storageFull', 'Storage is full (${storage.maxBytes >> 10} KB per extension)');
        }
        if (value == null) {
          if (values.remove(key) == null) return null;
          _storedSizes.remove(key);
        } else {
          values[key] = value;
          _storedSizes[key] = size;
        }
        await storage.write(id, values);
        return null;
      case 'browserRun':
        final o = (args.elementAtOrNull(0) as Map?) ?? const {};
        return steps.run('browser page', Uri.tryParse('${o['url']}')?.host ?? '', () => _browserRun(o));
      case 'browserCheck':
        final names = [for (final n in (args.elementAtOrNull(1) as List?) ?? const []) '$n'];
        final url = names.isEmpty ? Uri.parse('${args[0]}') : _browserUrl(args[0]);
        final who = names.isEmpty ? ' (Cloudflare)' : '';
        final solve = onBrowserCheck;
        if (solve == null) {
          throw JsHostError('browserCheck', '${url.host} asks to check the browser first$who, and this app cannot show one');
        }
        // Several requests can hit the check at once; one browser for all of them.
        if (_checks.containsKey(url.host)) onCheckAgain?.call(url.host);
        final pass = await (_checks[url.host] ??= () async {
          final BrowserCheckPass? p;
          _checkWaits++;
          for (final f in [..._onCheck]) {
            f();
          }
          try {
            p = await steps.run('browser check', url.host, () => solve(url, names, _onScreen, person: args.elementAtOrNull(2) == true));
          } on JsHostError {
            rethrow;
          } catch (e) {
            throw JsHostError('browserCheck', e is StateError ? e.message : '$e');
          } finally {
            _checkWaits--;
          }
          if (p == null) throw JsHostError('browserCheck', '${url.host} asks to check the browser first$who, and the check was not passed');
          return p;
        }()
            .whenComplete(() {
          _checks.remove(url.host);
        }));
        return {'cookies': pass.cookies, 'userAgent': pass.userAgent};
      case 'cacheGet':
        return cache.get('$id\n${args[0]}');
      case 'cacheSet':
        final seconds = ((args.elementAtOrNull(2) as num?) ?? 600).toInt().clamp(1, 7 * 86400);
        cache.set('$id\n${args[0]}', args.elementAtOrNull(1), Duration(seconds: seconds));
        return null;
    }
    throw JsHostError('unknownOp', 'Unknown host call $op');
  }

  Uri _browserUrl(Object? raw) {
    final u = Uri.tryParse('$raw');
    if (u == null || !u.isScheme('https') || u.host.isEmpty) throw JsHostError('badUrl', 'A browser page needs an https link, not $raw');
    if (!Credentials.listed(reach, u.host)) {
      throw JsHostError('hostNotListed', '${u.host} is not one of this extension\'s hosts (${reach.join(', ')})');
    }
    return u;
  }

  Future<String?> _browserRun(Map<Object?, Object?> o) async {
    final url = _browserUrl(o['url']);
    final expression = o['expression'];
    if (expression is! String || expression.trim().isEmpty) throw JsHostError('browser', 'browser.run needs an expression');
    final html = o['html'];
    if (html != null && html is! String) throw JsHostError('browser', 'browser.run: html must be a string');
    final ms = ((o['timeout'] as num?) ?? 20000).toInt().clamp(1000, 50000);
    final run = onBrowserRun;
    if (run == null) throw JsHostError('browser', '${url.host} needs a browser page, and this app cannot open one here');
    try {
      return await run((url: url, html: html as String?, expression: expression, timeout: Duration(milliseconds: ms)));
    } on JsHostError {
      rethrow;
    } catch (e) {
      throw JsHostError('browser', e is StateError ? e.message : '$e');
    }
  }

  Future<Map<String, Object?>> _store() async {
    if (_stored == null) {
      await (_loadingStore ??= () async {
        final values = await storage.read(id);
        _storedSizes
          ..clear()
          ..addAll({for (final e in values.entries) e.key: e.key.length + jsonEncode(e.value).length});
        _stored = values;
      }());
    }
    return _stored!;
  }

  void _scheduleIdle() {
    _idle?.cancel();
    if (_inFlight > 0 || _worker == null) return;
    _idle = Timer(idleTimeout, () => unawaited(shutdown()));
    idleEngines._rest(this);
  }

  static Future<JsWorker> _spawn(Uint8List code, Map<String, Object?> manifest, Map<String, Object?> settings, NetSetup net,
      JsLimits limits, JsHostHandler? host, void Function(String)? onLog, {void Function(Object?)? onLocal, ExtensionHome? home, JsAnswerReader? readLong}) async {
    final config = net.toMessage();
    Future<JsWorker> at(JsHome home) => JsWorker.spawnUtf8(code,
        name: '${manifest['id'] ?? 'extension'}.js',
        setup: [('<host>', _hostJs), ('<settings>', 'host.settings = ${jsonEncode(settings)};')],
        limits: limits,
        host: host,
        home: home,
        localConfig: config,
        onLocalMessage: onLocal,
        readLong: readLong,
        onLog: onLog);
    if (home != null && !home.lost) {
      try {
        return await at(home);
      } on JsHomeLost {
        // Then beside the app's isolate.
      }
    }
    return at(JsHere(NetHost.from(net.config.platform)));
  }

  /// Loads [code] in a throwaway engine and returns its checked manifest.
  static Future<Map<String, Object?>> readManifest(String code) async =>
      checkManifest(await _evalIn(code, 'typeof extension === "object" && extension !== null ? extension.manifest : null', 'extension'));

  /// A theme's checked `theme.manifest`.
  static Future<Map<String, Object?>> readThemeManifest(String code) async =>
      checkThemeManifest(await _evalIn(code, 'typeof theme === "object" && theme !== null ? theme.manifest : null', 'theme'));

  static Future<Object?> _evalIn(String code, String expression, String what) async {
    JsWorker? w;
    try {
      w = await _spawn(utf8.encode(code), const {}, const {}, NetSetup(const NetConfig(), const [], Credentials(nonce: '')),
          const JsLimits(slice: Duration(seconds: 2)), null, null);
      return await w.eval(expression);
    } on JsException catch (e) {
      throw ExtensionException(ExtensionException.load, 'The $what failed to load: ${e.message.split('\n').first}', details: e.message);
    } finally {
      await w?.dispose();
    }
  }

  /// The code of a site on a theme: [themeCode], then `theme.extension(config)` as the extension.
  static String themedCode(String themeCode, Map<String, Object?> config) =>
      '$themeCode\n;var extension = theme.extension(${jsonEncode(config)});\n';

  /// The checked manifest of the site [config] describes on a theme. Its id and version must be
  /// the config's.
  static Future<Map<String, Object?>> readThemedManifest(String themeCode, Map<String, Object?> config) async {
    final m = await readManifest(themedCode(themeCode, config));
    if (m['id'] != config['id'] || m['version'] != config['version']) {
      throw ExtensionException(ExtensionException.load,
          'Not a valid site: the theme made ${m['id']} ${m['version']} of ${config['id']} ${config['version']}');
    }
    return m;
  }

  static const themeFieldTypes = {'text', 'select', 'toggle', 'number'};

  /// Config keys every site has; a theme's own `fields` come on top.
  static const siteKeys = {'id', 'name', 'version', 'site', 'languages'};

  static Map<String, Object?> checkThemeManifest(Object? m) {
    void bad(String why) => throw ExtensionException(ExtensionException.load, 'Not a valid theme: $why');
    if (m is! Map) bad('it sets no theme.manifest');
    final man = (m as Map).cast<String, Object?>();
    if (man['id'] is! String || !_idPattern.hasMatch(man['id'] as String)) bad('manifest.id must be lowercase letters, digits, dots, dashes');
    if (man['name'] is! String || (man['name'] as String).trim().isEmpty) bad('manifest.name is missing');
    if (man['version'] is! String || !isSemVer(man['version'] as String)) bad('manifest.version must be a semantic version like 1.2.3');
    final fields = man['fields'];
    if (fields != null) {
      if (fields is! List) bad('manifest.fields must be a list');
      final keys = <String>{};
      for (final f in fields as List) {
        if (f is! Map || f['key'] is! String || !themeFieldTypes.contains(f['type'])) {
          bad('manifest.fields entries need a key and a type (${themeFieldTypes.join(', ')})');
        }
        final key = (f as Map)['key'] as String;
        if (siteKeys.contains(key) || !keys.add(key)) bad('manifest.fields has $key twice or as a key every site has');
        if (f['type'] == 'select' && (f['options'] is! List || (f['options'] as List).isEmpty)) bad('manifest.fields: $key needs options');
      }
    }
    return man;
  }

  static Map<String, Object?> checkManifest(Object? m) {
    void bad(String why) => throw ExtensionException(ExtensionException.load, 'Not a valid extension: $why');
    if (m is! Map) bad('it sets no extension.manifest');
    final man = (m as Map).cast<String, Object?>();
    final id = man['id'];
    if (id is! String || !_idPattern.hasMatch(id)) bad('manifest.id must be lowercase letters, digits, dots, dashes');
    if (man['name'] is! String || (man['name'] as String).trim().isEmpty) bad('manifest.name is missing');
    if (man['version'] is! String || !isSemVer(man['version'] as String)) {
      bad('manifest.version must be a semantic version like 1.2.3 or 1.2.3-beta.1 (semver.org)');
    }
    final limits = man['rateLimits'];
    if (limits != null && (limits is! List || limits.any((r) => RateLimit.fromJson(r) == null))) {
      bad('manifest.rateLimits entries need host, requests and seconds; path must be a valid regular expression and signedIn true or false');
    }
    for (final key in ['hosts', 'fetchHosts']) {
      final hosts = man[key];
      if (hosts != null && (hosts is! List || hosts.any((h) => h is! String || !_hostPattern.hasMatch(h)))) {
        bad('manifest.$key must be lowercase host names, such as example.com');
      }
    }
    final settings = man['settings'];
    if (settings != null && (settings is! List || settings.any((s) => s is! Map || s['key'] is! String))) {
      bad('every entry of manifest.settings needs a key');
    }
    final login = man['login'];
    if (login != null) {
      if (login is! Map) bad('manifest.login must be an object');
      final cookies = (login as Map)['cookies'], keys = login['secrets'];
      bool names(Object? l) => l is List && l.isNotEmpty && l.every((c) => c is String && c.isNotEmpty);
      if ((cookies != null && !names(cookies)) || (keys != null && !names(keys)) || (cookies == null && keys == null)) {
        bad('manifest.login must name the cookies or the password settings that hold the sign-in');
      }
      final passwords = secretKeysOf(man).toSet();
      if (keys is List && !keys.every(passwords.contains)) bad('manifest.login.secrets must be keys of password settings');
      final url = login['url'];
      if (url != null) {
        final u = url is String ? Uri.tryParse(url) : null;
        final creds = Credentials(nonce: '', hosts: hostsOf(man));
        if (u == null || !creds.allows(u)) bad('manifest.login.url must be an https link to one of manifest.hosts');
      }
    }
    if ((login != null || secretKeysOf(man).isNotEmpty) && hostsOf(man).isEmpty) {
      bad('an extension that signs in or has password settings must list its manifest.hosts');
    }
    return man;
  }

  /// The manifest's rate limits on hosts it lists; one on any other host could only slow down
  /// requests that aren't this extension's.
  static List<RateLimit> rateLimitsOf(Map<String, Object?> manifest) {
    final reach = reachOf(manifest);
    return [
      for (final r in (manifest['rateLimits'] as List?) ?? const [])
        if (RateLimit.fromJson(r) case final l? when reach.isEmpty || Credentials.listed(reach, l.host)) l,
    ];
  }

  static List<String> hostsOf(Map<String, Object?> manifest) => [for (final h in (manifest['hosts'] as List?) ?? const []) '$h'];

  static List<String> reachOf(Map<String, Object?> manifest) =>
      {...hostsOf(manifest), for (final h in (manifest['fetchHosts'] as List?) ?? const []) '$h'}.toList();

  static List<String> secretKeysOf(Map<String, Object?> manifest) => [
        for (final s in (manifest['settings'] as List?) ?? const [])
          if (s is Map && s['type'] == 'password' && s['key'] is String) s['key'] as String,
      ];

  static ExtensionException _wrap(JsException e) {
    final first = e.message.split('\n').first;
    return switch (e.status) {
      JsStatus.timeout => ExtensionException(ExtensionException.timeout, 'The extension took too long'),
      JsStatus.stopped => ExtensionException(ExtensionException.stopped, 'The extension was stopped'),
      JsStatus.outOfMemory => ExtensionException(ExtensionException.outOfMemory, 'The extension ran out of memory'),
      _ => ExtensionException(e.code ?? ExtensionException.script, first.replaceFirst(RegExp(r'^Error: '), ''),
          details: e.message),
    };
  }
}
