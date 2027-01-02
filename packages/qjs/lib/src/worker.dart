import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'engine.dart';
import 'timers.dart';

/// Answers `__qjs.op(name, args)` on the spawning isolate. Throwing rejects the script's
/// promise; a [JsHostError] also sets the error's `code`.
typedef JsHostHandler = Future<Object?> Function(String op, List<Object?> args);

/// Answers ops inside the worker isolate, next to the engine, so pages and parsed documents
/// never cross isolates. Unhandled ops go to the [JsHostHandler]. Lives as long as the worker,
/// across engine restarts.
abstract class JsLocalHost {
  void Function(Object? message)? _post;

  bool handles(String op);
  Future<Object?> run(String op, List<Object?> args);

  /// To the worker's `onLocalMessage` on the spawning isolate. Dropped before the worker starts.
  void post(Object? message) => _post?.call(message);

  /// Close sockets and timers here, or the isolate can't exit.
  void close() {}
}

/// Runs inside the worker, so it must be sendable (top-level, static, or holding only what is).
/// The config is what [JsWorker.spawn] was given.
typedef JsLocalHostFactory = JsLocalHost Function(Object? config);

/// Where workers run.
abstract interface class JsHome {
  /// Starts a worker's isolate from [boot], plain values that any isolate of the process can be
  /// sent. [exit] is told once that isolate ends. Throws [JsHomeLost] when it can't tell whether
  /// one started, any other error when none did.
  Future<void> start(List<Object?> boot, SendPort exit);
}

/// The home stopped answering; a worker asked of it may still start.
class JsHomeLost implements Exception {
  const JsHomeLost();

  @override
  String toString() => 'Where scripts run stopped answering';
}

/// Beside this isolate, sharing its heap: a collection there stops this isolate too.
class JsHere implements JsHome {
  final JsLocalHostFactory? local;

  /// As in [JsEngine]: only in an isolate group that runs nothing but workers, since a group's
  /// isolates share their threads.
  final bool background;
  const JsHere([this.local, this.background = false]);

  @override
  Future<void> start(List<Object?> boot, SendPort exit) =>
      Isolate.spawn(_main, (boot, local, background), onExit: exit, errorsAreFatal: true);
}

/// Gives the script's error a `code` it can check.
class JsHostError implements Exception {
  final String code;
  final String message;
  JsHostError(this.code, this.message);

  @override
  String toString() => message;
}

/// JSON text parsed once inside the engine instead of decoded and encoded again on the way.
/// Invalid JSON rejects the promise with [code] and [message] plus the parser's reason.
class JsJsonText {
  final String text;
  final String code;
  final String message;
  const JsJsonText(this.text, {this.code = 'badJson', this.message = 'Not JSON'});
}

/// JSON text in native memory, followed by a 0 byte, that a script gets as its value without the
/// text passing through Dart. Only from a [JsLocalHost]; [release] is called once it was read or
/// is no longer needed.
class JsNativeJson {
  final Pointer<Uint8> data;
  final int length;
  final void Function() release;
  const JsNativeJson(this.data, this.length, this.release);
}

/// Bytes a script gets as a Uint8Array; a plain [Uint8List] arrives as an array of numbers.
class JsUint8Array {
  final Uint8List bytes;
  const JsUint8Array(this.bytes);
}

// Strings and bytes go in as they are, which for a big page is several times faster than
// escaping to JSON and parsing back.
const _asJson = 0, _asString = 1, _asBytes = 2, _asJsonText = 3, _asUint8Array = 4, _asNativeJson = 5;

// A typed array a script passes to the host travels as {"\u0000b": "<latin1>"}: far smaller and
// quicker to read than JSON numbers. It arrives as a Uint8List.
const _bytesKey = '\u0000b';
const _bytesMark = r'"\u0000b"';

Object? _unpack(Object? v) => switch (v) {
      Map m when m.length == 1 && m[_bytesKey] is String => Uint8List.fromList((m[_bytesKey] as String).codeUnits),
      Map m => {for (final e in m.entries) e.key: _unpack(e.value)},
      List l => [for (final x in l) _unpack(x)],
      _ => v,
    };

