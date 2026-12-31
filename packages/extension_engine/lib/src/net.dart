import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:hon_html/hon_html.dart';
import 'package:qjs/qjs.dart';

import 'credentials.dart';
import 'steps.dart';
import 'transport.dart';
import 'crypto.dart';

/// Request budget for a site and its subdomains.
class RateLimit {
  final String host;
  final int requests;
  final Duration per;

  /// Only requests with a matching path count; null counts everything.
  final RegExp? path;

  /// Only while signed in (true), only while not (false), or always. Some sites allow more with
  /// an account or key.
  final bool? signedIn;

  /// The app's own requests there (page images, covers, downloads) count too. Only where the site
  /// documents a limit that covers them.
  final bool images;
  const RateLimit(this.host, this.requests, this.per, {this.path, this.signedIn, this.images = false});

  bool covers(String h) => h == host || h.endsWith('.$host');

  bool appliesTo(Uri u) => covers(u.host.toLowerCase()) && (path?.hasMatch(u.path) ?? true);

  static RateLimit? fromJson(Object? j) {
    if (j is! Map) return null;
    final host = '${j['host'] ?? ''}'.toLowerCase();
    final n = j['requests'], s = j['seconds'], p = j['path'], signedIn = j['signedIn'], images = j['images'];
    if (host.isEmpty || n is! num || s is! num || n <= 0 || s <= 0 || (signedIn != null && signedIn is! bool)) return null;
    if (images != null && images is! bool) return null;
    RegExp? path;
    if (p != null) {
      if (p is! String || p.isEmpty) return null;
      try {
        path = RegExp(p);
      } on FormatException {
        return null;
      }
    }
    return RateLimit(host, n.toInt(), Duration(milliseconds: (s * 1000).round()), path: path, signedIn: signedIn as bool?, images: images == true);
  }

  Map<String, Object?> toJson() => {
        'host': host,
        'requests': requests,
        'seconds': per.inMilliseconds / 1000,
        if (path != null) 'path': path!.pattern,
        if (signedIn != null) 'signedIn': signedIn,
        if (images) 'images': true,
      };
}

class NetConfig {
  final String userAgent;

  /// `host:port`.
  final String? proxy;
  final List<RateLimit> rateLimits;

  /// Off only where nothing reaches a site (replaying recorded answers): [rateLimits] aren't waited for.
  final bool rateLimited;

  /// Concurrent requests per host.
  final int perHost;
  final int maxBody;

  /// Pages kept for `select` and `text()`; older ones are dropped.
  final int keepPages;

  /// How long parsed pages are kept after the last `select`. A parsed page takes many times the
  /// memory of its text, which is kept and parsed again if needed.
  final Duration keepParsed;

  /// Extra CAs (PEM) on top of the system's.
  final List<int>? trustedCertificates;

  /// The platform's own client for HTTPS (see [Transport]); a top-level function, since it is
  /// sent to the extension's isolate and called there, unless that one runs in an
  /// ExtensionHome, which has a client of its own: then it only says to use it. Not used with a
  /// [proxy] or extra CAs, which only Dart's client takes.
  final Transport Function()? platform;

  const NetConfig({
    this.userAgent = 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0 Safari/537.36',
    this.proxy,
    this.rateLimits = const [],
    this.rateLimited = true,
    this.perHost = 4,
    this.maxBody = 16 << 20,
    this.keepPages = 8,
    this.keepParsed = const Duration(seconds: 5),
    this.trustedCertificates,
    this.platform,
  });

  NetConfig copyWith({List<RateLimit>? rateLimits}) => NetConfig(
      userAgent: userAgent,
      proxy: proxy,
      rateLimits: rateLimits ?? this.rateLimits,
      rateLimited: rateLimited,
      perHost: perHost,
      maxBody: maxBody,
      keepPages: keepPages,
      keepParsed: keepParsed,
      trustedCertificates: trustedCertificates,
      platform: platform);
}

/// [NetConfig.platform] for HTTPS when it can be used, Dart's client for the rest.
Transport netTransport(NetConfig c) {
  final dart = DartTransport(proxy: c.proxy, trustedCertificates: c.trustedCertificates);
  final make = c.platform;
  final direct = (c.proxy == null || c.proxy!.isEmpty) && (c.trustedCertificates == null || c.trustedCertificates!.isEmpty);
  return make == null || !direct ? dart : RoutedTransport(make(), dart);
}

/// HTTPS through [secure]; plain HTTP through [plain] (Android keeps cleartext from platform
/// clients).
class RoutedTransport implements Transport {
  final Transport secure, plain;
  RoutedTransport(this.secure, this.plain);
  @override
  Future<TransportResponse> send(String method, Uri uri, Map<String, String> headers, List<int>? body, Duration timeout) =>
      (uri.isScheme('https') ? secure : plain).send(method, uri, headers, body, timeout);
  @override
  void close() {
    secure.close();
    plain.close();
  }
}

class NetSetup {
  final NetConfig config;
  final List<Map<String, Object?>> cookies;
  final Credentials credentials;

  /// From passed browser checks (see [Extension.agents]).
  final Map<String, String> agents;

  /// Hosts `host.fetch` may reach, redirects included: the manifest's `hosts` and `fetchHosts`.
  final List<String> reach;

  final Map<String, Uint8List> files;

  /// Where the worker asks the app's isolate when a request may start (see [SiteLimits]); none
  /// holds nothing back.
  final SendPort? slots;

