import 'dart:collection';

/// What an extension waited on lately: requests, free connections, rate limits, browser checks
/// and pages. Only steps that took [worth] or more, or failed, are kept, so a healthy run keeps
/// next to nothing. A script's requests don't say which call made them, so what a call waited on
/// is every step of its extension while it ran.
class Steps {
  Steps({this.keep = 64, this.worth = const Duration(seconds: 1)});

  /// Ended steps kept, newest last.
  final int keep;
  final Duration worth;
  final _clock = Stopwatch()..start();
  final _open = <int, Step>{};
  final _ended = ListQueue<Step>();
  var _next = 0;

  Duration get now => _clock.elapsed;

  /// Starts a step that began [ago] (one another isolate reports late), and returns its id.
  int begin(String kind, String host, {Duration ago = Duration.zero}) {
    final id = _next++;
    _open[id] = Step._(kind, host, now - ago);
    return id;
  }

  /// [outcome] marks a failure or an unusual answer; such a step is kept however short it was.
  void end(int id, [String? outcome]) {
    final s = _open.remove(id);
    if (s == null) return;
    s.end = now;
    s.outcome = outcome;
    if (outcome == null && s.end! - s.start < worth) return;
    _add(s);
  }

  /// A step that's over, reported in one go.
  void done(String kind, String host, Duration took, String outcome) {
    final end = now;
    _add(Step._(kind, host, end - took)
      ..end = end
      ..outcome = outcome);
  }

  /// Every open step ends, as when the engine they ran in stops.
  void endAll(String outcome) {
    for (final id in [..._open.keys]) {
      end(id, outcome);
    }
  }

  Future<T> run<T>(String kind, String host, Future<T> Function() f) async {
    final id = begin(kind, host);
    try {
      final r = await f();
      end(id);
      return r;
    } catch (e) {
      end(id, firstLine(e));
      rethrow;
    }
  }

  void _add(Step s) {
    _ended.add(s);
    while (_ended.length > keep) {
      _ended.removeFirst();
    }
  }

  /// The step open longest, if it has been open [worth] or more: what a call that ran out of
  /// time was waiting on.
  Step? get longestOpen {
    Step? best;
    for (final s in _open.values) {
      if (best == null || s.start < best.start) best = s;
    }
    return best != null && now - best.start >= worth ? best : null;
  }

  /// Steps since [from] (a [now] taken earlier), open ones included, oldest first, as JSON with
  /// times in ms from [from].
  List<Map<String, Object?>> since(Duration from) {
    final at = now;
    return [
      for (final s in [..._ended.where((s) => s.end! >= from), ..._open.values.where((s) => at - s.start >= worth)]..sort((a, b) => a.start.compareTo(b.start)))
        s.toJson(from, at),
    ];
  }

  static String firstLine(Object e) {
    final line = '$e'.split('\n').first;
    return line.length > 160 ? '${line.substring(0, 160)}…' : line;
  }
}

class Step {
  Step._(this.kind, this.host, this.start);

  /// `request` (until the answer's headers), `body`, `connection` (a free one to [host]),
  /// `rate limit`, `browser check` or `browser page`.
  final String kind;
  final String host;
  final Duration start;
  Duration? end;
  String? outcome;

  Map<String, Object?> toJson(Duration from, Duration now) => {
        'step': kind,
        'host': host,
        'at': (start - from).inMilliseconds,
        'ms': ((end ?? now) - start).inMilliseconds,
        if (end == null) 'open': true,
        'outcome': ?outcome,
      };

  /// "a browser check at www.example.com", for an error that names what a call waited on.
  String get what => switch (kind) {
        'request' => 'an answer from $host',
        'body' => 'the rest of an answer from $host',
        'connection' => 'a free connection to $host',
        'rate limit' => "$host's rate limit",
        'browser check' => 'a browser check at $host',
        'browser page' => 'a page at $host',
        _ => '$kind at $host',
      };
}