List<Object?> _opArgs(Object? args, String raw) =>
    ((raw.contains(_bytesMark) ? _unpack(args) : args) as List? ?? const []).cast();

/// [ok, kind, data, extra], sendable to the worker isolate.
List<Object?> _answer(String op, Object? v) {
  try {
    return switch (v) {
      String s => [true, _asString, s, null],
      Uint8List b => [true, _asBytes, b, null],
      JsUint8Array b => [true, _asUint8Array, b.bytes, null],
      JsJsonText j => [true, _asJsonText, j.text, [j.code, j.message]],
      JsNativeJson j => [true, _asNativeJson, j, null],
      final v => [true, _asJson, jsonEncode(v), null],
    };
  } on JsonUnsupportedObjectError {
    return [false, _asJson, jsonEncode(_hostFailure(StateError('The host answered $op with a value scripts cannot receive'))), null];
  }
}

List<Object?> _failed(Object e) => [false, _asJson, jsonEncode(_hostFailure(e)), null];

Map<String, Object?> _hostFailure(Object e) => {
      'message': switch (e) {
        JsHostError e => e.message,
        StateError e => e.message,
        ArgumentError e => '${e.message}',
        _ => '$e',
      },
      'code': e is JsHostError ? e.code : null,
    };

/// `__qjs.op(name, args)` asks the host and returns a promise; `__qjs.log(...)` logs.
const _prelude = r'''
(function () {
  var waiting = {}, next = 0, BYTES = '\u0000b';
  function send(m) { __qjs_send(JSON.stringify(m)); }
  function latin1(u) {
    var s = '';
    for (var i = 0; i < u.length; i += 8192) s += String.fromCharCode.apply(null, u.subarray(i, i + 8192));
    return s;
  }
  // Copies only what holds a typed array; the script's own objects stay as they are.
  function pack(v, depth) {
    if (v === null || typeof v !== 'object') return v;
    var o;
    if (ArrayBuffer.isView(v)) { o = {}; o[BYTES] = latin1(new Uint8Array(v.buffer, v.byteOffset, v.byteLength)); return o; }
    if (v instanceof ArrayBuffer) { o = {}; o[BYTES] = latin1(new Uint8Array(v)); return o; }
    if (depth > 8) return v;
    var out = null, k, x, p;
    if (Array.isArray(v)) {
      for (k = 0; k < v.length; k++) {
        x = v[k];
        if (x === null || typeof x !== 'object') continue;
        p = pack(x, depth + 1);
        if (p !== x) { if (!out) out = v.slice(); out[k] = p; }
      }
      return out || v;
    }
    for (k in v) {
      if (!Object.prototype.hasOwnProperty.call(v, k)) continue;
      x = v[k];
      if (x === null || typeof x !== 'object') continue;
      p = pack(x, depth + 1);
      if (p !== x) { if (!out) out = Object.assign({}, v); out[k] = p; }
    }
    return out || v;
  }
  function fail(e) {
    return {
      message: String(e && e.message !== undefined ? e.name + ': ' + e.message : e),
      stack: e && e.stack ? String(e.stack) : '',
      code: e && e.code != null ? String(e.code) : null,
    };
  }
  globalThis.__qjs = {
    op: function (name, args) {
      return new Promise(function (resolve, reject) {
        var id = next++;
        waiting[id] = [resolve, reject];
        send({ t: 'op', id: id, op: String(name), args: args === undefined ? [] : pack(args, 0) });
      });
    },
    log: function () { send({ t: 'log', args: Array.prototype.map.call(arguments, String) }); },
  };
  globalThis.__qjs_settle = function (id, ok, value) {
    var w = waiting[id];
    delete waiting[id];
    if (!w) return;
    if (ok) return w[0](value);
    var e = new Error(String(value && value.message !== undefined ? value.message : value));
    if (value && value.code) e.code = value.code;
    w[1](e);
  };
  globalThis.__qjs_settle_json = function (id, code, message, text) {
    var v;
    try { v = JSON.parse(text); } catch (e) {
      return __qjs_settle(id, false, { message: message + ': ' + e.message, code: code });
    }
    __qjs_settle(id, true, v);
  };
  globalThis.__qjs_call = function (id, path, args) {
    Promise.resolve().then(function () {
      var parts = String(path).split('.'), self = globalThis, fn = globalThis;
      for (var i = 0; i < parts.length; i++) { self = fn; fn = fn == null ? undefined : fn[parts[i]]; }
      if (typeof fn !== 'function') throw new TypeError(path + ' is not a function');
      return fn.apply(self, args);
    }).then(function (v) {
      var json;
      try { json = JSON.stringify(v === undefined ? null : v); } catch (e) { send({ t: 'done', id: id, ok: false, error: fail(e) }); return; }
      __qjs_send('{"t":"done","id":' + id + ',"ok":true,"value":' + json + '}');
    }, function (e) {
      send({ t: 'done', id: id, ok: false, error: fail(e) });
    });
  };
})();
''';

