import 'dart:async';
import 'dart:collection';

import 'net.dart' show RateLimit;

/// A wait for a slot given up because nobody wants the request any more. It took no slot.
class SlotDropped implements Exception {
  const SlotDropped();
  @override
  String toString() => 'Not wanted any more';
}

/// One extension's rate limits and the Retry-After its sites sent, kept on the app's isolate so
/// the extension's own requests (from its worker) and the app's (images, downloads) share one
/// window per limit. The app's requests count only against limits marked `images`.
///
/// Requests for the screen go before those for later (prefetching, downloads), first come first
/// served within each, and one that can't go yet keeps the windows it needs from those behind it.
class SiteLimits {
  final List<RateLimit> limits;
  bool Function() signedIn;

  /// Off where nothing reaches a site (replays): only Retry-After still holds requests back.
  bool enabled;
  final DateTime Function() _now;

  SiteLimits(this.limits, {bool Function()? signedIn, this.enabled = true, DateTime Function()? now})
      : signedIn = signedIn ?? (() => false),
        _now = now ?? DateTime.now;

  final _windows = <int, _Window>{};
  final _blocked = <String, DateTime>{};
  final _queue = SplayTreeMap<(int, int), _Waiter>((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : a.$2 - b.$2);
  int _seq = 0;
  Timer? _timer;
  DateTime? _waitUntil;

  /// Told each start as it's counted, which is when the request is let go. Tests read the
  /// spacing here: the worker it goes back to sends it a message hop later.
  void Function(Uri u, DateTime at)? onStart;

  /// Until when the last request waiting may start; null when none waits.
  DateTime? get waitingUntil => _waitUntil;

  /// Hosts a Retry-After holds back, until when.
  Map<String, DateTime> get blocked {
    final now = _now();
    return {for (final e in _blocked.entries) if (e.value.isAfter(now)) e.key: e.value};
  }

  /// Completes when a request to [u] may start, and counts it. [app] for the app's own requests;
  /// [later] for ones nobody is looking at yet. Once [wanted] turns false it fails with
  /// [SlotDropped], having taken nothing; [owner] groups waits [drop] can give up together.
  Future<void> slot(Uri u, {bool app = false, bool later = false, bool Function()? wanted, Object? owner}) {
    final signed = signedIn();
    final windows = [
      if (enabled)
        for (final (i, l) in limits.indexed)
          if ((!app || l.images) && (l.signedIn == null || l.signedIn == signed) && l.appliesTo(u)) i,
    ];
    final host = u.host.toLowerCase();
    if (windows.isEmpty && !_blocked.containsKey(host)) return Future.value();
    final w = _Waiter(u, windows, host, wanted, owner);
    _queue[(later ? 1 : 0, _seq++)] = w;
    _pump();
    return w.done.future;
  }

  /// Holds back every request to [host] for [wait], from the extension and the app alike.
  void retryAfter(String host, Duration wait) {
    final h = host.toLowerCase(), until = _now().add(wait);
    if (_blocked[h] case final t? when !until.isAfter(t)) return;
    _blocked[h] = until;
    _pump();
  }

  /// Gives up every wait of [owner] (a worker that stopped).
  void drop(Object owner) {
    final gone = [for (final e in _queue.entries) if (e.value.owner == owner) e.key];
    if (gone.isEmpty) return;
    for (final k in gone) {
      _queue.remove(k)!.done.completeError(const SlotDropped());
    }
    _pump();
  }

  void _pump() {
    _timer?.cancel();
    _timer = null;
    final now = _now();
    _blocked.removeWhere((_, t) => !t.isAfter(now));
    DateTime? wake, last;
    var polls = false;
    final held = <int>{};
    for (final MapEntry(:key, value: w) in [..._queue.entries]) {
      if (w.wanted != null && !w.wanted!()) {
        _queue.remove(key);
        w.done.completeError(const SlotDropped());
        continue;
      }
      polls |= w.wanted != null;
      var at = now;
      if (_blocked[w.host] case final t?) at = t;
      for (final i in w.windows) {
        final t = (_windows[i] ??= _Window(limits[i])).earliest(now);
        if (t.isAfter(at)) at = t;
      }
      if (!at.isAfter(now) && !w.windows.any(held.contains)) {
        for (final i in w.windows) {
          _windows[i]!.take(now);
        }
        _queue.remove(key);
        onStart?.call(w.uri, now);
        w.done.complete();
        continue;
      }
      held.addAll(w.windows);
      if (at.isAfter(now)) {
        if (wake == null || at.isBefore(wake)) wake = at;
        if (last == null || at.isAfter(last)) last = at;
      }
    }
    _waitUntil = _queue.isEmpty ? null : last;
    // Nobody tells a wait it's unwanted: look again now and then while one could be.
    if (polls) {
      final soon = now.add(const Duration(milliseconds: 250));
      if (wake == null || soon.isBefore(wake)) wake = soon;
    }
    if (wake != null) {
      // Dart's timers drop what's under a millisecond: rounded up, nothing starts early.
      _timer = Timer(Duration(milliseconds: (wake.difference(now).inMicroseconds / 1000).ceil()), _pump);
    }
  }

  /// Fails every wait; nothing is counted after.
  void close() {
    _timer?.cancel();
    for (final w in _queue.values) {
      w.done.completeError(const SlotDropped());
    }
    _queue.clear();
  }
}

class _Waiter {
  final Uri uri;
  final List<int> windows;
  final String host;
  final bool Function()? wanted;
  final Object? owner;
  final done = Completer<void>();
  _Waiter(this.uri, this.windows, this.host, this.wanted, this.owner);
}

/// At most [RateLimit.requests] starts per [RateLimit.per].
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