  /// Retry-After still holding, by host, in ms since the epoch.
  final Map<String, int> blocked;
  NetSetup(this.config, this.cookies, this.credentials,
      {this.agents = const {}, this.reach = const [], this.files = const {}, this.slots, this.blocked = const {}});

  /// Only what any isolate of the process can be sent: no closures, no classes of ours, and new
  /// collections, since views of others can't be sent either.
  Map<String, Object?> toMessage() => {
        'userAgent': config.userAgent,
        'proxy': config.proxy,
        'rateLimits': [for (final l in config.rateLimits) l.toJson()],
        'rateLimited': config.rateLimited,
        'perHost': config.perHost,
        'maxBody': config.maxBody,
        'keepPages': config.keepPages,
        'keepParsed': config.keepParsed.inMicroseconds,
        'trustedCertificates': config.trustedCertificates == null ? null : Uint8List.fromList(config.trustedCertificates!),
        'platform': config.platform != null,
        'cookies': [for (final c in cookies) {...c}],
        'nonce': credentials.nonce,
        'hosts': [...credentials.hosts],
        'values': [...credentials.values],
        'loginCookies': [...credentials.loginCookies],
        'agents': {...agents},
        'reach': [...reach],
        'files': {...files},
        'slots': slots,
        'blocked': {...blocked},
      };

  /// [platform] is the client to use where the sender had one ([NetConfig.platform]).
  factory NetSetup.fromMessage(Map<Object?, Object?> m, Transport Function()? platform) {
    List<String> strings(String k) => (m[k] as List).cast();
    return NetSetup(
        NetConfig(
            userAgent: m['userAgent'] as String,
            proxy: m['proxy'] as String?,
            rateLimits: [for (final l in m['rateLimits'] as List) RateLimit.fromJson(l)!],
            rateLimited: m['rateLimited'] as bool,
            perHost: m['perHost'] as int,
            maxBody: m['maxBody'] as int,
            keepPages: m['keepPages'] as int,
            keepParsed: Duration(microseconds: m['keepParsed'] as int),
            trustedCertificates: m['trustedCertificates'] as Uint8List?,
            platform: m['platform'] == true ? platform : null),
        [for (final c in m['cookies'] as List) (c as Map).cast()],
        Credentials(nonce: m['nonce'] as String, hosts: strings('hosts'), values: strings('values'), loginCookies: strings('loginCookies')),
        agents: (m['agents'] as Map).cast(),
        reach: strings('reach'),
        files: (m['files'] as Map).cast(),
        slots: m['slots'] as SendPort?,
        blocked: (m['blocked'] as Map).cast());
  }
}

/// A Retry-After header's wait, in seconds or as a date, at most a day; null without one.
Duration? retryAfter(String? header, {DateTime? now}) {
  final v = header?.trim() ?? '';
  if (v.isEmpty) return null;
  var wait = switch (int.tryParse(v)) {
    final s? => Duration(seconds: s),
    null => () {
        try {
          return HttpDate.parse(v).difference(now ?? DateTime.now());
        } on HttpException {
          return null;
        }
      }(),
  };
  if (wait == null) return null;
  if (wait < const Duration(seconds: 1)) wait = const Duration(seconds: 1);
  return wait > const Duration(days: 1) ? const Duration(days: 1) : wait;
}

/// The cookies a passed check leaves: Cloudflare's and DDoS-Guard's.
const passCookies = ['cf_clearance', '__ddg2_', '__ddg1_'];

/// How long a pass is kept, since web views don't say when its cookie expires. The site decides
/// how long it is honoured.
const passKept = Duration(days: 365);

/// Cloudflare's "Just a moment…" / "Verify you are human" instead of the page.
bool isBrowserCheck(int status, String? Function(String name) header, String body) {
  if (status != 403 && status != 503 && status != 429) return false;
  if ((header('cf-mitigated') ?? '').toLowerCase() == 'challenge') return true;
  final server = (header('server') ?? '').toLowerCase();
  if (!server.contains('cloudflare') && !server.contains('ddos-guard')) return false;
  final head = body.length > 20000 ? body.substring(0, 20000) : body;
  // The "you have been blocked" page has the challenge script too, but there's nothing to pass.
  if (head.contains('cf-error-details') || head.contains('you have been blocked')) return false;
  return head.contains('/cdn-cgi/challenge-platform/') ||
      head.contains('<title>Just a moment') ||
      head.contains('cf-browser-verification') ||
      head.contains('cf_chl_opt') ||
      head.contains('ddos-guard');
}

/// The page Cloudflare gives a network, address or country a site refuses, instead of the site's:
/// "Sorry, you have been blocked", or only "error code: 1005" (1005 to 1009).
bool isBlockPage(int status, String body) =>
    status == 403 && (body.contains('you have been blocked') && body.contains('cf-error-details') || _blockCode.hasMatch(body));

final _blockCode = RegExp(r'^\s*error code: 100[5-9]\s*$');

/// Where to show the user a check that [method] [uri] ran into: that page if it was a page,
/// else the home page, since JSON or an image in a browser means nothing to them. The
/// clearance cookie covers the whole site anyway.
Uri checkPage(Uri uri, String method, String? accept) {
  final wantsPage = method == 'GET' && (accept == null || accept.trim().isEmpty || accept.contains('text/html'));
  return wantsPage ? uri : Uri(scheme: uri.scheme, host: uri.host, port: uri.hasPort ? uri.port : null, path: '/');
}

