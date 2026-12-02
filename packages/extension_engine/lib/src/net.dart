import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:qjs/qjs.dart';

/// A request budget for one site and its subdomains.
class RateLimit {
  final String host;
  final int requests;
  final Duration per;
  const RateLimit(this.host, this.requests, this.per);

  bool covers(String h) => h == host || h.endsWith('.$host');

  Duration get gap => per ~/ max(1, requests);

  static RateLimit? fromJson(Object? j) {
    if (j is! Map) return null;
    final host = '${j['host'] ?? ''}'.toLowerCase();
    final n = j['requests'], s = j['seconds'];
    if (host.isEmpty || n is! num || s is! num || n <= 0 || s <= 0) return null;
    return RateLimit(host, n.toInt(), Duration(milliseconds: (s * 1000).round()));
  }

  Map<String, Object?> toJson() => {'host': host, 'requests': requests, 'seconds': per.inMilliseconds / 1000};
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

  const NetConfig({
    this.userAgent = 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0 Safari/537.36',
    this.proxy,
    this.rateLimits = const [],
    this.perHost = 4,
    this.maxBody = 16 << 20,
    this.keepPages = 8,
  });

  NetConfig copyWith({List<RateLimit>? rateLimits}) => NetConfig(
      userAgent: userAgent, proxy: proxy, rateLimits: rateLimits ?? this.rateLimits, perHost: perHost, maxBody: maxBody, keepPages: keepPages);
}

/// The ops that touch the network or pages. Runs inside the extension's worker isolate, so
/// page text and parsed documents stay there; JS only gets what it selects.
class NetHost extends JsLocalHost {
  final NetConfig config;
  final HttpClient _client;
  final _jar = CookieJar();
  final _pages = <int, _Page>{};
  final _strings = <({String html, dom.Document doc})>[];
  final _hosts = <String, _HostQueue>{};
  int _nextPage = 1;

  NetHost(this.config) : _client = HttpClient() {
    _client
      ..userAgent = null
      ..autoUncompress = true
      ..connectionTimeout = const Duration(seconds: 20);
    final proxy = config.proxy;
    if (proxy != null && proxy.isNotEmpty) _client.findProxy = (_) => 'PROXY $proxy';
  }

  static JsLocalHost create(Object? config) => NetHost(config as NetConfig);

  @override
  void close() => _client.close(force: true);

  static const _ops = {'fetch', 'body', 'json', 'select', 'sleep', 'release'};

  @override
  bool handles(String op) => _ops.contains(op);

  @override
  Future<Object?> run(String op, List<Object?> args) async {
    switch (op) {
      case 'fetch':
        return fetch('${args[0]}', (args.elementAtOrNull(1) as Map?) ?? const {});
      case 'body':
        return _page(args[0]).text;
      case 'json':
        try {
          return jsonDecode(_page(args[0]).text);
        } on FormatException catch (e) {
          throw JsHostError('badJson', 'The response is not JSON: ${e.message}');
        }
      case 'select':
        return select(args[0], '${args[1]}', args.elementAtOrNull(2) as Map?);
      case 'release':
        _pages.remove(args[0]);
        return null;
      case 'sleep':
        await Future<void>.delayed(Duration(milliseconds: ((args.firstOrNull as num?) ?? 0).toInt().clamp(0, 60000)));
        return null;
    }
    throw JsHostError('unknownOp', 'Unknown host call $op');
  }

