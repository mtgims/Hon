import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:qjs/qjs.dart';

import 'credentials.dart';
import 'crypto.dart';

/// A request budget for one site and its subdomains.
class RateLimit {
  final String host;
  final int requests;
  final Duration per;

  /// Only requests whose URL path matches count; null counts the whole host.
  final RegExp? path;

  /// true: only while the user is signed in; false: only while not; null: always. For sites
  /// that allow more requests with an account or key.
  final bool? signedIn;
  const RateLimit(this.host, this.requests, this.per, {this.path, this.signedIn});

  bool covers(String h) => h == host || h.endsWith('.$host');

  bool appliesTo(Uri u) => covers(u.host.toLowerCase()) && (path?.hasMatch(u.path) ?? true);

  static RateLimit? fromJson(Object? j) {
    if (j is! Map) return null;
    final host = '${j['host'] ?? ''}'.toLowerCase();
    final n = j['requests'], s = j['seconds'], p = j['path'], signedIn = j['signedIn'];
    if (host.isEmpty || n is! num || s is! num || n <= 0 || s <= 0 || (signedIn != null && signedIn is! bool)) return null;
    RegExp? path;
    if (p != null) {
      if (p is! String || p.isEmpty) return null;
      try {
        path = RegExp(p);
      } on FormatException {
        return null;
      }
    }
    return RateLimit(host, n.toInt(), Duration(milliseconds: (s * 1000).round()), path: path, signedIn: signedIn as bool?);
  }

  Map<String, Object?> toJson() => {
        'host': host,
        'requests': requests,
        'seconds': per.inMilliseconds / 1000,
        if (path != null) 'path': path!.pattern,
        if (signedIn != null) 'signedIn': signedIn,
      };
}

/// Settings for the network side, sent to the worker isolate.
class NetConfig {
  final String userAgent;

  /// `host:port` of an HTTP proxy, or null.
  final String? proxy;
  final List<RateLimit> rateLimits;

  /// Requests to one host at the same time.
  final int perHost;
  final int maxBody;

  /// Fetched pages kept for `select` and `text()`; older ones are dropped.
  final int keepPages;

  /// Extra certificate authorities to trust (PEM), on top of the system's.
  final List<int>? trustedCertificates;

  const NetConfig({
    this.userAgent = 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0 Safari/537.36',
    this.proxy,
    this.rateLimits = const [],
    this.perHost = 4,
    this.maxBody = 16 << 20,
    this.keepPages = 8,
    this.trustedCertificates,
  });

  NetConfig copyWith({List<RateLimit>? rateLimits}) => NetConfig(
      userAgent: userAgent,
      proxy: proxy,
      rateLimits: rateLimits ?? this.rateLimits,
      perHost: perHost,
      maxBody: maxBody,
      keepPages: keepPages,
      trustedCertificates: trustedCertificates);
}

/// An [HttpClient] with [c]'s proxy and certificates. The caller sets the user agent.
HttpClient netClient(NetConfig c) {
  final pem = c.trustedCertificates;
  final client = HttpClient(
      context: pem == null || pem.isEmpty ? null : (SecurityContext(withTrustedRoots: true)..setTrustedCertificatesBytes(pem)))
    ..userAgent = null
    ..autoUncompress = true
    ..connectionTimeout = const Duration(seconds: 20);
  final proxy = c.proxy;
  if (proxy != null && proxy.isNotEmpty) client.findProxy = (_) => 'PROXY $proxy';
  return client;
}

/// What one extension's network side starts with.
class NetSetup {
  final NetConfig config;
  final List<Map<String, Object?>> cookies;
  final Credentials credentials;

  /// User-Agents by host, from passed browser checks (see [Extension.agents]).
  final Map<String, String> agents;

  /// Hosts (and subdomains) `host.fetch` may reach, redirects included: the manifest's `hosts`
  /// and `fetchHosts`.
  final List<String> reach;

  /// A package's data files, for `host.files`.
  final Map<String, Uint8List> files;
  NetSetup(this.config, this.cookies, this.credentials, {this.agents = const {}, this.reach = const [], this.files = const {}});
}

/// Whether [res] is Cloudflare's browser check rather than the page: what a browser shows as
/// "Just a moment…" or "Verify you are human".
bool isBrowserCheck(int status, HttpHeaders headers, String body) {
  if (status != 403 && status != 503 && status != 429) return false;
  if ((headers.value('cf-mitigated') ?? '').toLowerCase() == 'challenge') return true;
  final server = (headers.value('server') ?? '').toLowerCase();
  if (!server.contains('cloudflare') && !server.contains('ddos-guard')) return false;
  final head = body.length > 20000 ? body.substring(0, 20000) : body;
  // Cloudflare's "you have been blocked" page carries the challenge script too, but there is
  // nothing to pass on it: the request just fails.
  if (head.contains('cf-error-details') || head.contains('you have been blocked')) return false;
  return head.contains('/cdn-cgi/challenge-platform/') ||
      head.contains('<title>Just a moment') ||
      head.contains('cf-browser-verification') ||
      head.contains('cf_chl_opt') ||
      head.contains('ddos-guard');
}