/// Network and page ops. Runs in the extension's worker isolate, so pages and parsed documents
/// stay there and JS only gets what it selects.
class NetHost extends JsLocalHost {
  final NetConfig config;
  final Credentials creds;
  final Transport _client;
  final CookieJar _jar;
  final _pages = <int, _Page>{};
  final _strings = <({String html, HtmlDoc? doc})>[];
  HtmlSelectors? _selectors;
  final _hosts = <String, _HostQueue>{};
  final SendPort? _slots;
  final _answers = ReceivePort();
  final _asked = <int, Completer<void>>{};
  int _nextAsk = 0;
  int _nextStep = 0;

  /// Retry-After the sites sent, by host: requests there ask before they go.
  final _blocked = <String, DateTime>{};
  final Map<String, String> _agents;
  final List<String> _reach;
  final Map<String, Uint8List> _files;
  int _nextPage = 1;
  Timer? _forget;

  NetHost(NetSetup setup)
      : config = setup.config,
        _reach = setup.reach,
        _files = setup.files,
        creds = setup.credentials,
        _agents = {...setup.agents},
        _jar = CookieJar.fromJson(setup.cookies),
        _slots = setup.slots,
        _client = netTransport(setup.config) {
    for (final e in setup.blocked.entries) {
      _block(e.key, DateTime.fromMillisecondsSinceEpoch(e.value));
    }
    _answers.listen((m) {
      if (m is! List) return;
      if (m case ['block', final String host, final int until]) {
        _block(host, DateTime.fromMillisecondsSinceEpoch(until));
        return;
      }
      final c = _asked.remove(m[0]);
      if (c == null) return;
      switch (m[1]) {
        case null:
          c.complete();
        case ['wait', final String why]:
          c.completeError(JsHostError('limit', why));
        default:
          c.completeError(JsHostError('stopped', 'The request was given up'));
      }
    });
    _slots?.send(['hello', _answers.sendPort]);
  }

  /// Cloudflare ties the clearance cookie to the User-Agent that passed the check.
  String agentFor(String host) => _checkAgent(host) ?? config.userAgent;

  /// Overrides even a User-Agent the script set: any other one voids the pass.
  String? _checkAgent(String host) {
    final h = host.toLowerCase();
    for (final e in _agents.entries) {
      if (h == e.key || h.endsWith('.${e.key}')) return e.value;
    }
    return null;
  }

  /// Makes one from [NetSetup.toMessage], reaching HTTPS through [platform] where that asks for it.
  static JsLocalHostFactory from(Transport Function()? platform) =>
      (setup) => NetHost(NetSetup.fromMessage(setup as Map, platform));

  @override
  void close() {
    _answers.close();
    _forget?.cancel();
    _forgetParsed();
    _selectors?.dispose();
    _client.close();
  }

  /// Parsed pages held right now.
  int get parsed => _pages.values.where((p) => p.parsed).length + _strings.where((d) => d.doc != null).length;

  void _forgetParsed() {
    for (final p in _pages.values) {
      p.forget();
    }
    for (final d in _strings) {
      d.doc?.dispose();
    }
    _strings.clear();
  }

  static const _ops = {
    'fetch', 'body', 'bytes', 'json', 'select', 'sleep', 'release', 'cookieGet', 'cookieSet', 'cookieClear', 'checkPassed', //
    'filesRead', 'filesList',
  };

  @override
  bool handles(String op) => _ops.contains(op) || cryptoOps.contains(op);

  @override
  Future<Object?> run(String op, List<Object?> args) async {
    if (cryptoOps.contains(op)) return cryptoOp(op, args);
    switch (op) {
      case 'fetch':
        return fetch('${args[0]}', (args.elementAtOrNull(1) as Map?) ?? const {});
      case 'body':
        return _page(args[0]).text;
      case 'bytes':
        final b = _page(args[0]).bytes ??
            (throw JsHostError('secretHost', 'This response holds a secret, so only its text (with the secret hidden) is available'));
        return encodeBytes(b, args.elementAtOrNull(1) ?? 'bytes');
      case 'json':
        return JsJsonText(_page(args[0]).text, code: 'badJson', message: 'The response is not JSON');
      case 'filesRead':
        final name = '${args[0]}', output = args.elementAtOrNull(1) ?? 'utf8';
        final f = _files[name] ?? (throw JsHostError('noFile', 'The extension has no file $name'));
        return output == 'json' ? JsJsonText(utf8.decode(f, allowMalformed: true), message: '$name is not JSON') : encodeBytes(f, output);
      case 'filesList':
        return _files.keys.toList()..sort();
      case 'select':
        return select(args[0], '${args[1]}', args.elementAtOrNull(2) as Map?);
      case 'release':
        _pages.remove(args[0])?.forget();
        return null;
      case 'sleep':
        await Future<void>.delayed(Duration(milliseconds: ((args.firstOrNull as num?) ?? 0).toInt().clamp(0, 60000)));
        return null;
      case 'cookieGet':
        return cookies(_cookieUri(args[0]));
      case 'cookieSet':
        final uri = _cookieUri(args[0]);
        final c = args.elementAtOrNull(1);
        if (c is! Map) throw JsHostError('badCookie', 'cookies.set needs a cookie object');
        final value = '${c['value'] ?? ''}';
        if (creds.mentions(value)) {
          // Only into a sign-in cookie, which scripts can't read.
          final domain = '${c['domain'] ?? uri.host}'.replaceFirst(RegExp(r'^\.'), '');
          if (!creds.allows(uri) || !creds.isLoginCookie('${c['name']}', domain)) {
            throw JsHostError('secretHost',
                'Secrets can only go into the sign-in cookies (${creds.loginCookies.join(', ')}) of ${creds.hosts.join(', ')}, over HTTPS');
          }
        }
        try {
          _changed(_jar.put(uri, {...c, 'value': creds.fill(value, (n) => _jar.loginValue(n, uri.host, creds))}));
        } on FormatException catch (e) {
          throw JsHostError('badCookie', e.message);
        }
        return null;
      case 'cookieClear':
        final url = args.elementAtOrNull(0);
        _changed(_jar.clear(url == null ? null : _cookieUri(url)));
        return null;
      case 'checkPassed':
        // The prelude calls this after the app passed a check for this URL.
        final uri = _cookieUri(args[0]);
        var changed = false;
        for (final c in (args.elementAtOrNull(1) as List?) ?? const []) {
          if (c is! Map) continue;
          try {
            changed = _jar.put(uri, c.cast<String, Object?>()) || changed;
          } on FormatException {
            continue;
          }
        }
        _changed(changed);
        final ua = '${args.elementAtOrNull(2) ?? ''}';
        if (ua.isNotEmpty && !ua.contains('\n') && !ua.contains('\r')) {
          // Also for the pass cookie's domain, since the site's other hosts get that cookie too.
          final h = uri.host.toLowerCase();
          for (final c in (args.elementAtOrNull(1) as List?) ?? const []) {
            final d = c is Map ? '${c['domain'] ?? ''}'.toLowerCase().replaceFirst(RegExp(r'^\.'), '') : '';
            if (d.contains('.') && h.endsWith('.$d')) _agents[d] = ua;
          }
          _agents[h] = ua;
          post(['agents', {..._agents}]);
        }
        return null;
    }
    throw JsHostError('unknownOp', 'Unknown host call $op');
  }

