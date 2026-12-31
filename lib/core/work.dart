import 'dart:async';
import 'dart:collection';
import 'dart:math';

import 'package:extension_engine/extension_engine.dart' show Awake;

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
  Stop();

  /// Stopped with this one, for the same reason; stopping it alone leaves this one going.
  Stop child() {
    final c = Stop();
    if (_reason case final r?) {
      c._reason = r;
    } else {
      _children.add(c);
    }
    return c;
  }

  StopReason? _reason;
  final _onStop = <Object, void Function()>{};
  final _children = <Stop>[];
  Stop? _dropped;

  /// Stops once the work is dropped (removed, or gone), not while it's only paused: what is
  /// on its way then may still arrive and be kept.
  Stop get dropped {
    final d = _dropped ??= Stop();
    if (_reason case final r? when r != StopReason.paused) d.stop(r);
    return d;
  }

  StopReason? get reason => _reason;
  bool get stopped => _reason != null;

  /// The first reason given wins, except that [StopReason.removed] replaces any other: work
  /// paused and then removed must still drop what comes in.
  void stop([StopReason reason = StopReason.gone]) {
    if (_reason != null && _reason != StopReason.removed && reason == StopReason.removed) {
      _reason = reason;
      for (final c in _children) {
        c.stop(reason);
      }
      _dropped?.stop(reason);
      return;
    }
    if (_reason != null) return;
    _reason = reason;
    for (final f in [..._onStop.values]) {
      f();
    }
    _onStop.clear();
    for (final c in _children) {
      c.stop(reason);
    }
    if (reason != StopReason.paused) _dropped?.stop(reason);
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

  /// [f]'s value, or [onTimeout]'s after [limit] ([Awake.within]). Throws [Stopped] as soon as
  /// the work is stopped, so no limit outlives it. What [held] (how long Hon held such work back
  /// so far) grows by meanwhile is added to [limit], up to as much again.
  Future<T> within<T>(Future<T> f, Duration limit, {FutureOr<T> Function()? onTimeout, Duration Function()? held}) {
    final done = Completer<T>();
    f.then((v) {
      if (!done.isCompleted) done.complete(v);
    }, onError: (Object e, StackTrace s) {
      if (!done.isCompleted) done.completeError(e, s);
    });
    final off = onStop(() {
      if (!done.isCompleted) done.completeError(Stopped(_reason!));
    });
    final before = held?.call() ?? Duration.zero;
    var added = Duration.zero;
    Future<T> wait(Duration time) => Awake.within(done.future, time, onTimeout: () {
          final grew = held == null ? Duration.zero : held() - before, more = (grew < limit ? grew : limit) - added;
          if (more > Duration.zero) {
            added += more;
            return wait(more);
          }
          return onTimeout == null ? throw TimeoutException(null, limit) : onTimeout();
        });
    return wait(limit).whenComplete(off);
  }

  /// Runs [f] when stopped, at once if it already is. Returns what takes it back.
  void Function() onStop(void Function() f) {
    if (stopped) {
      f();
      return () {};
    }
    final key = Object();
    _onStop[key] = f;
    return () => _onStop.remove(key);
  }

  /// Waits [d], or less when stopped meanwhile, then throws [Stopped] if stopped.
  Future<void> wait(Duration d) async {
    check();
    final done = Completer<void>();
    final timer = Timer(d, done.complete);
    final off = onStop(() {
      timer.cancel();
      if (!done.isCompleted) done.complete();
    });
    await done.future;
    off();
    check();
  }
}

/// The stop of work several callers share: it stops once every one of them has. One without a
/// stop of its own keeps it going.
class SharedStop {
  final stop = Stop();
  final _callers = <Stop>[];
  var _kept = false;

  void join(Stop? caller) {
    if (caller == null) {
      _kept = true;
      return;
    }
    if (_callers.contains(caller)) return;
    _callers.add(caller);
    caller.onStop(_left);
  }

  void _left() {
    if (!_kept && _callers.every((c) => c.stopped)) stop.stop();
  }
}

/// How often to try again and how long to wait in between. Use it at one layer per request,
/// so tries don't multiply.
class Retry {
  /// [tries] counts the first one.
  const Retry(this.tries, {this.wait = doubling, this.when = isException});
  final int tries;
  final Duration Function(int attempt) wait;
  final bool Function(Object e) when;

