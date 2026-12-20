import 'dart:async';

/// Time this isolate could run, for limits on waits outside it. Android freezes an app in the
/// background while the wall clock runs on, so a limit on a site's answer measured by it fails
/// the moment the app thaws, though the answer may have come in meanwhile. This clock counts its
/// own ticks, and a freeze, however long, delays one tick: it counts [tick]. It follows a fake
/// clock in tests the same way, and ticks only while something waits on it.
abstract final class Awake {
  static const tick = Duration(milliseconds: 100);

  static Duration _now = Duration.zero;
  static Timer? _ticker;
  static final _due = <AwakeTimer>{};

  /// [fire] once [after] of awake time passed (up to a [tick] later), unless cancelled first.
  /// Without [fire], a deadline to check with [AwakeTimer.isActive].
  static AwakeTimer timer(Duration after, [void Function()? fire]) => AwakeTimer._(after, fire, periodic: false).._arm();

  /// [fire] every [every] of awake time, until cancelled. A freeze never makes it catch up.
  static AwakeTimer periodic(Duration every, void Function() fire) => AwakeTimer._(every, fire, periodic: true).._arm();

  /// [f], or after [limit] of awake time [onTimeout]'s value, or a [TimeoutException] without
  /// one. Like [Future.timeout], whatever [f] does later is dropped.
  static Future<T> within<T>(Future<T> f, Duration limit, {FutureOr<T> Function()? onTimeout}) {
    final c = Completer<T>();
    final t = timer(limit, () {
      if (c.isCompleted) return;
      if (onTimeout == null) {
        c.completeError(TimeoutException(null, limit));
      } else {
        c.complete(Future.sync(onTimeout));
      }
    });
    f.then((v) {
      t.cancel();
      if (!c.isCompleted) c.complete(v);
    }, onError: (Object e, StackTrace st) {
      t.cancel();
      if (!c.isCompleted) c.completeError(e, st);
    });
    return c.future;
  }

  /// [source], failing with a [TimeoutException] (and cancelled) when [window] of awake time
  /// passes without an event. Paused time doesn't count.
  static Stream<T> stalls<T>(Stream<T> source, Duration window) {
    late final StreamController<T> out;
    StreamSubscription<T>? sub;
    AwakeTimer? t;
    void arm() {
      t?.cancel();
      t = timer(window, () {
        out.addError(TimeoutException('Nothing arrived', window));
        unawaited(sub?.cancel());
        unawaited(out.close());
      });
    }

    out = StreamController<T>(
      onListen: () {
        arm();
        sub = source.listen((v) {
          arm();
          out.add(v);
        }, onError: out.addError, onDone: () {
          t?.cancel();
          unawaited(out.close());
        });
      },
      onPause: () {
        t?.cancel();
        sub?.pause();
      },
      onResume: () {
        arm();
        sub?.resume();
      },
      onCancel: () {
        t?.cancel();
        return sub?.cancel();
      },
    );
    return out.stream;
  }

  static void _check() {
    _now += tick;
    for (final t in [..._due]) {
      if (t._at <= _now && _due.contains(t)) t._fire();
    }
    _idle();
  }

  static void _idle() {
    if (_due.isNotEmpty) return;
    _ticker?.cancel();
    _ticker = null;
  }
}

class AwakeTimer {
  AwakeTimer._(this._every, this._f, {required bool periodic}) : _periodic = periodic;
  final Duration _every;
  final void Function()? _f;
  final bool _periodic;
  Duration _at = Duration.zero;

  bool get isActive => Awake._due.contains(this);

  // A tick more, so it never fires early for having started between two.
  void _arm() {
    _at = Awake._now + _every + Awake.tick;
    Awake._due.add(this);
    Awake._ticker ??= Timer.periodic(Awake.tick, (_) => Awake._check());
  }

  void _fire() {
    if (_periodic) {
      _at += _every;
      if (_at <= Awake._now) _at = Awake._now + _every;
    } else {
      Awake._due.remove(this);
    }
    _f?.call();
  }

  void cancel() {
    if (Awake._due.remove(this)) Awake._idle();
  }
}