  Future<Map<String, Object?>> fetch(String url, Map<Object?, Object?> options) async {
    // Placeholders are URL-safe, so the host parses before they're filled in.
    final target = Uri.tryParse(url);
    if (target == null || !(target.isScheme('http') || target.isScheme('https')) || target.host.isEmpty) {
      throw JsHostError('badUrl', 'Only http and https links can be fetched: $url');
    }
    _checkReach(target);
    var inHead = false, inBody = false;
    String fill(String s, {bool body = false, bool encode = false}) {
      if (!creds.mentions(s)) return s;
      body ? inBody = true : inHead = true;
      return creds.fill(s, (name) => _jar.loginValue(name, target.host, creds), encode: encode);
    }

    var uri = Uri.parse(fill(url, encode: true));
    final query = options['query'];
    if (query is Map && query.isNotEmpty) {
      uri = uri.replace(queryParameters: {
        ...uri.queryParametersAll,
        for (final e in query.entries)
          if (e.value != null)
            fill('${e.key}'): e.value is List ? [for (final v in e.value as List) fill('$v')] : [fill('${e.value}')],
      });
    }
    final headers = <String, String>{'user-agent': agentFor(uri.host)};
    final secretHeaders = <String>{};
    if (options['headers'] case final Map h) {
      for (final e in h.entries) {
        final name = '${e.key}'.toLowerCase(), raw = '${e.value}', value = fill(raw);
        if (value != raw) secretHeaders.add(name);
        if (value.contains('\r') || value.contains('\n')) throw JsHostError('badHeader', 'Header $name has a line break');
        headers[name] = value;
      }
    }
    final scriptAgent = (options['headers'] as Map?)?.keys.any((k) => '$k'.toLowerCase() == 'user-agent') ?? false;
    if (_checkAgent(uri.host) case final a?) headers['user-agent'] = a;
    final (body, contentType) = _body(options, (s) => fill(s, body: true));
    if (contentType != null) headers.putIfAbsent('content-type', () => contentType);
    if ((inHead || inBody) && !creds.allows(uri)) throw _refused(uri);
    var method = ('${options['method'] ?? (body != null ? 'POST' : 'GET')}').toUpperCase();
    final timeout = Duration(milliseconds: ((options['timeout'] as num?) ?? 15000).toInt().clamp(1000, 120000));
    final useJar = options['cookies'] != false;
    final follow = options['redirect'] != 'manual';

    var sendBody = body;
    for (var hops = 0;; hops++) {
      final res = await _limited(uri, () => _send(method, uri, headers, sendBody, useJar, timeout));
      final location = res.header('location');
      if (follow && const {301, 302, 303, 307, 308}.contains(res.status) && location != null && hops < 10) {
        await res.drain();
        uri = uri.resolve(location);
        try {
          _checkReach(uri);
        } on JsHostError {
          _trouble('elsewhere');
          rethrow;
        }
        if (_checkAgent(uri.host) case final a?) {
          headers['user-agent'] = a;
        } else if (!scriptAgent) {
          headers['user-agent'] = config.userAgent;
        }
        if ((res.status == 303 && method != 'HEAD') || ((res.status == 301 || res.status == 302) && method == 'POST')) {
          method = 'GET';
          sendBody = null;
          headers.remove('content-type');
        }
        if (!creds.allows(uri)) {
          // Like browsers dropping Authorization on a cross-site redirect.
          secretHeaders.forEach(headers.remove);
          secretHeaders.clear();
          if (sendBody != null && inBody) throw _refused(uri);
        }
        continue;
      }
      final bytes = await _readBody(res, uri, timeout);
      final secrets = _secretValues();
      final (text, wasUtf8) = _decode(bytes, res.contentType);
      final masked = creds.mask(text, secrets);
      final id = _keep(_Page(masked, masked == text ? bytes : null, masked == text && wasUtf8));
      final check = isBrowserCheck(res.status, res.header, text);
      if (check) {
        _trouble('challenged');
        _challenged(uri, headers['user-agent'] ?? '');
      } else if (const {401, 403, 451}.contains(res.status)) {
        _trouble(isBlockPage(res.status, text) ? 'blocked' : 'refused');
      } else if (res.status == 429) {
        _trouble('limited');
        if (retryAfter(res.header('retry-after')) case final wait?) {
          _block(uri.host, DateTime.now().add(wait));
          _slots?.send(['blocked', uri.host.toLowerCase(), wait.inMilliseconds]);
        }
      } else if (res.status >= 500) {
        _trouble('unavailable');
      }
      return {
        'status': res.status,
        if (check) 'check': true,
        if (check) 'checkAt': creds.mask(checkPage(uri, method, headers['accept']).toString(), secrets),
        'url': creds.mask(uri.toString(), secrets),
        'headers': {
          for (final n in res.headers.keys)
            if (n != 'set-cookie') n: creds.mask(res.header(n)!, secrets),
        },
        'page': id,
      };
    }
  }