  Future<Map<String, Object?>> fetch(String url, Map<Object?, Object?> options) async {
    final parsed = Uri.tryParse(url);
    if (parsed == null || !(parsed.isScheme('http') || parsed.isScheme('https')) || parsed.host.isEmpty) {
      throw JsHostError('badUrl', 'Only http and https links can be fetched: $url');
    }
    var uri = parsed;
    final query = options['query'];
    if (query is Map && query.isNotEmpty) {
      uri = uri.replace(queryParameters: {
        ...uri.queryParametersAll,
        for (final e in query.entries)
          if (e.value != null) '${e.key}': e.value is List ? [for (final v in e.value as List) '$v'] : ['${e.value}'],
      });
    }
    final headers = <String, String>{'user-agent': config.userAgent};
    if (options['headers'] case final Map h) {
      for (final e in h.entries) {
        headers['${e.key}'.toLowerCase()] = '${e.value}';
      }
    }
    final (body, contentType) = _body(options);
    if (contentType != null) headers.putIfAbsent('content-type', () => contentType);
    var method = ('${options['method'] ?? (body != null ? 'POST' : 'GET')}').toUpperCase();
    final timeout = Duration(milliseconds: ((options['timeout'] as num?) ?? 15000).toInt().clamp(1000, 120000));
    final useJar = options['cookies'] != false;
    final follow = options['redirect'] != 'manual';

    var sendBody = body;
    for (var hops = 0;; hops++) {
      final res = await _limited(uri.host, () => _send(method, uri, headers, sendBody, useJar, timeout));
      final location = res.headers.value(HttpHeaders.locationHeader);
      if (follow && res.isRedirect && location != null && hops < 10) {
        await res.drain<void>().catchError((_) {});
        uri = uri.resolve(location);
        if (res.statusCode == 303 || ((res.statusCode == 301 || res.statusCode == 302) && method == 'POST')) {
          method = 'GET';
          sendBody = null;
          headers.remove('content-type');
        }
        continue;
      }
      final bytes = await _readBody(res, timeout);
      final id = _keep(_Page(_decode(bytes, res.headers.contentType)));
      return {
        'status': res.statusCode,
        'url': uri.toString(),
        'headers': {
          for (final n in _headerNames(res.headers))
            if (n != 'set-cookie') n: res.headers[n]!.join(', '),
        },
        'page': id,
      };
    }
  }