/// The value of an answer, from its JSON.
typedef JsAnswerReader = Future<Object?> Function(String json);

/// A script in its own isolate. Calls are async and may overlap. One that runs past the slice
/// budget, runs out of memory or is stopped restarts the engine and fails every call in flight.
class JsWorker {
  final SendPort _to;
  final ReceivePort _from;
  final Future<void> _gone;
  final Pointer<Int32> _stop;
  final JsHostHandler? _host;
  final void Function(String line)? _log;
  final void Function(Object? message)? _onLocal;
  final JsAnswerReader? _readLong;
  final _pending = <int, Completer<Object?>>{};
  int _next = 0;
  int _stops = 0;
  bool _disposed = false;
  JsException? _broken;

  JsWorker._(this._to, this._from, this._gone, this._stop, this._host, this._log, this._onLocal, this._readLong) {
    _gone.then((_) {
      if (_disposed) return;
      _disposed = true;
      _failAll(_broken ?? _diedAlone());
    });
  }

  static JsException _diedAlone() => JsException(JsStatus.error, 'The script worker stopped unexpectedly');

  bool get closed => _disposed;

  static const longAnswer = 8 << 10;

  /// Loads [code] into a fresh engine after the [setup] scripts (name, code), which run first on
  /// every restart. [localConfig] goes to the [home]'s [JsLocalHost]: plain values, as in
  /// [JsHome.start]. [readLong] gives the value of an answer of [longAnswer] characters or more
  /// from its JSON, so that the caller's isolate needn't take in all of its objects at once.
  static Future<JsWorker> spawn(String code,
          {String name = 'script.js',
          List<(String, String)> setup = const [],
          JsLimits limits = const JsLimits(),
          JsHostHandler? host,
          JsHome home = const JsHere(),
          Object? localConfig,
          void Function(Object? message)? onLocalMessage,
          JsAnswerReader? readLong,
          void Function(String line)? onLog}) =>
      spawnUtf8(utf8.encode(code),
          name: name, setup: setup, limits: limits, host: host, home: home, localConfig: localConfig, onLocalMessage: onLocalMessage, readLong: readLong, onLog: onLog);

