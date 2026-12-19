import 'dart:async';

import 'package:flutter/foundation.dart';

import '../sources/source.dart';
import 'blacklist.dart';
import 'change.dart';
import 'library.dart';
import 'models.dart';
import 'query.dart';
import 'settings.dart';
import 'telemetry.dart';
import 'work.dart';

/// One source's first page: every result, those the user's filters leave, or its error.
typedef SourceAnswer = ({List<Gallery> items, List<Gallery> shown, Object? error});

/// One search on every source, from the first request to the screen showing it: a few sources at
/// a time (a hundred starting together stalled the app for a third of a second and ran 800
/// threads), each answer filtered once when it comes in, and the parts it changed told together
/// at most every [batch], so a row is rebuilt for its own source's answer and not for the others'.
class SearchSession extends ChangeNotifier with Store {
  SearchSession(this.sources, this.query, {required this.settings, required this.library, this.batch = const Duration(milliseconds: 100)})
      : _pool = Pool(settings.d('search.parallel').round()) {
    _filters = Listenable.merge([for (final k in _filterParts) settings.part(k)])..addListener(_refilter);
    library.addListener(_libraryChanged);
  }

  final List<Source> sources;

  /// Words, tags and page limits go to each source; sorts, lists and options are per site so
  /// they don't.
  final SearchQuery query;
  final Settings settings;
  final Library library;

  /// How long changes gather before they're told; zero tells each at once.
  final Duration batch;

  static Object sourcePart(String id) => ('source', id);

  /// [found] changed.
  static const foundPart = #found;

  /// [done] changed.
  static const donePart = #done;

  /// Everything [_hidden] reads.
  static const _filterParts = ['bl.', 'rules', 'disabledLists', 'grid.hideSaved'];

  final Pool _pool;
  final _stop = Stop();
  late final Listenable _filters;
  final _answers = <String, SourceAnswer>{};
  final _dirty = <Object>{};
  Timer? _timer;

  void start() {
    Telemetry.log('allSearch', {'sources': sources.length});
    for (final s in sources) {
      _run(s);
    }
  }

  /// [id]'s answer; null while it waits its turn or searches.
  SourceAnswer? answer(String id) {
    read(sourcePart(id));
    return _answers[id];
  }

  /// Each source that answered without an error → its shown results, in the sources' order.
  Map<String, List<Gallery>> get found {
    read(foundPart);
    return {
      for (final s in sources)
        if (_answers[s.id] case (error: null, :final shown, items: _)) s.id: shown,
    };
  }

  /// Whether every source has answered.
  bool get done {
    read(donePart);
    return _answers.length == sources.length;
  }

  /// [s] again, in its turn like the others.
  void retry(Source s) {
    final was = _answers.length == sources.length;
    if (_answers.remove(s.id) case (error: null, items: _, shown: _)) _mark([foundPart]);
    _mark([sourcePart(s.id), if (was) donePart]);
    _run(s);
  }

  /// The query each source gets, a copy so no source changes another's.
  SearchQuery forEach() =>
      SearchQuery(text: query.text, include: [...query.include], exclude: [...query.exclude], minPages: query.minPages, maxPages: query.maxPages);

  void _run(Source s) {
    unawaited(_pool.run(() => s.search(forEach(), stop: _stop), stop: _stop).then((r) => _answer(s, r.items, null), onError: (Object e) {
      if (e is! Stopped) _answer(s, const [], e);
    }));
  }

  void _answer(Source s, List<Gallery> items, Object? error) {
    if (_stop.stopped) return;
    _answers[s.id] = (items: items, shown: error == null ? _shownOf(s.id, items) : const [], error: error);
    _mark([sourcePart(s.id), if (error == null) foundPart, if (_answers.length == sources.length) donePart]);
  }

  List<Gallery> _shownOf(String id, List<Gallery> items) {
    assert(() {
      if (items.isEmpty) return true;
      final (_, seen) = Reads.of(() => _hidden(items.first));
      final left = Reads.missing(seen, [for (final k in _filterParts) settings.part(k)]);
      return left.isEmpty ? true : throw StateError('The search filters by $left but listens only to $_filterParts');
    }());
    return Telemetry.time('filter', () => [for (final g in items) if (!_hidden(g)) g], () => {'src': id, 'n': items.length});
  }

  bool _hidden(Gallery g) {
    if (settings.b('grid.hideSaved') && library.byKey.containsKey(g.key)) return true;
    return settings.verdict(g, 'browse').action == BlAction.hide;
  }

  void _libraryChanged() {
    if (settings.b('grid.hideSaved')) _refilter();
  }

  /// A filter, or the library with saved titles hidden, changed: any result may now be hidden or
  /// shown, so every answer is checked again, and the sources whose rows differ are told.
  void _refilter() {
    if (_stop.stopped) return;
    final parts = <Object>[];
    for (final MapEntry(key: id, value: a) in [..._answers.entries]) {
      if (a.error != null) continue;
      final shown = _shownOf(id, a.items);
      if (listEquals(shown, a.shown)) continue;
      _answers[id] = (items: a.items, shown: shown, error: null);
      parts.add(sourcePart(id));
    }
    if (parts.isNotEmpty) _mark([...parts, foundPart]);
  }

  void _mark(Iterable<Object> parts) {
    if (_stop.stopped) return;
    _dirty.addAll(parts);
    if (batch == Duration.zero) return _tell();
    _timer ??= Timer(batch, _tell);
  }

  void _tell() {
    _timer = null;
    if (_dirty.isEmpty || _stop.stopped) return;
    final parts = [..._dirty];
    _dirty.clear();
    changed(parts);
  }

  /// No source starts after this, answers still coming are dropped, and nothing is told.
  @override
  void dispose() {
    _stop.stop();
    _timer?.cancel();
    _filters.removeListener(_refilter);
    library.removeListener(_libraryChanged);
    super.dispose();
  }
}
