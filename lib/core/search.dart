import 'dart:async';

import '../sources/source.dart';
import 'models.dart';
import 'query.dart';
import 'telemetry.dart';
import 'work.dart';

/// One search on every source: a few at a time (a hundred starting together stalled the app for
/// a third of a second and ran 800 threads), each source's first page or error as it comes.
class SourceSearch {
  SourceSearch(this.sources, this.query, {required int parallel, required this.changed}) : _pool = Pool(parallel);

  final List<Source> sources;

  /// Words, tags and page limits go to each source; sorts, lists and options are per site so
  /// they don't.
  final SearchQuery query;

  /// Called after each answer.
  final void Function() changed;

  final Pool _pool;
  final _stop = Stop();

  /// First page or error per source; null while it searches, absent while it waits its turn.
  final results = <String, ({List<Gallery> items, Object? error})?>{};

  void start() {
    Telemetry.log('allSearch', {'sources': sources.length});
    for (final s in sources) {
      _run(s);
    }
  }

  /// [s] again, in its turn like the others.
  void retry(Source s) => _run(s);

  /// No source starts after this, and answers still coming are dropped.
  void stop() => _stop.stop();

  SearchQuery forEach() =>
      SearchQuery(text: query.text, include: [...query.include], exclude: [...query.exclude], minPages: query.minPages, maxPages: query.maxPages);

  void _run(Source s) {
    results.remove(s.id);
    unawaited(_pool.run(() {
      results[s.id] = null;
      return s.search(forEach(), stop: _stop);
    }, stop: _stop).then((r) => _answer(s, (items: r.items, error: null)), onError: (Object e) {
      if (e is! Stopped) _answer(s, (items: const <Gallery>[], error: e));
    }));
  }

  void _answer(Source s, ({List<Gallery> items, Object? error}) r) {
    if (_stop.stopped) return;
    results[s.id] = r;
    changed();
  }
}