  /// As [spawn], for code already in UTF-8: half the memory of a string that isn't all Latin-1,
  /// here and in the worker, which keeps it for restarts.
  static Future<JsWorker> spawnUtf8(Uint8List code,
      {String name = 'script.js',
      List<(String, String)> setup = const [],
      JsLimits limits = const JsLimits(),
      JsHostHandler? host,
      JsHome home = const JsHere(),
      Object? localConfig,
      void Function(Object? message)? onLocalMessage,
      JsAnswerReader? readLong,
      void Function(String line)? onLog}) async {
    final stop = calloc<Int32>();
    final from = ReceivePort(), exit = ReceivePort();
    final boot = Completer<SendPort>(), gone = Completer<void>();
    late JsWorker w;
    from.listen((m) {
      if (!boot.isCompleted) {
        if (m is SendPort) return boot.complete(m);
        if (m is List && m[0] == 'loadError') {
          return boot.completeError(JsException(JsStatus.values[m[1] as int], m[2] as String, code: m[3] as String?));
        }
      }
      w._receive(m);
    });
    boot.future.ignore();
    // The worker reads the stop counter until its isolate is gone, however late that is.
    void free() {
      from.close();
      exit.close();
      calloc.free(stop);
    }

    exit.listen((_) {
      if (!boot.isCompleted) boot.completeError(_diedAlone());
      gone.complete();
      free();
    });
    try {
      await home.start([
        from.sendPort,
        [
          for (final (name, code) in [('<prelude>', _prelude), ...setup]) [name, code],
          [name, code],
        ],
        limits.memory,
        limits.stack,
        limits.slice.inMilliseconds,
        stop.address,
        localConfig,
        readLong != null,
      ], exit.sendPort);
    } on JsHomeLost {
      boot.future.then((to) => to.send(const ['dispose'])).ignore();
      rethrow;
    } catch (_) {
      free();
      rethrow;
    }
    final SendPort to;
    try {
      to = await boot.future;
    } catch (_) {
      await gone.future;
      rethrow;
    }
    if (gone.isCompleted) throw _diedAlone();
    return w = JsWorker._(to, from, gone.future, stop, host, onLog, onLocalMessage, readLong);
  }

  /// [path] like `extension.search`; promises are awaited.
  Future<Object?> call(String path, [List<Object?> args = const [], Duration? timeout]) {
    final id = _next++;
    final c = _pending[id] = Completer<Object?>();
    _send(['call', id, path, jsonEncode(args)]);
    if (timeout == null) return c.future;
    return c.future.timeout(timeout, onTimeout: () {
      _pending.remove(id);
      throw JsException(JsStatus.timeout, '$path took longer than ${timeout.inSeconds} s');
    });
  }

  /// Synchronous in the engine; promises it starts keep running.
  Future<Object?> eval(String code) => _request(['eval', _next, code]);

  /// Script heap, in bytes.
  Future<int> memoryUsed() async => (await _request(['memory', _next]) as num).toInt();

  /// Interrupts whatever is running and fails every call in flight. The engine restarts with the
  /// same code.
  void stop() {
    if (_disposed) return;
    // Only this side writes it. The worker restarts once per stop whether the interrupt or the
    // message gets there first, and tells the engine which stops it handled.
    _stop.value = ++_stops;
    _send(['stop', _stops]);
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _stop.value = 0x7fffffff; // past any stop the engine has seen
    _to.send(['dispose']);
    _failAll(JsException(JsStatus.stopped, 'Worker disposed'));
    await _gone.timeout(const Duration(seconds: 10), onTimeout: () {});
    _from.close();
  }

  Future<Object?> _request(List<Object?> m) {
    final id = _next++;
    final c = _pending[id] = Completer<Object?>();
    m[1] = id;
    _send(m);
    return c.future;
  }

  void _send(List<Object?> m) {
    if (_disposed) throw StateError('Worker disposed');
    _to.send(m);
  }

  void _failAll(JsException e) {
    final l = [..._pending.values];
    _pending.clear();
    for (final c in l) {
      if (!c.isCompleted) c.completeError(e);
    }
  }

  void _receive(Object? m) {
    if (m is! List) return;
    switch (m[0]) {
      case 'msg':
        _script(m[1] as int, m[2] as String);
      case 'done':
        _done((m[1] as Map).cast());
      case 'long':
        final read = _readLong!;
        _pending.remove(m[1])?.complete(Future.sync(() => read(m[2] as String)));
      case 'result':
        final c = _pending.remove(m[1]);
        if (c == null) return;
        m[2] == true ? c.complete(m[3]) : c.completeError(JsException(JsStatus.values[m[3] as int], m[4] as String));
      case 'local':
        _onLocal?.call(m[1]);
      case 'broken':
        // The isolate exits next, failing whatever is left with this.
        _broken = JsException(JsStatus.values[m[1] as int], m[2] as String);
      case 'reset':
        // Only what the old engine had received; later calls belong to the new one.
        final seen = m[3] as int;
        final e = JsException(JsStatus.values[m[1] as int], m[2] as String);
        for (final id in [..._pending.keys.where((id) => id <= seen)]) {
          _pending.remove(id)!.completeError(e);
        }
    }
  }