  /// What a site did to this network, for whoever judges a failure (the checkup): only the
  /// unusual answers cross to the main isolate, so a healthy run sends nothing.
  void _trouble(String kind) => post(['net', kind]);

  /// A check met with a pass already in the jar means the site didn't take it: it ran out, or
  /// the request no longer looks like the browser that earned it.
  void _challenged(Uri uri, String agent) {
    final pass = _jar.matching(uri).where((c) => passCookies.contains(c.name) && !c.expired).firstOrNull;
    final at = pass?.expires?.subtract(passKept);
    post(['challenge', uri.host.toLowerCase(), pass != null, at == null ? null : DateTime.now().difference(at).inSeconds, agent]);
  }

  /// A step for the extension's [Steps], told to the app's isolate only once it took a while or
  /// failed, so here too a healthy run sends nothing.
  _Step _step(String kind, String host) => _Step(post, _nextStep++, kind, host);

  void _checkReach(Uri uri) {
    if (Credentials.listed(_reach, uri.host)) return;
    throw JsHostError(
        'hostNotListed',
        _reach.isEmpty
            ? 'This extension lists no hosts, so it cannot fetch $uri (add it to manifest.hosts or manifest.fetchHosts)'
            : '${uri.host} is not one of this extension\'s hosts (${_reach.join(', ')}); add it to manifest.hosts or manifest.fetchHosts');
  }

  JsHostError _refused(Uri uri) => JsHostError(
      'secretHost',
      creds.hosts.isEmpty
          ? 'This extension declares no hosts to sign in to, so it cannot send secrets'
          : 'Secrets are only sent over HTTPS to ${creds.hosts.join(', ')}, not to ${uri.scheme}://${uri.host}');

  /// Secret values with the placeholders the script knows them by. Short sign-in cookies
  /// (account ids) are left alone, pages show those anyway.
  List<(String, String)> _secretValues() => [
        for (final (i, v) in creds.values.indexed)
          if (v.length >= 6) (v, creds.placeholder(i)),
        for (final c in _jar.all)
          if (c.value.length >= 16 && creds.isLoginCookie(c.name, c.domain))
            (c.value, creds.cookiePlaceholder(creds.loginCookies.indexOf(c.name))),
      ];

  /// `host.cookies.get(url)`: what a request to [uri] would send, sign-in cookies as placeholders.
  Map<String, String> cookies(Uri uri) {
    final secrets = _secretValues();
    return {
      for (final c in _jar.matching(uri).reversed)
        c.name: creds.isLoginCookie(c.name, c.domain)
            ? creds.cookiePlaceholder(creds.loginCookies.indexOf(c.name))
            : creds.mask(c.value, secrets),
    };
  }

  Uri _cookieUri(Object? url) {
    final u = Uri.tryParse('$url');
    if (u == null || !(u.isScheme('http') || u.isScheme('https')) || u.host.isEmpty) {
      throw JsHostError('badUrl', 'Cookies belong to an http or https link, not $url');
    }
    return u;
  }

  void _changed(bool changed) {
    if (changed) post(['cookies', _jar.toJson()]);
  }

  Future<TransportResponse> _send(
      String method, Uri uri, Map<String, String> headers, List<int>? body, bool useJar, Duration timeout) async {
    final sent = {...headers};
    if (useJar) {
      final cookies = [
        for (final c in _jar.matching(uri))
          // Sign-in cookies only go over HTTPS. A value containing a placeholder is a script trying to
          // get it filled in, so it never goes out.
          if (!creds.mentions(c.value) && (uri.isScheme('https') || !creds.isLoginCookie(c.name, c.domain)))
            '${c.name}=${c.value}',
      ].join('; ');
      if (cookies.isNotEmpty) {
        final own = headers['cookie'];
        sent['cookie'] = own == null ? cookies : '$own; $cookies';
      }
    }
    try {
      final step = _step('request', uri.host);
      final TransportResponse res;
      try {
        res = await _client.send(method, uri, sent, body, timeout);
      } catch (e) {
        step.end(e is TransportException ? e.message : Steps.firstLine(e));
        rethrow;
      }
      step.end(res.status >= 400 ? '${res.status}' : null);
      if (useJar) _changed(_jar.save(uri, res.headers['set-cookie'] ?? const []));
      return res;
    } on TransportException catch (e) {
      _trouble(e.code == 'timeout' ? 'timeouts' : 'unreachable');
      throw JsHostError(e.code, e.message);
    }
  }