  Future<HttpClientResponse> _send(
      String method, Uri uri, Map<String, String> headers, List<int>? body, bool useJar, Duration timeout) async {
    try {
      final req = await _client.openUrl(method, uri).timeout(timeout);
      req.followRedirects = false;
      headers.forEach(req.headers.set);
      if (useJar) {
        final cookies = _jar.header(uri);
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
      if (useJar) _jar.save(uri, res.headers[HttpHeaders.setCookieHeader] ?? const []);
      return res;
    } on TimeoutException {
      throw JsHostError('timeout', '${uri.host} did not answer in ${timeout.inSeconds} s');
    } on SocketException catch (e) {
      throw JsHostError('network', 'Could not reach ${uri.host}: ${e.osError?.message ?? e.message}');
    } on HandshakeException catch (e) {
      throw JsHostError('network', 'Secure connection to ${uri.host} failed: ${e.message}');
    } on HttpException catch (e) {
      throw JsHostError('network', '${uri.host}: ${e.message}');
    }
  }

  Future<List<int>> _readBody(HttpClientResponse res, Duration timeout) async {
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

  static (List<int>?, String?) _body(Map<Object?, Object?> o) {
    if (o.containsKey('json')) return (utf8.encode(jsonEncode(o['json'])), 'application/json');
    if (o['form'] case final Map form) return (utf8.encode(encodeForm(form)), 'application/x-www-form-urlencoded');
    if (o['multipart'] case final Map parts) {
      final boundary = 'ext${Random().nextInt(1 << 32).toRadixString(16)}${DateTime.now().microsecondsSinceEpoch}';
      final b = StringBuffer();
      for (final e in parts.entries) {
        b.write('--$boundary\r\ncontent-disposition: form-data; name="${'${e.key}'.replaceAll('"', '%22')}"\r\n\r\n${e.value}\r\n');
      }
      b.write('--$boundary--\r\n');
      return (utf8.encode(b.toString()), 'multipart/form-data; boundary=$boundary');
    }
    if (o['body'] case final String s) return (utf8.encode(s), null);
    return (null, null);
  }

  /// URL-encoded form; list values repeat the key.
  static String encodeForm(Map<Object?, Object?> form) => [
        for (final e in form.entries)
          for (final v in e.value is List ? e.value as List : [e.value])
            if (v != null) '${Uri.encodeQueryComponent('${e.key}')}=${Uri.encodeQueryComponent('$v')}',
      ].join('&');

  Future<T> _limited<T>(String host, Future<T> Function() f) {
    final h = host.toLowerCase();
    final limit = config.rateLimits.where((l) => l.covers(h)).firstOrNull;
    return _hosts.putIfAbsent(limit?.host ?? h, () => _HostQueue(config.perHost, limit?.gap ?? Duration.zero)).run(f);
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
  dom.Document? _doc;
  _Page(this.text);
  dom.Document get doc => _doc ??= html_parser.parse(text);
}

/// At most [slots] requests at once, and starts at least [gap] apart.
class _HostQueue {
  final int slots;
  final Duration gap;
  int _busy = 0;
  final _waiting = Queue<Completer<void>>();
  DateTime _nextStart = DateTime.fromMillisecondsSinceEpoch(0);

  _HostQueue(this.slots, this.gap);

  Future<T> run<T>(Future<T> Function() f) async {
    if (_busy >= slots) {
      final c = Completer<void>();
      _waiting.add(c);
      await c.future;
    } else {
      _busy++;
    }
    try {
      if (gap > Duration.zero) {
        final now = DateTime.now();
        final start = _nextStart.isAfter(now) ? _nextStart : now;
        _nextStart = start.add(gap);
        if (start.isAfter(now)) await Future<void>.delayed(start.difference(now));
      }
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

/// Cookies the sites set, per extension, kept in memory for the life of the worker.
class CookieJar {
  final _cookies = <String, _Cookie>{};

  void save(Uri uri, List<String> setCookie) {
    for (final raw in setCookie) {
      final Cookie c;
      try {
        c = Cookie.fromSetCookieValue(raw);
      } catch (_) {
        continue;
      }
      final host = uri.host.toLowerCase();
      var domain = (c.domain ?? '').toLowerCase();
      if (domain.startsWith('.')) domain = domain.substring(1);
      final hostOnly = domain.isEmpty;
      if (hostOnly) {
        domain = host;
      } else if (!(host == domain || host.endsWith('.$domain'))) {
        continue;
      }
      final path = (c.path?.startsWith('/') ?? false) ? c.path! : _defaultPath(uri);
      final expires = c.maxAge != null ? DateTime.now().add(Duration(seconds: c.maxAge!)) : c.expires;
      final key = '$domain|$path|${c.name}';
      if (expires != null && !expires.isAfter(DateTime.now())) {
        _cookies.remove(key);
        continue;
      }
      _cookies[key] = _Cookie(c.name, c.value, domain, hostOnly, path, c.secure, expires);
    }
  }

  String header(Uri uri) {
    final host = uri.host.toLowerCase(), now = DateTime.now();
    final path = uri.path.isEmpty ? '/' : uri.path;
    _cookies.removeWhere((_, c) => c.expires != null && !c.expires!.isAfter(now));
    final hits = _cookies.values.where((c) =>
        (c.hostOnly ? host == c.domain : (host == c.domain || host.endsWith('.${c.domain}'))) &&
        (path == c.path || path.startsWith(c.path.endsWith('/') ? c.path : '${c.path}/')) &&
        (!c.secure || uri.isScheme('https')));
    final sorted = hits.toList()..sort((a, b) => b.path.length.compareTo(a.path.length));
    return sorted.map((c) => '${c.name}=${c.value}').join('; ');
  }

  static String _defaultPath(Uri uri) {
    final p = uri.path;
    final i = p.lastIndexOf('/');
    return i <= 0 ? '/' : p.substring(0, i);
  }
}

class _Cookie {
  final String name, value, domain, path;
  final bool hostOnly, secure;
  final DateTime? expires;
  _Cookie(this.name, this.value, this.domain, this.hostOnly, this.path, this.secure, this.expires);
}