/// Where to show the user a check that [method] [uri] met: that page when it asked for one,
/// else the site's home page, since raw data or a picture in a browser tells them nothing.
/// Clearance cookies cover the whole site.
Uri checkPage(Uri uri, String method, String? accept) {
  final wantsPage = method == 'GET' && (accept == null || accept.trim().isEmpty || accept.contains('text/html'));
  return wantsPage ? uri : Uri(scheme: uri.scheme, host: uri.host, port: uri.hasPort ? uri.port : null, path: '/');
}

/// The ops that touch the network or pages. Runs inside the extension's worker isolate, so
/// page text and parsed documents stay there; JS only gets what it selects.
class NetHost extends JsLocalHost {
  final NetConfig config;
  final Credentials creds;
  final HttpClient _client;
  final CookieJar _jar;
  final _pages = <int, _Page>{};
  final _strings = <({String html, dom.Document doc})>[];
  final _hosts = <String, _HostQueue>{};
  final _windows = <int, _Window>{};
  final Map<String, String> _agents;
  final List<String> _reach;
  final Map<String, Uint8List> _files;
  int _nextPage = 1;

  NetHost(NetSetup setup)
      : config = setup.config,
        _reach = setup.reach,
        _files = setup.files,
        creds = setup.credentials,
        _agents = {...setup.agents},
        _jar = CookieJar.fromJson(setup.cookies),
        _client = netClient(setup.config);

  /// The browser's User-Agent for [host] once a check was passed there: Cloudflare ties its
  /// clearance cookie to it.
  String agentFor(String host) => _checkAgent(host) ?? config.userAgent;

  /// The User-Agent of the browser that passed a check for [host], if one did. It goes with
  /// every request there, even over one the script set: any other voids the pass.
  String? _checkAgent(String host) {
    final h = host.toLowerCase();
    for (final e in _agents.entries) {
      if (h == e.key || h.endsWith('.${e.key}')) return e.value;
    }
    return null;
  }

  static JsLocalHost create(Object? setup) => NetHost(setup as NetSetup);

