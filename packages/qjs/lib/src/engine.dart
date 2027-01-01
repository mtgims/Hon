import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'bindings.dart';

enum JsStatus { ok, error, timeout, stopped, outOfMemory }

class JsException implements Exception {
  final JsStatus status;
  final String message;

  /// The thrown error's `code` property, if any.
  final String? code;
  JsException(this.status, this.message, {this.code});

  /// The engine may be holding half-finished work (promises that will never settle).
  bool get fatal => status != JsStatus.error;

  @override
  String toString() => switch (status) {
        JsStatus.timeout => 'Script took too long',
        JsStatus.stopped => 'Script stopped',
        JsStatus.outOfMemory => 'Script ran out of memory',
        _ => message,
      };
}

class JsLimits {
  final int memory;

  /// Native stack for scripts; recursion past it throws a RangeError.
  final int stack;

  /// Longest a script may run without yielding (one eval, call or round of promise jobs). Time
  /// waiting on the host doesn't count.
  final Duration slice;

  const JsLimits({this.memory = 64 << 20, this.stack = 256 << 10, this.slice = const Duration(seconds: 2)});
}

/// One QuickJS-ng runtime and context. Synchronous, one isolate at a time; JsWorker runs it in
/// the background.
class JsEngine {
  Pointer<QjsEngineRef> _e;
  final _out = calloc<Pointer<Utf8>>();
  final _outLen = calloc<Int64>();

  /// [stopFlag] is a stop counter, as in [watchStops]. [background]: threads that run it get a
  /// lower priority on Linux and Android, for good, so only where they run nothing else.
  JsEngine({JsLimits limits = const JsLimits(), Pointer<Int32>? stopFlag, bool background = false})
      : _e = qjsNew(limits.memory, limits.stack) {
    if (_e == nullptr) throw StateError('Could not start the JavaScript engine');
    qjsSetBudget(_e, limits.slice.inMilliseconds);
    if (background) qjsSetBackground(_e);
    if (stopFlag != null) watchStops(stopFlag);
  }

  /// Interrupts scripts once the counter at [flag] passes [handled]. The owner raises it from any
  /// isolate and keeps it alive until [dispose]; the engine only reads it.
  void watchStops(Pointer<Int32> flag, {int handled = 0}) => qjsUseStopFlag(_live, flag, handled);

  static String get version => qjsVersion().toDartString();

  bool get disposed => _e == nullptr;

  Pointer<QjsEngineRef> get _live => _e == nullptr ? throw StateError('Engine disposed') : _e;

  set slice(Duration d) => qjsSetBudget(_live, d.inMilliseconds);

  /// Returns the completion value, decoded from JSON.
  Object? eval(String code, {String name = '<eval>'}) => evalUtf8(utf8.encode(code), name: name);

  /// As [eval], for code already in UTF-8.
  Object? evalUtf8(Uint8List code, {String name = '<eval>'}) {
    final src = _cBytes(code), file = name.toNativeUtf8();
    try {
      return _result(qjsEval(_live, src.$1, src.$2, file, _out, _outLen));
    } finally {
      calloc.free(src.$1);
      calloc.free(file);
    }
  }

  Object? call(String name, List<Object?> args) => callJson(name, jsonEncode(args));

  Object? callJson(String name, String argsJson) {
    final n = name.toNativeUtf8(), a = _cString(argsJson);
    try {
      return _result(qjsCall(_live, n, a.$1, a.$2, _out, _outLen));
    } finally {
      calloc.free(n);
      calloc.free(a.$1);
    }
  }

  /// Calls [name] with [headJson]'s items spread, then [text] as a string, without escaping and
  /// parsing the text again like [callJson] would.
  Object? callWithString(String name, String headJson, String text) => _callRaw(name, headJson, 1, utf8.encode(text));

  /// As [callWithString], with [bytes] as an array of numbers.
  Object? callWithBytes(String name, String headJson, Uint8List bytes) => _callRaw(name, headJson, 2, bytes);

  /// As [callWithString], with [bytes] as a Uint8Array.
  Object? callWithUint8Array(String name, String headJson, Uint8List bytes) => _callRaw(name, headJson, 3, bytes);

  /// As [callWithString], with the value of the JSON text at [data]: [length] bytes, then a 0
  /// byte. Read where it is, without a copy.
  Object? callWithNativeJson(String name, String headJson, Pointer<Uint8> data, int length) {
    final n = name.toNativeUtf8(), h = _cString(headJson);
    try {
      return _result(qjsCallRaw(_live, n, h.$1, h.$2, 4, data, length, _out, _outLen));
    } finally {
      calloc.free(n);
      calloc.free(h.$1);
    }
  }

  Object? _callRaw(String name, String headJson, int kind, Uint8List data) {
    final n = name.toNativeUtf8(), h = _cString(headJson);
    final d = calloc<Uint8>(data.isEmpty ? 1 : data.length);
    d.asTypedList(data.length).setAll(0, data);
    try {
      return _result(qjsCallRaw(_live, n, h.$1, h.$2, kind, d, data.length, _out, _outLen));
    } finally {
      calloc.free(n);
      calloc.free(h.$1);
      calloc.free(d);
    }
  }

  void runJobs() => _result(qjsRunJobs(_live, _out, _outLen));

  bool get jobsPending => qjsJobsPending(_live) != 0;

  /// What scripts passed to `__qjs_send` since the last call, in order.
  List<String> takeMessages() {
    final buf = calloc<Pointer<Uint8>>(), len = calloc<Int64>();
    try {
      final n = qjsTakeMessages(_live, buf, len);
      if (n == 0) return const [];
      final bytes = buf.value.asTypedList(len.value);
      final out = <String>[];
      var i = 0;
      final view = ByteData.sublistView(bytes);
      while (i + 4 <= bytes.length) {
        final l = view.getUint32(i, Endian.little);
        out.add(utf8.decode(Uint8List.sublistView(bytes, i + 4, i + 4 + l), allowMalformed: true));
        i += 4 + l;
      }
      qjsFreeBuffer(buf.value.cast());
      return out;
    } finally {
      calloc.free(buf);
      calloc.free(len);
    }
  }

  int get memoryUsed => qjsMemoryUsed(_live);

  void gc() => qjsGc(_live);

  void dispose() {
    if (_e == nullptr) return;
    qjsFree(_e);
    _e = nullptr;
    calloc.free(_out);
    calloc.free(_outLen);
  }

  Object? _result(int status) {
    final p = _out.value;
    String? text;
    if (p != nullptr) {
      text = utf8.decode(p.cast<Uint8>().asTypedList(_outLen.value), allowMalformed: true);
      qjsFreeBuffer(p.cast());
      _out.value = nullptr;
    }
    if (status == 0) return text == null ? null : jsonDecode(text);
    throw JsException(JsStatus.values[status.clamp(1, JsStatus.values.length - 1)], text ?? 'Unknown error');
  }

  /// QuickJS needs the terminating zero even when given the length.
  static (Pointer<Utf8>, int) _cString(String s) => _cBytes(utf8.encode(s));

  static (Pointer<Utf8>, int) _cBytes(Uint8List bytes) {
    final p = calloc<Uint8>(bytes.length + 1);
    p.asTypedList(bytes.length).setAll(0, bytes);
    p[bytes.length] = 0;
    return (p.cast(), bytes.length);
  }
}