  void _done(Map<String, Object?> j) {
    final c = _pending.remove(j['id']);
    if (c == null) return;
    if (j['ok'] == true) return c.complete(j['value']);
    final err = (j['error'] as Map?) ?? const {};
    final stack = '${err['stack'] ?? ''}'.trim();
    c.completeError(JsException(JsStatus.error, stack.isEmpty ? '${err['message']}' : '${err['message']}\n$stack',
        code: err['code'] as String?));
  }

  void _script(int gen, String raw) {
    final Map<String, Object?> j;
    try {
      j = (jsonDecode(raw) as Map).cast();
    } on FormatException {
      return;
    }
    switch (j['t']) {
      case 'op':
        _op(gen, j['id'] as int, '${j['op']}', _opArgs(j['args'], raw));
      case 'log':
        _log?.call((j['args'] as List).join(' '));
    }
  }

  Future<void> _op(int gen, int id, String op, List<Object?> args) async {
    List<Object?> a;
    try {
      final h = _host ?? (throw JsHostError('unknownOp', 'This script has no host for $op'));
      final v = await h(op, args);
      a = _answer(op, v);
    } catch (e) {
      a = _failed(e);
    }
    if (_disposed) return;
    _to.send(['settle', gen, id, a]);
  }
}

// As the prelude writes a call's answer; its value goes up to the last brace.
final _answered = RegExp(r'\{"t":"done","id":(\d+),"ok":true,"value":');

