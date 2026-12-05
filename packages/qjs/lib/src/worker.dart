import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'engine.dart';

/// Answers a script's `__qjs.op(name, args)` on the isolate that spawned the worker. Throwing
/// rejects the script's promise; a [JsHostError] also sets the error's `code`.
typedef JsHostHandler = Future<Object?> Function(String op, List<Object?> args);

/// Answers some ops inside the worker isolate, next to the engine, so their data (pages,
/// parsed documents) never has to cross isolates. Ops it doesn't handle go to the
/// [JsHostHandler]. One instance lives as long as the worker, across engine restarts. Extend it.
abstract class JsLocalHost {
  void Function(Object? message)? _post;

  bool handles(String op);
  Future<Object?> run(String op, List<Object?> args);

  /// Sends [message] (anything an isolate can send) to the worker's `onLocalMessage`, on the
  /// isolate that spawned it. Dropped before the worker has started.
  void post(Object? message) => _post?.call(message);

  /// Called when the worker is disposed. Close whatever keeps the isolate alive (sockets,
  /// timers), or the isolate cannot exit.
  void close() {}
}

/// Builds the local host inside the worker. Must be sendable to an isolate (a top-level or
/// static function), as must the config it gets.
typedef JsLocalHostFactory = JsLocalHost Function(Object? config);

/// An error a host op can throw to give the script's error a `code` it can check.
class JsHostError implements Exception {
  final String code;
  final String message;
  JsHostError(this.code, this.message);

  @override
  String toString() => message;
}

/// JSON text a host op answers with, parsed once inside the engine instead of decoded and
/// encoded again on the way. Text that isn't JSON rejects the script's promise with [code] and
/// [message] followed by the parser's reason.
class JsJsonText {
  final String text;
  final String code;
  final String message;
  const JsJsonText(this.text, {this.code = 'badJson', this.message = 'Not JSON'});
}

// How an answer reaches the engine. Strings and bytes go in as they are, which for a big page
// is several times faster than escaping it as JSON and parsing it back.
const _asJson = 0, _asString = 1, _asBytes = 2, _asJsonText = 3;