  @override
  void close() => _client.close(force: true);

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
        _pages.remove(args[0]);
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
          // Only into a sign-in cookie, which scripts can't read back.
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
        // From the prelude, after the app passed a browser check for this URL.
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
          // Also for the domain the pass cookie covers: the site's other hosts send that cookie too.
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
    // Placeholders are URL-safe, so the host can be read before they are filled in.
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
      final location = res.headers.value(HttpHeaders.locationHeader);
      if (follow && const {301, 302, 303, 307, 308}.contains(res.statusCode) && location != null && hops < 10) {
        await res.drain<void>().catchError((_) {});
        uri = uri.resolve(location);
        _checkReach(uri);
        if (_checkAgent(uri.host) case final a?) {
          headers['user-agent'] = a;
        } else if (!scriptAgent) {
          headers['user-agent'] = config.userAgent;
        }
        if ((res.statusCode == 303 && method != 'HEAD') || ((res.statusCode == 301 || res.statusCode == 302) && method == 'POST')) {
          method = 'GET';
          sendBody = null;
          headers.remove('content-type');
        }
        if (!creds.allows(uri)) {
          // Like a browser dropping Authorization on a cross-site redirect.
          secretHeaders.forEach(headers.remove);
          secretHeaders.clear();
          if (sendBody != null && inBody) throw _refused(uri);
        }
        continue;
      }
      final bytes = await _readBody(res, timeout);
      final secrets = _secretValues();
      final text = _decode(bytes, res.headers.contentType);
      final masked = creds.mask(text, secrets);
      final id = _keep(_Page(masked, masked == text ? bytes : null));
      final check = isBrowserCheck(res.statusCode, res.headers, text);
      return {
        'status': res.statusCode,
        if (check) 'check': true,
        if (check) 'checkAt': creds.mask(checkPage(uri, method, headers['accept']).toString(), secrets),
        'url': creds.mask(uri.toString(), secrets),
        'headers': {
          for (final n in _headerNames(res.headers))
            if (n != 'set-cookie') n: creds.mask(res.headers[n]!.join(', '), secrets),
        },
        'page': id,
      };
    }
  }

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

  /// Secret values the script must not see, with the placeholders it knows them by. Short
  /// sign-in cookies (account ids) are left alone, since pages show them anyway.
  List<(String, String)> _secretValues() => [
        for (final (i, v) in creds.values.indexed)
          if (v.length >= 6) (v, creds.placeholder(i)),
        for (final c in _jar.all)
          if (c.value.length >= 16 && creds.isLoginCookie(c.name, c.domain))
            (c.value, creds.cookiePlaceholder(creds.loginCookies.indexOf(c.name))),
      ];

  /// What `host.cookies.get(url)` returns: the cookies a request to [uri] would send, with
  /// sign-in cookies as placeholders.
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

  Future<HttpClientResponse> _send(
      String method, Uri uri, Map<String, String> headers, List<int>? body, bool useJar, Duration timeout) async {
    try {
      final req = await _client.openUrl(method, uri).timeout(timeout);
      req.followRedirects = false;
      headers.forEach(req.headers.set);
      if (useJar) {
        final cookies = [
          for (final c in _jar.matching(uri))
            // Sign-in cookies only travel encrypted; a value holding a placeholder came from
            // a script trying to get it filled in, so it never goes out.
            if (!creds.mentions(c.value) && (uri.isScheme('https') || !creds.isLoginCookie(c.name, c.domain)))
              '${c.name}=${c.value}',
        ].join('; ');
        if (cookies.isNotEmpty) {
          final own = headers['cookie'];
          req.headers.set(HttpHeaders.cookieHeader, own == null ? cookies : '$own; $cookies');
        }
      }
      if (body != null) {
        req.contentLength = body.length;
        req.add(body);
      }
      final res = await req.close().timeout(timeout);
      if (useJar) _changed(_jar.save(uri, res.headers[HttpHeaders.setCookieHeader] ?? const []));
      return res;
    } on TimeoutException {
      throw JsHostError('timeout', '${uri.host} did not answer in ${timeout.inSeconds} s');
    } on SocketException catch (e) {
      throw JsHostError('network', 'Could not reach ${uri.host}: ${e.osError?.message ?? e.message}');
    } on HandshakeException catch (e) {
      // The OS error says why (an untrusted or expired certificate, a name mismatch).
      final why = e.osError?.message.trim().replaceFirst(RegExp(r'\s*\([^()]*\.cc:\d+\)$'), '');
      throw JsHostError('network', 'Secure connection to ${uri.host} failed: ${e.message}${why == null || why.isEmpty ? '' : ' ($why)'}');
    } on HttpException catch (e) {
      throw JsHostError('network', '${uri.host}: ${e.message}');
    }
  }

  Future<Uint8List> _readBody(HttpClientResponse res, Duration timeout) async {
    final out = BytesBuilder(copy: false);
    try {
      await for (final chunk in res.timeout(timeout)) {
        out.add(chunk);
        if (out.length > config.maxBody) {
          throw JsHostError('tooLarge', 'The response is larger than ${config.maxBody >> 20} MB');
        }
      }
    } on TimeoutException {
      throw JsHostError('timeout', 'The response stopped arriving');
    } on HttpException catch (e) {
      throw JsHostError('network', e.message);
    }
    return out.takeBytes();
  }

  static Iterable<String> _headerNames(HttpHeaders h) {
    final names = <String>[];
    h.forEach((name, _) => names.add(name));
    return names;
  }

  static String _decode(List<int> bytes, ContentType? type) {
    final enc = Encoding.getByName(type?.charset?.toLowerCase());
    if (enc == null || enc == utf8) return utf8.decode(bytes, allowMalformed: true);
    try {
      return enc.decode(bytes);
    } on FormatException {
      return utf8.decode(bytes, allowMalformed: true);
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
    return (null, null);
  }

  /// URL-encoded form; list values repeat the key.
  static String encodeForm(Map<Object?, Object?> form) => [
        for (final e in form.entries)
          for (final v in e.value is List ? e.value as List : [e.value])
            if (v != null) '${Uri.encodeQueryComponent('${e.key}')}=${Uri.encodeQueryComponent('$v')}',
      ].join('&');

  /// Waits for a free slot on the host, then for every rate limit [uri] falls under.
  Future<T> _limited<T>(Uri uri, Future<T> Function() f) {
    final h = uri.host.toLowerCase();
    final site = config.rateLimits.where((l) => l.path == null && l.covers(h)).firstOrNull;
    final windows = [
      for (final (i, l) in config.rateLimits.indexed)
        if (l.appliesTo(uri)) _windows.putIfAbsent(i, () => _Window(l)),
    ];
    return _hosts.putIfAbsent(site?.host ?? h, () => _HostQueue(config.perHost)).run(() async {
      final now = DateTime.now();
      var start = now;
      for (final w in windows) {
        final t = w.earliest(now);
        if (t.isAfter(start)) start = t;
      }
      for (final w in windows) {
        w.take(start);
      }
      if (start.isAfter(now)) {
        // So the app can say why nothing is happening.
        post(['waiting', start.millisecondsSinceEpoch]);
        await Future<void>.delayed(start.difference(now));
      }
      return f();
    });
  }

  int _keep(_Page p) {
    final id = _nextPage++;
    _pages[id] = p;
    while (_pages.length > config.keepPages) {
      _pages.remove(_pages.keys.first);
    }
    return id;
  }

  _Page _page(Object? id) =>
      _pages[id] ?? (throw JsHostError('pageGone', 'That page is no longer kept; fetch it again'));

  /// Without [fields]: each match as `{text, html, attrs}`. With fields (`{name: 'sub selector'}`,
  /// `'sel@attr'` for an attribute, `['sel']` for all matches, `''` for the match itself), each
  /// match as an object of just those strings.
  List<Map<String, Object?>> select(Object? target, String selector, Map<Object?, Object?>? fields) {
    final doc = switch (target) {
      num id => _page(id).doc,
      String html => _parseString(html),
      _ => throw JsHostError('badTarget', 'select needs a fetched response or an HTML string'),
    };
    final List<dom.Element> matches;
    try {
      matches = doc.querySelectorAll(selector);
    } catch (e) {
      throw JsHostError('badSelector', 'Bad selector "$selector"');
    }
    if (fields == null) {
      return [
        for (final e in matches)
          {
            'text': e.text.trim(),
            'html': e.outerHtml,
            'attrs': {for (final a in e.attributes.entries) '${a.key}': a.value},
          },
      ];
    }
    return [
      for (final e in matches)
        {
          for (final f in fields.entries)
            '${f.key}': switch (f.value) {
              List l when l.isNotEmpty => [for (final hit in _query(e, '${l.first}', all: true)) _read(hit, '${l.first}')],
              final v => _query(e, '$v').map((hit) => _read(hit, '$v')).firstOrNull,
            },
        },
    ];
  }

  static Iterable<dom.Element> _query(dom.Element root, String field, {bool all = false}) {
    final at = field.lastIndexOf('@');
    final sel = (at >= 0 ? field.substring(0, at) : field).trim();
    if (sel.isEmpty) return [root];
    try {
      return all ? root.querySelectorAll(sel) : [?root.querySelector(sel)];
    } catch (_) {
      throw JsHostError('badSelector', 'Bad selector "$sel"');
    }
  }

  static String? _read(dom.Element e, String field) {
    final at = field.lastIndexOf('@');
    return at >= 0 ? e.attributes[field.substring(at + 1)] : e.text.trim();
  }

  dom.Document _parseString(String html) {
    for (final d in _strings) {
      if (identical(d.html, html) || d.html == html) return d.doc;
    }
    final doc = html_parser.parse(html);
    _strings.insert(0, (html: html, doc: doc));
    if (_strings.length > 2) _strings.removeLast();
    return doc;
  }
}