  Future<Uint8List> _readBody(TransportResponse res, Uri uri, Duration timeout) async {
    final step = _step('body', uri.host);
    try {
      final bytes = await res.readAll(config.maxBody, stall: timeout);
      step.end();
      return bytes;
    } catch (e) {
      step.end(e is TransportException ? e.message : Steps.firstLine(e));
      if (e is! TransportException) rethrow;
      if (e.code != 'tooLarge') _trouble(e.code == 'timeout' ? 'timeouts' : 'unreachable');
      throw JsHostError(e.code, e.message);
    }
  }

  /// The text, and whether it was read as UTF-8.
  static (String, bool) _decode(List<int> bytes, ContentType? type) {
    final enc = Encoding.getByName(type?.charset?.toLowerCase());
    if (enc == null || enc == utf8) return (utf8.decode(bytes, allowMalformed: true), true);
    try {
      return (enc.decode(bytes), false);
    } on FormatException {
      return (utf8.decode(bytes, allowMalformed: true), true);
    }
  }

  static (List<int>?, String?) _body(Map<Object?, Object?> o, String Function(String) fill) {
    Object? deep(Object? v) => switch (v) {
          String s => fill(s),
          List l => [for (final x in l) deep(x)],
          Map m => {for (final e in m.entries) fill('${e.key}'): deep(e.value)},
          _ => v,
        };
    if (o.containsKey('json')) return (utf8.encode(jsonEncode(deep(o['json']))), 'application/json');
    if (o['form'] case final Map form) {
      return (utf8.encode(encodeForm(deep(form) as Map)), 'application/x-www-form-urlencoded');
    }
    if (o['multipart'] case final Map raw) {
      final parts = deep(raw) as Map;
      final boundary = 'ext${Random().nextInt(1 << 32).toRadixString(16)}${DateTime.now().microsecondsSinceEpoch}';
      final b = StringBuffer();
      for (final e in parts.entries) {
        b.write('--$boundary\r\ncontent-disposition: form-data; name="${'${e.key}'.replaceAll('"', '%22')}"\r\n\r\n${e.value}\r\n');
      }
      b.write('--$boundary--\r\n');
      return (utf8.encode(b.toString()), 'multipart/form-data; boundary=$boundary');
    }
    if (o['body'] case final String s) return (utf8.encode(fill(s)), null);
    if (o['body'] case final Uint8List b) return (b, null);
    return (null, null);
  }

  /// List values repeat the key.
  static String encodeForm(Map<Object?, Object?> form) => [
        for (final e in form.entries)
          for (final v in e.value is List ? e.value as List : [e.value])
            if (v != null) '${Uri.encodeQueryComponent('${e.key}')}=${Uri.encodeQueryComponent('$v')}',
      ].join('&');

  /// Waits for a free connection to the host, then, when a rate limit or a Retry-After could
  /// hold [uri] back, for the app's isolate to say it may go.
  Future<T> _limited<T>(Uri uri, Future<T> Function() f) {
    final h = uri.host.toLowerCase();
    final site = config.rateLimits.where((l) => l.path == null && l.covers(h)).firstOrNull;
    final queued = _step('connection', h);
    return _hosts.putIfAbsent(site?.host ?? h, () => _HostQueue(config.perHost)).run(() async {
      queued.end();
      if (_mayWait(uri)) await _ask(uri);
      return f();
    });
  }

  bool _mayWait(Uri u) {
    if (_slots == null) return false;
    final h = u.host.toLowerCase();
    if (_blocked[h] case final t?) {
      if (t.isAfter(DateTime.now())) return true;
      _blocked.remove(h);
    }
    return config.rateLimited && config.rateLimits.any((l) => l.appliesTo(u));
  }

  Future<void> _ask(Uri u) {
    final id = _nextAsk++;
    final c = _asked[id] = Completer<void>();
    _slots!.send(['slot', id, u.toString(), _answers.sendPort]);
    return c.future;
  }

  void _block(String host, DateTime until) {
    final h = host.toLowerCase();
    if (_blocked[h] case final t? when !until.isAfter(t)) return;
    _blocked[h] = until;
  }

  int _keep(_Page p) {
    final id = _nextPage++;
    _pages[id] = p;
    while (_pages.length > config.keepPages) {
      _pages.remove(_pages.keys.first)?.forget();
    }
    return id;
  }

  _Page _page(Object? id) =>
      _pages[id] ?? (throw JsHostError('pageGone', 'That page is no longer kept; fetch it again'));

  /// Without [fields], each match as `{text, html, attrs}`. With fields (`{name: 'sub selector'}`,
  /// `'sel@attr'` for an attribute, `['sel']` for all matches, `''` for the match itself), an
  /// object of just those strings per match. The answer is JSON that goes to the script as it is.
  JsNativeJson select(Object? target, String selector, Map<Object?, Object?>? fields) {
    try {
      final doc = switch (target) {
        num id => _page(id).doc,
        String html => _parseString(html),
        _ => throw JsHostError('badTarget', 'select needs a fetched response or an HTML string'),
      };
      _forget?.cancel();
      _forget = Timer(config.keepParsed, _forgetParsed);
      final j = (_selectors ??= HtmlSelectors()).select(doc, selector,
          fields: fields == null ? null : [for (final f in fields.entries) _field('${f.key}', f.value)], max: config.maxBody);
      return JsNativeJson(j.data, j.length, j.dispose);
    } on BadSelector catch (e) {
      throw JsHostError('badSelector', 'Bad selector "${e.selector}"');
    } on SelectTooBig {
      throw JsHostError('tooLarge', 'What the selector matched is over ${config.maxBody >> 20} MB; select less');
    } on PageTooComplex {
      throw JsHostError('tooLarge', 'The page is built too oddly to read');
    } on SelectTooSlow {
      throw JsHostError('tooLarge', 'The selector takes too long on this page; select less');
    }
  }

  static HtmlField _field(String name, Object? v) {
    final all = v is List && v.isNotEmpty;
    final spec = all ? '${v.first}' : '$v';
    final at = spec.lastIndexOf('@');
    if (at < 0) return HtmlField(name, spec.trim(), all: all);
    final attr = spec.substring(at + 1);
    // 'a img@src, b img@src': the same attribute may follow each alternative.
    final sel = spec.substring(0, at).replaceAll(RegExp('@${RegExp.escape(attr.trim())}\\s*(?=,)'), '');
    return HtmlField(name, sel.trim(), attr: attr, all: all);
  }

  HtmlDoc _parseString(String html) {
    for (final d in _strings) {
      if (identical(d.html, html) || d.html == html) return d.doc ?? (throw PageTooComplex());
    }
    HtmlDoc? doc;
    try {
      doc = HtmlDoc.parse(utf8.encode(html));
    } on PageTooComplex {
      doc = null;
    }
    _strings.insert(0, (html: html, doc: doc));
    if (_strings.length > 2) _strings.removeLast().doc?.dispose();
    return doc ?? (throw PageTooComplex());
  }
}

class _Step {
  _Step(this._post, this._id, this._kind, this._host) {
    _timer = Timer(stepWorth, () {
      _told = true;
      _post(['step', 'begin', _id, _kind, _host, _took.elapsedMilliseconds]);
    });
  }

