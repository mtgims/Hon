import 'dart:async';
import 'dart:convert';

import 'package:qjs/qjs.dart';

import 'net.dart';

/// Why an extension call failed. [code] is one of the fixed ones below or whatever the
/// extension passed to `host.error(code, message)` (for example `login`).
class ExtensionException implements Exception {
  final String code;
  final String message;

  /// The script's stack, when there is one.
  final String? details;
  ExtensionException(this.code, this.message, {this.details});

  static const script = 'script', timeout = 'timeout', stopped = 'stopped', outOfMemory = 'outOfMemory', load = 'load';

  @override
  String toString() => message;
}

/// The `host.cache` of every extension, shared so it outlives engines (each extension sees
/// only its own keys). In memory; gone when the app quits.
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

/// What JS sees as `host`, set up before the extension's code.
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
  Response.prototype.select = function (selector, fields) { return host.select(this, selector, fields); };
  function target(t) { return t instanceof Response ? t.page : t; }
  globalThis.host = {
    settings: {},
    fetch: function (url, options) {
      return op('fetch', [String(url), options || {}]).then(function (r) { return new Response(r); });
    },
    select: function (from, selector, fields) {
      return op('select', fields ? [target(from), String(selector), fields] : [target(from), String(selector)]);
    },
    cache: {
      get: function (key) { return op('cacheGet', [String(key)]); },
      set: function (key, value, seconds) { return op('cacheSet', [String(key), value === undefined ? null : value, seconds || 600]); },
    },
    sleep: function (ms) { return op('sleep', [ms]); },
    log: __qjs.log,
    error: error,
  };
})();
''';

final _idPattern = RegExp(r'^[a-z0-9][a-z0-9._-]{1,99}$');
final _methodPattern = RegExp(r'^[A-Za-z_$][\w$]*$');

/// One installed extension: a JavaScript file that sets a global `extension` object. The
/// engine starts on the first call and shuts down after [idleTimeout] without calls, so an
/// unused extension costs nothing.
class Extension {
  final String code;
  final Map<String, Object?> manifest;
  final ExtensionCache cache;
  final NetConfig net;
  final JsLimits limits;
  final Duration callTimeout;
  final Duration idleTimeout;
  final void Function(String line)? onLog;
  Map<String, Object?> _settings;

  JsWorker? _worker;
  Future<JsWorker>? _starting;
  Timer? _idle;
  int _inFlight = 0;
  bool _disposed = false;

  Extension({
    required this.code,
    required this.manifest,
    required this.cache,
    Map<String, Object?> settings = const {},
    this.net = const NetConfig(),
    this.limits = const JsLimits(),
    this.callTimeout = const Duration(seconds: 60),
    this.idleTimeout = const Duration(minutes: 2),
    this.onLog,
  }) : _settings = settings;

  String get id => manifest['id'] as String;
  String get name => '${manifest['name'] ?? id}';
  bool get running => _worker != null;

  /// The user's settings with the manifest's defaults filled in, as JS sees them.
  Map<String, Object?> get settings => {
        for (final s in (manifest['settings'] as List?) ?? const [])
          if (s is Map && s['key'] is String && s.containsKey('default')) s['key'] as String: s['default'],
        ..._settings,
      };

  /// Takes effect from the next call (a running engine is stopped).
  set settings(Map<String, Object?> value) {
    _settings = value;
    unawaited(shutdown());
  }

  /// Calls `extension[method](...args)` and returns its JSON result.
  Future<Object?> call(String method, [List<Object?> args = const []]) async {
    if (!_methodPattern.hasMatch(method)) throw ArgumentError.value(method, 'method');
    _idle?.cancel();
    _inFlight++;
    try {
      final w = await _start();
      return await w.call('extension.$method', args, callTimeout);
    } on JsException catch (e) {
      throw _wrap(e);
    } finally {
      _inFlight--;
      _scheduleIdle();
    }
  }

  /// Interrupts every call now. The engine stays up for the next one.
  void stop() => _worker?.stop();

  /// Stops the engine; the next call starts a fresh one.
  Future<void> shutdown() async {
    _idle?.cancel();
    JsWorker? w = _worker;
    if (w == null && _starting != null) {
      try {
        w = await _starting;
      } catch (_) {}
    }
    _worker = null;
    _starting = null;
    await w?.dispose();
  }

  Future<void> dispose() async {
    _disposed = true;
    await shutdown();
  }

  Future<JsWorker> _start() {
    if (_disposed) throw StateError('Extension disposed');
    final w = _worker;
    if (w != null && !w.closed) return Future.value(w);
    return _starting ??= _spawn(code, manifest, settings, net, limits, _host, onLog).then((w) {
      _worker = w;
      _starting = null;
      return w;
    }, onError: (Object e) {
      _starting = null;
      throw e;
    });
  }

  Future<Object?> _host(String op, List<Object?> args) async {
    switch (op) {
      case 'cacheGet':
        return cache.get('$id\n${args[0]}');
      case 'cacheSet':
        final seconds = ((args.elementAtOrNull(2) as num?) ?? 600).toInt().clamp(1, 7 * 86400);
        cache.set('$id\n${args[0]}', args.elementAtOrNull(1), Duration(seconds: seconds));
        return null;
    }
    throw JsHostError('unknownOp', 'Unknown host call $op');
  }

  void _scheduleIdle() {
    _idle?.cancel();
    if (_inFlight > 0 || _worker == null) return;
    _idle = Timer(idleTimeout, () => unawaited(shutdown()));
  }

  static Future<JsWorker> _spawn(String code, Map<String, Object?> manifest, Map<String, Object?> settings, NetConfig net,
      JsLimits limits, JsHostHandler? host, void Function(String)? onLog) {
    final limitsFromManifest = [
      for (final r in (manifest['rateLimits'] as List?) ?? const []) ?RateLimit.fromJson(r),
    ];
    return JsWorker.spawn(code,
        name: '${manifest['id'] ?? 'extension'}.js',
        setup: [('<host>', _hostJs), ('<settings>', 'host.settings = ${jsonEncode(settings)};')],
        limits: limits,
        host: host,
        local: NetHost.create,
        localConfig: net.copyWith(rateLimits: [...limitsFromManifest, ...net.rateLimits]),
        onLog: onLog);
  }

  /// Loads [code] in a throwaway engine and returns its checked manifest.
  static Future<Map<String, Object?>> readManifest(String code) async {
    JsWorker? w;
    try {
      w = await _spawn(code, const {}, const {}, const NetConfig(), const JsLimits(slice: Duration(seconds: 2)), null, null);
      final m = await w.eval('typeof extension === "object" && extension !== null ? extension.manifest : null');
      return checkManifest(m);
    } on JsException catch (e) {
      throw ExtensionException(ExtensionException.load, 'The extension failed to load: ${e.message.split('\n').first}',
          details: e.message);
    } finally {
      await w?.dispose();
    }
  }

  static Map<String, Object?> checkManifest(Object? m) {
    void bad(String why) => throw ExtensionException(ExtensionException.load, 'Not a valid extension: $why');
    if (m is! Map) bad('it sets no extension.manifest');
    final man = (m as Map).cast<String, Object?>();
    final id = man['id'];
    if (id is! String || !_idPattern.hasMatch(id)) bad('manifest.id must be lowercase letters, digits, dots, dashes');
    if (man['name'] is! String || (man['name'] as String).trim().isEmpty) bad('manifest.name is missing');
    if (man['version'] is! String || !RegExp(r'^\d+\.\d+\.\d+').hasMatch(man['version'] as String)) {
      bad('manifest.version must look like 1.2.3');
    }
    final limits = man['rateLimits'];
    if (limits != null && (limits is! List || limits.any((r) => RateLimit.fromJson(r) == null))) {
      bad('manifest.rateLimits entries need host, requests and seconds');
    }
    return man;
  }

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