  /// 1 s, 2 s, 4 s… up to 30 s.
  static Duration doubling(int attempt) => Duration(seconds: min(30, 1 << attempt.clamp(0, 5)));
  static bool isException(Object e) => e is Exception;

  /// [f]'s first answer, told which try it is (from 0). A [Stopped] is never tried again; [stop]
  /// also cuts a wait short.
  Future<T> run<T>(Future<T> Function(int attempt) f, {Stop? stop}) async {
    for (var attempt = 0;; attempt++) {
      stop?.check();
      try {
        return await f(attempt);
      } on Stopped {
        rethrow;
      } catch (e) {
        if (attempt + 1 >= tries || !when(e)) rethrow;
        final d = wait(attempt);
        stop == null ? await Future<void>.delayed(d) : await stop.wait(d);
      }
    }
  }
}

/// Runs at most [limit] jobs at once, the others in the order they came, or with [newestFirst]
/// the last to come first. A job given [apart] keys waits while one running has keys that
/// [clash] with them, and lets later jobs go first meanwhile.
class Pool {
  Pool(this.limit, {bool Function(Set<String> a, Set<String> b)? clash, this.newestFirst = false}) : _clash = clash ?? _overlap;

  /// Whether the jobs asked for last start first: what was asked for long ago may not be
  /// wanted any more. Jobs asked for in one go (one frame's covers, laid out top to bottom)
  /// keep their own order among themselves.
  final bool newestFirst;

  /// How many waiting jobs at the front were asked for in this go, in the order they came.
  int _fresh = 0;
  bool _goEnds = false;

  /// A lower limit lets running jobs finish; a higher one starts waiting jobs at once.
  int limit;
  final bool Function(Set<String>, Set<String>) _clash;
  int _running = 0;
  final _waiting = <(Completer<void>, Set<String>)>[];
  final _busy = <Set<String>>[];

  static bool _overlap(Set<String> a, Set<String> b) => a.any(b.contains);

  int get running => _running;
  int get waiting => _waiting.length;

  void setLimit(int n) {
    limit = n;
    _next();
  }

  /// The first job waiting with [key] among its `apart` keys goes before every other.
  void hurry(String key) {
    final i = _waiting.indexWhere((w) => w.$2.contains(key));
    if (i < 0) return;
    final turn = _waiting[i];
    _removeAt(i);
    _waiting.insert(0, turn);
    if (_goEnds) _fresh++;
  }

  /// [job] once a place is free. With [stop] stopped before it starts, it never does and this
  /// throws [Stopped]. [letGo], called as it starts, is given what frees its place before it
  /// ends, for a wait that needs none, and returns what takes that back.
  Future<T> run<T>(Future<T> Function() job, {Stop? stop, Set<String> apart = const {}, void Function() Function(void Function() free)? letGo}) async {
    stop?.check();
    if (_waiting.isEmpty && _fits(apart)) {
      _take(apart);
    } else {
      final turn = (Completer<void>(), apart);
      if (newestFirst) {
        _waiting.insert(_fresh++, turn);
        if (!_goEnds) {
          _goEnds = true;
          scheduleMicrotask(() {
            _fresh = 0;
            _goEnds = false;
          });
        }
      } else {
        _waiting.add(turn);
      }
      stop?.onStop(() {
        final i = _waiting.indexOf(turn);
        if (i < 0) return;
        _removeAt(i);
        turn.$1.completeError(Stopped(stop.reason!));
      });
      _next();
      await turn.$1.future; // the place is taken by _next
    }
    var held = true;
    void free() {
      if (!held) return;
      held = false;
      _running--;
      if (apart.isNotEmpty) _busy.remove(apart);
      _next();
    }

    final off = letGo?.call(free);
    try {
      return await job();
    } finally {
      off?.call();
      free();
    }
  }

  bool _fits(Set<String> apart) => _running < limit && (apart.isEmpty || !_busy.any((b) => _clash(b, apart)));

  void _take(Set<String> apart) {
    _running++;
    if (apart.isNotEmpty) _busy.add(apart);
  }

  void _next() {
    for (var i = 0; i < _waiting.length && _running < limit;) {
      final (turn, apart) = _waiting[i];
      if (!_fits(apart)) {
        i++;
        continue;
      }
      _removeAt(i);
      _take(apart);
      turn.complete();
    }
  }

  void _removeAt(int i) {
    _waiting.removeAt(i);
    if (i < _fresh) _fresh--;
  }
}