  /// [Steps.worth]'s default: shorter steps that end well are never sent.
  static const stepWorth = Duration(seconds: 1);

  final void Function(Object?) _post;
  final int _id;
  final String _kind, _host;
  final _took = Stopwatch()..start();
  late final Timer _timer;
  var _told = false;

  void end([String? outcome]) {
    _timer.cancel();
    if (_told) {
      _post(['step', 'end', _id, outcome]);
    } else if (outcome != null) {
      _post(['step', 'done', _kind, _host, _took.elapsedMilliseconds, outcome]);
    }
  }
}

class _Page {
  final String text;

  /// As received, unless a secret had to be masked out.
  final Uint8List? bytes;

  /// [bytes] are [text] in UTF-8, so they can be parsed as they are.
  final bool utf8Bytes;
  HtmlDoc? _doc;
  _Page(this.text, [this.bytes, this.utf8Bytes = false]);

  // A page given up on stays so: parsing it again would only take as long again.
  bool _tooComplex = false;

  HtmlDoc get doc {
    if (_tooComplex) throw PageTooComplex();
    try {
      return _doc ??= HtmlDoc.parse(utf8Bytes ? bytes! : utf8.encode(text));
    } on PageTooComplex {
      _tooComplex = true;
      rethrow;
    }
  }

  bool get parsed => _doc != null;

  void forget() {
    _doc?.dispose();
    _doc = null;
  }
}

/// At most [slots] at once, started at least [gap] apart.
class _HostQueue {
  final int slots;
  int _busy = 0;
  final _waiting = Queue<Completer<void>>();

  _HostQueue(this.slots);

  Future<T> run<T>(Future<T> Function() f) async {
    if (_busy >= slots) {
      final c = Completer<void>();
      _waiting.add(c);
      await c.future;
    } else {
      _busy++;
    }
    try {
      return await f();
    } finally {
      if (_waiting.isNotEmpty) {
        _waiting.removeFirst().complete();
      } else {
        _busy--;
      }
    }
  }
}

/// Per extension. The worker has the live jar; the app keeps a copy ([toJson]) for the next start.
class CookieJar {
  final int maxCookies, maxPerDomain;
  final _cookies = <String, StoredCookie>{};

  CookieJar({this.maxCookies = 600, this.maxPerDomain = 60});

  factory CookieJar.fromJson(Object? json) {
    final jar = CookieJar();
    if (json is List) {
      for (final j in json) {
        final c = StoredCookie.fromJson(j);
        if (c != null) jar._store(c);
      }
    }
    return jar;
  }

  List<Map<String, Object?>> toJson() {
    _dropExpired();
    return [for (final c in _cookies.values) c.toJson()];
  }

  Iterable<StoredCookie> get all {
    _dropExpired();
    return _cookies.values;
  }

  /// Returns whether anything changed.
  bool save(Uri uri, List<String> setCookie) {
    var changed = false;
    for (final raw in setCookie) {
      final Cookie c;
      try {
        c = Cookie.fromSetCookieValue(raw);
      } catch (_) {
        continue;
      }
      final expires = c.maxAge != null ? DateTime.now().add(Duration(seconds: c.maxAge!)) : c.expires;
      final made = _make(uri, c.name, c.value, c.domain, c.path, c.secure, expires);
      if (made != null) changed = _store(made) || changed;
    }
    return changed;
  }

