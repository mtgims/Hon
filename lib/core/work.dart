import 'dart:async';
import 'dart:collection';

// Hon's one way to stop, limit and share asynchronous work. A job that waits on a site can
// wait a long time: whatever it does after an await must first ask its Stop.

enum StopReason {
  /// Kept: what was fetched so far stays, and the work resumes later.
  paused,

  /// Dropped: nothing more may reach the disk.
  removed,

  /// Nobody wants the result any more (its page closed).
  gone,
}

class Stopped implements Exception {
  final StopReason reason;
  const Stopped([this.reason = StopReason.gone]);
  @override
  String toString() => 'Stopped (${reason.name})';
}

class Stop {
  StopReason? _reason;
  final _onStop = <void Function()>[];

  StopReason? get reason => _reason;
  bool get stopped => _reason != null;

  /// The first reason given wins.
  void stop([StopReason reason = StopReason.gone]) {
    if (_reason != null) return;
    _reason = reason;
    for (final f in [..._onStop]) {
      f();
    }
    _onStop.clear();
  }

  /// Throws [Stopped] once stopped.
  void check() {
    if (_reason case final r?) throw Stopped(r);
  }

  /// [f]'s value, unless the work was stopped while waiting for it.
  Future<T> step<T>(Future<T> f) async {
    final v = await f;
    check();
    return v;
  }

  /// Runs [f] when stopped, at once if it already is.
  void onStop(void Function() f) => stopped ? f() : _onStop.add(f);
}

/// Runs at most [limit] jobs at once, the others in the order they came.
class Pool {
  Pool(this.limit);

  /// A lower limit lets running jobs finish; a higher one starts waiting jobs at once.
  int limit;
  int _running = 0;
  final _waiting = Queue<Completer<void>>();

  int get running => _running;
  int get waiting => _waiting.length;

  void setLimit(int n) {
    limit = n;
    _next();
  }

  /// [job] once a place is free. With [stop] stopped before it starts, it never does and this
  /// throws [Stopped].
  Future<T> run<T>(Future<T> Function() job, {Stop? stop}) async {
    stop?.check();
    if (_running < limit && _waiting.isEmpty) {
      _running++;
    } else {
      final turn = Completer<void>();
      _waiting.add(turn);
      stop?.onStop(() {
        if (_waiting.remove(turn)) turn.completeError(Stopped(stop.reason!));
      });
      await turn.future; // the place is counted by _next
    }
    try {
      return await job();
    } finally {
      _running--;
      _next();
    }
  }

  void _next() {
    while (_running < limit && _waiting.isNotEmpty) {
      _running++;
      _waiting.removeFirst().complete();
    }
  }
}

/// One load per key at a time, every caller getting its answer, and answers kept for [keep]
/// (forever when null, not at all when zero). Failures are never kept.
class Shared<K, V> {
  Shared({this.keep, DateTime Function()? now}) : _now = now ?? DateTime.now;
  final Duration? keep;
  final DateTime Function() _now;
  final _loading = <K, Future<V>>{};
  final _kept = <K, (DateTime, V)>{};

  /// Whether a fresh answer for [key] is kept.
  bool has(K key) {
    final e = _kept[key];
    if (e == null) return false;
    if (keep case final k? when _now().difference(e.$1) > k) {
      _kept.remove(key);
      return false;
    }
    return true;
  }

  /// The kept answer for [key], if any is still fresh.
  V? known(K key) => has(key) ? _kept[key]!.$2 : null;

  /// [key]'s answer: kept, on its way, or from [load]. [fresh] skips what's kept, but still joins
  /// a load already on its way.
  Future<V> get(K key, Future<V> Function() load, {bool fresh = false}) {
    if (!fresh && has(key)) return Future.value(_kept[key]!.$2);
    if (_loading[key] case final f?) return f;
    final answer = Completer<V>();
    _loading[key] = answer.future;
    () async {
      try {
        final v = await load();
        if (keep != Duration.zero) {
          if (keep case final k?) _kept.removeWhere((_, e) => _now().difference(e.$1) > k);
          _kept[key] = (_now(), v);
        }
        answer.complete(v);
      } catch (e, s) {
        answer.completeError(e, s);
      } finally {
        _loading.remove(key);
      }
    }();
    return answer.future;
  }

  void forget(K key) => _kept.remove(key);
}