/// [ok, kind, data, extra], sendable to the worker isolate.
List<Object?> _answer(String op, Object? v) {
  try {
    return switch (v) {
      String s => [true, _asString, s, null],
      Uint8List b => [true, _asBytes, b, null],
      JsJsonText j => [true, _asJsonText, j.text, [j.code, j.message]],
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

/// Set up before the script: `__qjs.op(name, args)` asks the host and returns a promise,
/// `__qjs.log(...)` writes to the host's log.
const _prelude = r'''
(function () {
  var waiting = {}, next = 0;
  function send(m) { __qjs_send(JSON.stringify(m)); }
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
        send({ t: 'op', id: id, op: String(name), args: args === undefined ? [] : args });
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

class _Boot {
  final SendPort out;
  final List<(String, String)> scripts;
  final int memory, stack, slice, stopAddress;
  final JsLocalHostFactory? local;
  final Object? localConfig;
  _Boot(this.out, this.scripts, this.memory, this.stack, this.slice, this.stopAddress, this.local, this.localConfig);
}

/// A script running in its own isolate. Calls are async and may overlap; a call that runs
/// past the slice budget, runs out of memory or is stopped restarts the engine and fails
/// every call in flight.
class JsWorker {
  final SendPort _to;
  final ReceivePort _from;
  final ReceivePort _exit;
  final Pointer<Int32> _stop;
  final JsHostHandler? _host;
  final void Function(String line)? _log;
  final void Function(Object? message)? _onLocal;
  final _pending = <int, Completer<Object?>>{};
  final _exited = Completer<void>();
  int _next = 0;
  int _stops = 0;
  bool _disposed = false;
  JsException? _broken;

  JsWorker._(this._to, this._from, this._exit, this._stop, this._host, this._log, this._onLocal) {
    _exit.listen((_) {
      if (!_exited.isCompleted) _exited.complete();
      if (_disposed) return;
      // The isolate died on its own; its engine was freed, so the stop flag is ours to free.
      _disposed = true;
      _from.close();
      _exit.close();
      calloc.free(_stop);
      _failAll(_broken ?? JsException(JsStatus.error, 'The script worker stopped unexpectedly'));
    });
  }

  /// Whether the worker has been disposed or died.
  bool get closed => _disposed;

  /// Starts an isolate and loads [code] into a fresh engine, after the [setup] scripts
  /// (name, code), which run first on every (re)start.
  static Future<JsWorker> spawn(String code,
      {String name = 'script.js',
      List<(String, String)> setup = const [],
      JsLimits limits = const JsLimits(),
      JsHostHandler? host,
      JsLocalHostFactory? local,
      Object? localConfig,
      void Function(Object? message)? onLocalMessage,
      void Function(String line)? onLog}) async {
    final stop = calloc<Int32>();
    final from = ReceivePort(), exit = ReceivePort();
    final boot = Completer<SendPort>();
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
    final Isolate iso;
    try {
      iso = await Isolate.spawn(
          _main,
          _Boot(from.sendPort, [('<prelude>', _prelude), ...setup, (name, code)], limits.memory, limits.stack,
              limits.slice.inMilliseconds, stop.address, local, localConfig),
          onExit: exit.sendPort,
          errorsAreFatal: true);
    } catch (_) {
      from.close();
      exit.close();
      calloc.free(stop);
      rethrow;
    }
    try {
      final to = await boot.future;
      w = JsWorker._(to, from, exit, stop, host, onLog, onLocalMessage);
      return w;
    } catch (_) {
      iso.kill(priority: Isolate.immediate);
      await exit.first;
      from.close();
      calloc.free(stop);
      rethrow;
    }
  }

  /// Calls the function at [path] (`extension.search`), awaiting it if it returns a promise.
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

  /// Evaluates code synchronously in the engine; promises it starts keep running.
  Future<Object?> eval(String code) => _request(['eval', _next, code]);

  /// Heap used by the scripts, in bytes.
  Future<int> memoryUsed() async => (await _request(['memory', _next]) as num).toInt();

  /// Interrupts whatever runs now and fails every call in flight. The engine restarts with the
  /// same code, ready for new calls.
  void stop() {
    if (_disposed) return;
    // A counter only this side writes: the worker restarts once per stop whether the interrupt
    // or the message reaches it first, and tells the engine which stops it has dealt with.
    _stop.value = ++_stops;
    _send(['stop', _stops]);
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _stop.value = 0x7fffffff; // past any stop the engine has seen
    _to.send(['dispose']);
    _failAll(JsException(JsStatus.stopped, 'Worker disposed'));
    final gone = await _exited.future.then((_) => true).timeout(const Duration(seconds: 10), onTimeout: () => false);
    _from.close();
    _exit.close();
    // Freed only after the isolate is gone, since it reads this memory until then. If it never
    // exits, leaking four bytes beats a use-after-free.
    if (gone) calloc.free(_stop);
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
      case 'result':
        final c = _pending.remove(m[1]);
        if (c == null) return;
        m[2] == true ? c.complete(m[3]) : c.completeError(JsException(JsStatus.values[m[3] as int], m[4] as String));
      case 'local':
        _onLocal?.call(m[1]);
      case 'broken':
        // The isolate exits next; its exit fails what is left with this.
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

  void _script(int gen, String raw) {
    final Map<String, Object?> j;
    try {
      j = (jsonDecode(raw) as Map).cast();
    } on FormatException {
      return;
    }
    switch (j['t']) {
      case 'done':
        final c = _pending.remove(j['id']);
        if (c == null) return;
        if (j['ok'] == true) return c.complete(j['value']);
        final err = (j['error'] as Map?) ?? const {};
        final stack = '${err['stack'] ?? ''}'.trim();
        c.completeError(JsException(JsStatus.error, stack.isEmpty ? '${err['message']}' : '${err['message']}\n$stack',
            code: err['code'] as String?));
      case 'op':
        _op(gen, j['id'] as int, '${j['op']}', (j['args'] as List? ?? const []).cast());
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

void _main(_Boot boot) {
  final out = boot.out;
  final stop = Pointer<Int32>.fromAddress(boot.stopAddress);
  final limits = JsLimits(memory: boot.memory, stack: boot.stack, slice: Duration(milliseconds: boot.slice));
  final local = boot.local?.call(boot.localConfig);
  final inbox = ReceivePort();
  var gen = 0, seen = -1, stopsHandled = 0;
  var closed = false;
  late JsEngine js;

  // Loading ignores stops: a stop is for the work in flight, and a half-loaded engine would
  // serve the calls after it. One that came during the load stops the first thing run after.
  void load() {
    js = JsEngine(limits: limits);
    for (final (name, code) in boot.scripts) {
      js.eval(code, name: name);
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
          runLocal(gen, j['id'] as int, op, (j['args'] as List? ?? const []).cast());
          continue;
        }
      }
      out.send(['msg', gen, m]);
    }
  }

  void close() {
    closed = true;
    js.dispose();
    local?.close();
    inbox.close();
    // Host ops still waiting (timers, sockets) would keep the isolate alive.
    Isolate.exit();
  }

  void restart(JsException e) {
    forward();
    js.dispose();
    gen++;
    // Every stop up to now is answered by this restart. The counter is only read here, so a
    // stop raised meanwhile is never lost.
    final stops = stop.value;
    if (stops > stopsHandled) stopsHandled = stops;
    out.send(['reset', e.status.index, e.toString(), seen]);
    try {
      load();
    } on JsException catch (err) {
      // The same code loaded before, but scripts may differ between runs.
      out.send(['broken', err.status.index, 'The script failed to start again: ${err.message}']);
      close();
    }
  }

  // After every step: hand over what the script posted, then run its promise jobs, until it
  // waits for the host or has nothing left to do.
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
        case _asJsonText:
          js.callWithString('__qjs_settle_json', jsonEncode([id, ...extra as List]), data as String);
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
    if (closed || g != gen) return;
    settle(id, a);
  };

  try {
    load();
  } on JsException catch (e) {
    out.send(['loadError', e.status.index, e.message, e.code]);
    return;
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
        out.send(['msg', gen, jsonEncode({'t': 'done', 'id': l[1], 'ok': false, 'error': {'message': e.message, 'code': e.code}})]);
      }
    }
    pump();
  });
}