void _main((List<Object?>, JsLocalHostFactory?, bool) start) {
  keepTimerWaiting();
  final (boot, makeLocal, background) = start;
  final [out as SendPort, scripts as List, memory as int, stack as int, slice as int, stopAddress as int, localConfig, longAsText as bool] = boot;
  final stop = Pointer<Int32>.fromAddress(stopAddress);
  final limits = JsLimits(memory: memory, stack: stack, slice: Duration(milliseconds: slice));
  final local = makeLocal?.call(localConfig);
  final inbox = ReceivePort();
  var gen = 0, seen = -1, stopsHandled = 0;
  var closed = false;
  late JsEngine js;

  // Loading ignores stops: a stop is for work in flight, and a half-loaded engine would serve the
  // next calls. A stop that came during the load stops the first thing run after it.
  void load() {
    js = JsEngine(limits: limits, background: background);
    for (final s in scripts) {
      final [name as String, code as Object] = s as List;
      code is Uint8List ? js.evalUtf8(code, name: name) : js.eval(code as String, name: name);
    }
    js.watchStops(stop, handled: stopsHandled);
  }

  late void Function(int g, int id, String op, List<Object?> args) runLocal;

  void forward() {
    for (final m in js.takeMessages()) {
      // The prelude writes op messages with "t" first.
      if (local != null && m.startsWith('{"t":"op"')) {
        final j = jsonDecode(m) as Map;
        final op = '${j['op']}';
        if (local.handles(op)) {
          runLocal(gen, j['id'] as int, op, _opArgs(j['args'], m));
          continue;
        }
      }
      if ((longAsText && m.length >= JsWorker.longAnswer ? _answered.matchAsPrefix(m) : null) case final a?) {
        out.send(['long', int.parse(a[1]!), m.substring(a.end, m.length - 1)]);
        continue;
      }
      // A call's answer can be long: read here, it holds up nothing on the other side.
      if (m.startsWith('{"t":"done"')) {
        final Object? j;
        try {
          j = jsonDecode(m);
        } on FormatException {
          continue;
        }
        out.send(['done', j]);
        continue;
      }
      out.send(['msg', gen, m]);
    }
  }

  void close() {
    closed = true;
    js.dispose();
    local?.close();
    inbox.close();
    // Host ops still pending (timers, sockets) would keep the isolate alive.
    Isolate.exit();
  }

  void restart(JsException e) {
    forward();
    js.dispose();
    gen++;
    // This restart answers every stop so far. The counter is only read here, so a stop raised
    // meanwhile isn't lost.
    final stops = stop.value;
    if (stops > stopsHandled) stopsHandled = stops;
    out.send(['reset', e.status.index, e.toString(), seen]);
    try {
      load();
    } on JsException catch (err) {
      // Same code that loaded before, but scripts can behave differently between runs.
      out.send(['broken', err.status.index, 'The script failed to start again: ${err.message}']);
      close();
    }
  }

  // After each step, hand over what the script posted and run its promise jobs, until it waits on
  // the host or runs out of work.
  void pump() {
    try {
      for (;;) {
        forward();
        if (!js.jobsPending) break;
        js.runJobs();
      }
    } on JsException catch (e) {
      if (e.fatal) restart(e);
    }
  }

  void settle(int id, List<Object?> a) {
    final [ok as bool, kind as int, data, extra] = a;
    try {
      switch (kind) {
        case _asString:
          js.callWithString('__qjs_settle', '[$id,true]', data as String);
        case _asBytes:
          js.callWithBytes('__qjs_settle', '[$id,true]', data as Uint8List);
        case _asUint8Array:
          js.callWithUint8Array('__qjs_settle', '[$id,true]', data as Uint8List);
        case _asJsonText:
          js.callWithString('__qjs_settle_json', jsonEncode([id, ...extra as List]), data as String);
        case _asNativeJson:
          final j = data as JsNativeJson;
          try {
            js.callWithNativeJson('__qjs_settle', '[$id,true]', j.data, j.length);
          } finally {
            j.release();
          }
        default:
          js.callJson('__qjs_settle', '[$id,$ok,$data]');
      }
    } on JsException catch (e) {
      if (e.fatal) return restart(e);
    }
    pump();
  }

  runLocal = (g, id, op, args) async {
    List<Object?> a;
    try {
      final v = await local!.run(op, args);
      a = _answer(op, v);
    } catch (e) {
      a = _failed(e);
    }
    if (closed || g != gen) {
      if (a[2] case JsNativeJson j) j.release();
      return;
    }
    settle(id, a);
  };

  try {
    load();
  } on JsException catch (e) {
    out.send(['loadError', e.status.index, e.message, e.code]);
    close();
  }
  out.send(inbox.sendPort);
  local?._post = (m) {
    if (!closed) out.send(['local', m]);
  };

  inbox.listen((m) {
    final l = m as List;
    if (l[0] == 'call' || l[0] == 'eval' || l[0] == 'memory') seen = l[1] as int;
    try {
      switch (l[0]) {
        case 'call':
          js.callJson('__qjs_call', '[${l[1]},${jsonEncode(l[2])},${l[3]}]');
        case 'settle':
          if (l[1] != gen) return;
          return settle(l[2] as int, (l[3] as List).cast());
        case 'eval':
          try {
            out.send(['result', l[1], true, js.eval(l[2] as String)]);
          } on JsException catch (e) {
            out.send(['result', l[1], false, e.status.index, e.toString()]);
            if (e.fatal) restart(e);
            return;
          }
        case 'memory':
          out.send(['result', l[1], true, js.memoryUsed]);
          return;
        case 'stop':
          if (l[1] as int > stopsHandled) restart(JsException(JsStatus.stopped, 'Script stopped'));
          return;
        case 'dispose':
          close();
      }
    } on JsException catch (e) {
      if (e.fatal) return restart(e);
      if (l[0] == 'call') {
        out.send(['done', {'id': l[1], 'ok': false, 'error': {'message': e.message, 'code': e.code}}]);
      }
    }
    pump();
  });
}