/// Runs a few jobs at once, the most wanted first: the lowest level, then the first to
/// come. [raise] moves a waiting job up. One still running after [patience] gives its place to
/// the next and goes on without it, as long as fewer than [spare] do.
class Turns {
  Turns(this._limit, {this.patience, this.spare = 0});
  int _limit, _urgent = 0;
  final Duration? patience;
  final int spare;
  /// The next one first: by level, then in the order they came.
  final _waiting = SplayTreeSet<_Turn>((a, b) => a.level != b.level ? a.level - b.level : a.place - b.place);
  final _byKey = <String, Set<_Turn>>{};
  final _slow = <_Turn>[];
  var _running = 0, _lent = 0, _came = 0;

  /// A lower limit lets running jobs finish; a higher one starts waiting jobs at once. [urgent]:
  /// the limit for jobs at level 0, when higher.
  void setLimit(int n, {int urgent = 0}) {
    _limit = n;
    _urgent = urgent;
    _next();
  }

  /// The job waiting with [key] is wanted at [level], if it wasn't sooner already.
  void raise(String key, int level) {
    for (final t in _byKey[key] ?? const <_Turn>{}) {
      if (level >= t.level) continue;
      _waiting.remove(t);
      t.level = level;
      _waiting.add(t);
    }
  }

  bool _leave(_Turn t) {
    if (!_waiting.remove(t)) return false;
    final same = _byKey[t.key]!..remove(t);
    if (same.isEmpty) _byKey.remove(t.key);
    return true;
  }

  /// [job] when it's its turn. With [stop] stopped before that, it never runs and this throws
  /// [Stopped]. [letGo]: [Pool.run]'s.
  Future<T> run<T>(String key, int level, Future<T> Function() job, {required Stop stop, void Function() Function(void Function() free)? letGo}) async {
    stop.check();
    final turn = _Turn(key, level, _came++);
    _waiting.add(turn);
    (_byKey[key] ??= {}).add(turn);
    final off = stop.onStop(() {
      if (_leave(turn)) turn.start.completeError(Stopped(stop.reason!));
      turn.timer?.cancel();
    });
    _next();
    try {
      await turn.start.future;
    } catch (_) {
      off();
      rethrow;
    }
    if (patience case final p? when !stop.stopped) {
      turn.timer = Timer(p, () {
        _slow.add(turn);
        _lend();
      });
    }
    void Function()? back;
    try {
      stop.check();
      back = letGo?.call(() => _free(turn));
      return await job();
    } finally {
      back?.call();
      off();
      turn.timer?.cancel();
      if (turn.lent) _lent--;
      _free(turn);
      _lend();
    }
  }

  void _free(_Turn t) {
    if (!t.held) return;
    t.held = false;
    _running--;
    _next();
  }

  void _lend() {
    while (_lent < spare && _slow.isNotEmpty) {
      final t = _slow.removeAt(0);
      if (!t.held) continue;
      t.lent = true;
      _lent++;
      _free(t);
    }
  }

  void _next() {
    while (_waiting.isNotEmpty) {
      final t = _waiting.first;
      if (_running >= _limit && (t.level > 0 || _running >= _urgent)) return;
      _leave(t);
      t.held = true;
      _running++;
      t.start.complete();
    }
  }
}

class _Turn {
  _Turn(this.key, this.level, this.place);
  final String key;
  final int place;
  int level;
  bool held = false, lent = false;
  Timer? timer;
  final start = Completer<void>();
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

/// Changes gathered for [every] and then worked out together by [work]; with zero, each at once.
/// A change made while [work] runs (a page already loaded answers at once) runs it again once
/// it's done, never inside itself. Widget tests pass zero: their fake clock settles at the first
/// frame with nothing to draw, before a batch ends.
class Batch {
  Batch(this.every, this.work);
  final Duration every;
  final void Function() work;
  Timer? _timer;
  var _working = false, _again = false, _closed = false;

  void mark() {
    if (_closed) return;
    if (_working) {
      _again = true;
      return;
    }
    if (every == Duration.zero) return _run();
    _timer ??= Timer(every, _run);
  }

  void _run() {
    _timer = null;
    if (_closed || _working) return;
    _working = true;
    try {
      do {
        _again = false;
        work();
      } while (_again && !_closed);
    } finally {
      _working = false;
    }
  }

  /// Nothing more is worked out.
  void close() {
    _closed = true;
    _timer?.cancel();
  }
}