class _Page {
  final String text;

  /// The body as it came, unless a secret had to be masked out of it.
  final Uint8List? bytes;
  dom.Document? _doc;
  _Page(this.text, [this.bytes]);
  dom.Document get doc => _doc ??= html_parser.parse(text);
}

/// At most [slots] requests at once, and starts at least [gap] apart.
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

/// At most [RateLimit.requests] starts in any [RateLimit.per]. Starts stay in order, so a
/// request held back by another limit also holds back later ones under this limit.
class _Window {
  final RateLimit limit;
  final _starts = Queue<DateTime>();
  _Window(this.limit);

  DateTime earliest(DateTime from) {
    var t = from;
    if (_starts.isNotEmpty && _starts.last.isAfter(t)) t = _starts.last;
    if (_starts.length >= limit.requests) {
      final free = _starts.elementAt(_starts.length - limit.requests).add(limit.per);
      if (free.isAfter(t)) t = free;
    }
    return t;
  }

  void take(DateTime at) {
    _starts.addLast(at);
    while (_starts.length > limit.requests) {
      _starts.removeFirst();
    }
  }
}

/// Cookies the sites set, per extension. The worker keeps the live one; the app keeps a copy
/// ([toJson]) to restore it on the next start.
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

  /// Stores the `Set-Cookie` headers of a response from [uri]. Whether anything changed.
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

  /// Stores one cookie given as `{name, value, domain?, path?, secure?, expires? (ms since
  /// 1970), maxAge? (s)}`, as if [uri] had set it. Throws [FormatException] when it is not
  /// a cookie [uri] could set.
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

  /// Removes every cookie, or those a request to [uri]'s host would carry.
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

  /// The cookies a request to [uri] carries, longest path first.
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

  /// The sign-in cookie [name] as a request to [host] should see it: the one set for that
  /// host, else one set for any host the extension signs in to.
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

  /// Null for a session cookie; those are kept too, as an app has no session to end.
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
