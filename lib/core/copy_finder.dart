import 'dart:async';

import 'package:flutter/foundation.dart';

import 'catalogue.dart';
import 'compare_session.dart';
import 'copies.dart';
import 'models.dart';

/// The copies of catalogue titles on the user's sources, looked for once each is asked for: every
/// search of one goes to all the sources.
class CopyFinder extends ChangeNotifier {
  CopyFinder(this.copies, {this.away = true});
  final Copies copies;
  final bool away;

  /// Searches kept once they're over, for going back to their title.
  static const kept = 6;

  final _sessions = <String, CompareSession>{};
  final _chosen = <String, Gallery>{};
  final _asked = <String, Completer<Gallery?>>{};
  var _over = false;

  /// The search for the title [key]'s copies, once there's one.
  CompareSession? of(String key) => _sessions[key];

  /// Whether [copyOf] is still looking for the title [key].
  bool looking(String key) => _asked.containsKey(key);

  /// The copy the user chose with [use], else the best so far.
  Gallery? best(String key) => _chosen[key] ?? _sessions[key]?.compared?.ranked.firstOrNull?.$1;

  CompareSession find(CatalogueTitle t) {
    final before = _sessions.remove(t.key);
    if (before != null) return _sessions[t.key] = before;
    for (final k in [..._sessions.keys]) {
      if (_sessions.length < kept) break;
      if (!looking(k)) _sessions.remove(k)!.dispose();
    }
    final s = _sessions[t.key] = CompareSession(t.seed,
        copies: copies, own: false, away: away, batch: away ? const Duration(milliseconds: 100) : Duration.zero);
    unawaited(s.start());
    notifyListeners();
    return s;
  }

  /// The copy of [t] to go on with: the one chosen, also while it's still looking, else the best
  /// of them all. Null when no source has it, or this is closed first.
  Future<Gallery?> copyOf(CatalogueTitle t) {
    if (_chosen[t.key] case final g?) return Future.value(g);
    if (_asked[t.key] case final c?) return c.future;
    final c = _asked[t.key] = Completer<Gallery?>(), s = find(t);
    unawaited(s.done.then((_) => _answer(t.key, best(t.key))));
    notifyListeners();
    return c.future;
  }

  /// Goes on with [g] as the title [key]'s copy.
  void use(String key, Gallery g) {
    _chosen[key] = g;
    _answer(key, g);
    if (!_over) notifyListeners();
  }

  void _answer(String key, Gallery? g) {
    final c = _asked.remove(key);
    if (c == null) return;
    c.complete(_over ? null : g);
    if (!_over) notifyListeners();
  }

  @override
  void dispose() {
    _over = true;
    for (final s in _sessions.values) {
      s.dispose();
    }
    for (final k in [..._asked.keys]) {
      _answer(k, null);
    }
    super.dispose();
  }
}