  /// One cookie as `{name, value, domain?, path?, secure?, expires? (ms since epoch), maxAge? (s)}`,
  /// as if [uri] set it. Throws [FormatException] if [uri] couldn't set it.
  bool put(Uri uri, Map<Object?, Object?> c) {
    final name = '${c['name'] ?? ''}', value = '${c['value'] ?? ''}';
    if (!RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$").hasMatch(name)) throw FormatException('Bad cookie name "$name"');
    if (RegExp(r'[;\r\n]').hasMatch(value)) throw const FormatException('A cookie value cannot hold ; or line breaks');
    final maxAge = c['maxAge'], expires = c['expires'];
    final made = _make(
        uri,
        name,
        value,
        c['domain'] as String?,
        c['path'] as String?,
        c['secure'] == true,
        maxAge is num
            ? DateTime.now().add(Duration(seconds: maxAge.toInt()))
            : expires is num
                ? DateTime.fromMillisecondsSinceEpoch(expires.toInt())
                : null);
    if (made == null) throw FormatException('${uri.host} cannot set a cookie for ${c['domain']}');
    return _store(made);
  }

  /// All cookies, or those a request to [uri]'s host would carry.
  bool clear([Uri? uri]) {
    final before = _cookies.length;
    if (uri == null) {
      _cookies.clear();
    } else {
      final host = uri.host.toLowerCase();
      _cookies.removeWhere((_, c) => c.domainMatches(host));
    }
    return _cookies.length != before;
  }

  /// Whether any cookie is for [host], expired or not.
  bool hasFor(String host) {
    if (_cookies.isEmpty) return false;
    final h = host.toLowerCase();
    return _cookies.values.any((c) => c.domainMatches(h));
  }

  /// Longest path first.
  List<StoredCookie> matching(Uri uri) {
    final host = uri.host.toLowerCase();
    final path = uri.path.isEmpty ? '/' : uri.path;
    final hits = all
        .where((c) =>
            c.domainMatches(host) &&
            (path == c.path || path.startsWith(c.path.endsWith('/') ? c.path : '${c.path}/')) &&
            (!c.secure || uri.isScheme('https')))
        .toList();
    return hits..sort((a, b) => b.path.length.compareTo(a.path.length));
  }

  String header(Uri uri) => matching(uri).map((c) => '${c.name}=${c.value}').join('; ');

  /// The one set for [host], else one set for any host the extension signs in to.
  String? loginValue(String name, String host, Credentials creds) {
    final h = host.toLowerCase();
    StoredCookie? best;
    for (final c in all) {
      if (c.name != name || !creds.covers(c.domain)) continue;
      if (c.domainMatches(h)) return c.value;
      best ??= c;
    }
    return best?.value;
  }

  StoredCookie? _make(Uri uri, String name, String value, String? domainAttr, String? pathAttr, bool secure, DateTime? expires) {
    final host = uri.host.toLowerCase();
    var domain = (domainAttr ?? '').toLowerCase();
    if (domain.startsWith('.')) domain = domain.substring(1);
    final hostOnly = domain.isEmpty;
    if (hostOnly) {
      domain = host;
    } else if (host != domain && (_isIp(host) || !domain.contains('.') || !host.endsWith('.$domain'))) {
      return null;
    }
    final path = (pathAttr?.startsWith('/') ?? false) ? pathAttr! : _defaultPath(uri);
    return StoredCookie(name, value, domain, hostOnly, path, secure, expires);
  }

  bool _store(StoredCookie c) {
    final old = _cookies.remove(c.key);
    if (c.expired) return old != null;
    _cookies[c.key] = c;
    final same = _cookies.values.where((x) => x.domain == c.domain).toList();
    for (var i = 0; i < same.length - maxPerDomain; i++) {
      _cookies.remove(same[i].key);
    }
    while (_cookies.length > maxCookies) {
      _cookies.remove(_cookies.keys.first);
    }
    return old == null ||
        old.value != c.value ||
        old.secure != c.secure ||
        old.hostOnly != c.hostOnly ||
        (old.expires == null) != (c.expires == null) ||
        (old.expires != null && old.expires!.difference(c.expires!).abs() > const Duration(days: 1));
  }

  void _dropExpired() {
    final now = DateTime.now();
    _cookies.removeWhere((_, c) => c.expires != null && !c.expires!.isAfter(now));
  }

  static bool _isIp(String h) => RegExp(r'^[\d.]+$').hasMatch(h) || h.contains(':');

  static String _defaultPath(Uri uri) {
    final p = uri.path;
    final i = p.lastIndexOf('/');
    return i <= 0 ? '/' : p.substring(0, i);
  }
}

class StoredCookie {
  final String name, value, domain, path;
  final bool hostOnly, secure;

  /// Null for session cookies, which are kept too: an app has no session to end.
  final DateTime? expires;
  StoredCookie(this.name, this.value, this.domain, this.hostOnly, this.path, this.secure, this.expires);

  String get key => '$domain|$path|$name';
  bool get expired => expires != null && !expires!.isAfter(DateTime.now());

  bool domainMatches(String host) => hostOnly ? host == domain : (host == domain || host.endsWith('.$domain'));

  Map<String, Object?> toJson() => {
        'name': name,
        'value': value,
        'domain': domain,
        'path': path,
        if (hostOnly) 'hostOnly': true,
        if (secure) 'secure': true,
        if (expires != null) 'expires': expires!.millisecondsSinceEpoch,
      };

  static StoredCookie? fromJson(Object? j) {
    if (j is! Map) return null;
    final name = j['name'], value = j['value'], domain = j['domain'], path = j['path'], expires = j['expires'];
    if (name is! String || value is! String || domain is! String || domain.isEmpty) return null;
    return StoredCookie(name, value, domain.toLowerCase(), j['hostOnly'] == true, path is String && path.startsWith('/') ? path : '/',
        j['secure'] == true, expires is num ? DateTime.fromMillisecondsSinceEpoch(expires.toInt()) : null);
  }
}
