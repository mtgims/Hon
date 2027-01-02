import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'protocol.dart';

/// Reads extensions' long answers on an isolate of its own, started for the first one, with their
/// chapters made: thousands of them at once held up the screen.
class AnswerReader {
  final _waiting = <int, (Completer<Object?>, String)>{};
  var _next = 0;
  var _closed = false;
  Future<SendPort>? _reader;

  /// The value [json] says, its `chapters` as [chaptersIn] gives them.
  Future<Object?> read(String json) {
    if (_closed) return Future.sync(() => _read(json));
    final id = _next++, c = Completer<Object?>();
    _waiting[id] = (c, json);
    (_reader ??= _start()).then((to) => to.send((id, json)), onError: (Object _) => _gone());
    return c.future;
  }

  Future<SendPort> _start() async {
    final ready = Completer<SendPort>(), from = ReceivePort();
    from.listen((m) {
      switch (m) {
        case final SendPort to:
          ready.complete(to);
        case (final int id, final Object? value):
          _waiting.remove(id)?.$1.complete(value);
        // It ended.
        case null:
          from.close();
          if (!ready.isCompleted) ready.completeError(StateError('The answer reader did not start'));
          _gone();
      }
    });
    try {
      await Isolate.spawn(_serve, from.sendPort, onExit: from.sendPort, debugName: 'answers');
    } catch (_) {
      from.close();
      rethrow;
    }
    return ready.future;
  }

  /// What it still had is read here, where an answer it couldn't read throws for its own call.
  void _gone() {
    _reader = null;
    final left = [..._waiting.values];
    _waiting.clear();
    for (final (c, json) in left) {
      c.complete(Future.sync(() => _read(json)));
    }
  }

  void close() {
    _closed = true;
    _reader?.then((to) => to.send(null)).ignore();
  }
}

Object? _read(String json) {
  final v = jsonDecode(json);
  if (v is Map && v['chapters'] is List) v['chapters'] = chaptersIn(v['chapters']);
  return v;
}

void _serve(SendPort to) {
  final inbox = ReceivePort();
  to.send(inbox.sendPort);
  inbox.listen((m) => switch (m) {
        (final int id, final String json) => to.send((id, _read(json))),
        _ => inbox.close(),
      });
}
