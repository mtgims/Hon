import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../sources/source.dart';
import 'blacklist.dart';
import 'change.dart';
import 'copies.dart';
import 'library.dart';
import 'models.dart';
import 'query.dart';
import 'settings.dart';
import 'telemetry.dart';
import 'versions.dart';
import 'work.dart';

/// One source's first page: every result, those the user's filters leave, or its error.
typedef SourceAnswer = ({List<Gallery> items, List<Gallery> shown, Object? error});

/// What Best versions is still doing.
enum BestStatus { names, comparing }

/// How much of a Best versions row shows: its best copy, some of the others too, or all of them.
enum RowOpen { closed, some, all }

/// A copy other than its row's best: [stats] is null while it's [waiting], and when it couldn't
/// be compared.
typedef OtherCopy = ({Gallery gallery, VersionStats? stats, bool waiting});

/// One Best versions row: a title's copies in one language, ranked as far as they're in.
class BestRow {
  BestRow(this.key, this.language, this.whole, List<Gallery> copies, this.compared, this.loaded, this.open, {this.telling = false})
      : copies = _onePerSource(copies);

  /// [LanguageRow.key].
  final String key;

  /// A base code; empty when the row holds every language.
  final String language;

  /// Whether rows differ in their language, so each says its own.
  final bool telling;

  /// The title's copies in every language, for keeping one apart.
  final VersionGroup whole;

  /// This row's copies, one per source, in search order.
  final List<Gallery> copies;

  /// Null until two copies are in.
  final Compared? compared;

  /// Keys of the copies whose stats are in.
  final Set<String> loaded;
  final RowOpen open;

  /// The best copy so far, or the first found while none is known.
  Gallery get head => compared?.ranked.firstOrNull?.$1 ?? copies.first;

  /// [head]'s, null while nothing is compared or when nothing could be.
  VersionStats? get stats => compared?.ranked.firstOrNull?.$2;

  /// Whether some copy is still on its way.
  bool get waiting => compared?.waiting.isNotEmpty ?? true;

  /// How many sources' copies are in.
  int get sourcesIn =>
      compared == null ? copies.where((g) => loaded.contains(g.key)).length : copies.length - others.where((o) => o.waiting).length;

  /// The other sources' copies: best first, then those that couldn't be compared, then those on
  /// their way.
  late final List<OtherCopy> others = () {
    final c = compared;
    if (c == null) return [for (final g in copies.skip(1)) (gallery: g, stats: null, waiting: true)];
    final seen = {head.source};
    return [
      for (final (g, s) in c.ranked) if (seen.add(g.source)) (gallery: g, stats: s, waiting: false),
      for (final g in c.failed) if (seen.add(g.source)) (gallery: g, stats: null, waiting: false),
      for (final g in c.waiting) if (seen.add(g.source)) (gallery: g, stats: null, waiting: true),
    ];
  }();

  static List<Gallery> _onePerSource(List<Gallery> l) {
    final seen = <String>{};
    return [for (final g in l) if (seen.add(g.source)) g];
  }

  bool _same(BestRow o) =>
      o.key == key &&
      o.open == open &&
      o.telling == telling &&
      _sameList(o.whole.copies, whole.copies) &&
      _sameList(o.copies, copies) &&
      setEquals(o.loaded, loaded) &&
      (o.compared == null) == (compared == null) &&
      (compared == null ||
          _sameList(o.compared!.failed, compared!.failed) &&
              _sameList(o.compared!.waiting, compared!.waiting) &&
              o.compared!.ranked.length == compared!.ranked.length &&
              [for (var i = 0; i < compared!.ranked.length; i++) i].every((i) =>
                  identical(o.compared!.ranked[i].$1, compared!.ranked[i].$1) && identical(o.compared!.ranked[i].$2, compared!.ranked[i].$2)));
}

bool _sameList<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!identical(a[i], b[i])) return false;
  }
  return true;
}

/// One search on every source, from the first request to the screen showing it: a few sources at
/// a time (a hundred starting together stalled the app for a third of a second and ran 800
/// threads), each answer filtered once when it comes in, and the parts it changed told together
/// at most every [batch], so a row is rebuilt for its own source's answer and not for the others'.
///
/// With [copies], it also works out Best versions as answers come in: the first results' series
/// pages, the title under its other names, the copies grouped by title on another isolate, and
/// each shown row's copies compared. Each of those happens once per batch, never while drawing.
class SearchSession extends ChangeNotifier with Store {
  SearchSession(this.sources, this.query,
      {required this.settings, required this.library, this.copies, this.batch = const Duration(milliseconds: 100), bool away = true})
      : _pool = Pool(settings.d('search.parallel').round()) {
    _tellBatch = Batch(batch, _tell);
    _filters = Listenable.merge([for (final k in _filterParts) settings.part(k)])..addListener(_refilter);
    _parallel = settings.part('search.parallel')..addListener(_setParallel);
    library.addListener(_libraryChanged);
    if (copies case final c?) {
      _loader = CopyLoader(c)..addListener(_bestChanged);
      _other = NameSearch.search(c, _loader!, query.text, changed: _foundChanged);
      _groups = CopyGroups(_loader!, away: away, changed: _bestChanged);
      _bestSettings = Listenable.merge([for (final k in _bestParts) settings.part(k)])..addListener(_bestSettingsChanged);
    }
  }

  final List<Source> sources;

  /// Words, tags and page limits go to each source; sorts, lists and options are per site so
  /// they don't.
  final SearchQuery query;
  final Settings settings;
  final Library library;
  final Copies? copies;

  /// How long changes gather before they're told ([Batch]).
  final Duration batch;

  static Object sourcePart(String id) => ('source', id);
  static Object rowPart(String key) => ('row', key);

  /// [done] changed.
  static const donePart = #done;

  /// [nothing] changed.
  static const nothingPart = #nothing;

  /// Which Best versions rows there are, or their order.
  static const bestPart = #best;

  /// [status] changed.
  static const statusPart = #status;

  /// Everything [_hidden] reads.
  static const _filterParts = [...Settings.filterParts, 'grid.hideSaved'];

  /// Everything Best versions reads besides the answers.
  static const _bestParts = ['versions.', Settings.chapterPart, 'browse.languages'];

  final Pool _pool;
  final _stop = Stop();
  late final Listenable _filters, _parallel;
  final _answers = <String, SourceAnswer>{};
  final _dirty = <Object>{};
  var _nothing = false;

  /// Sources searching for longer than [Copies.sourceWithin]: their answers still count, but
  /// nothing waits for them.
  final _slow = <String>{};
  late final Batch _tellBatch;

  CopyLoader? _loader;
  NameSearch? _other;
  CopyGroups? _groups;
  late final _match = NameMatch(query.text);
  Listenable? _bestSettings;
  var _bestDirty = false;

  /// Each answered source's copies for Best versions, rebuilt only when that source's change:
  /// its answer, one of its series pages, a refilter, or what it was found to have by other names.
  final _bySource = <String, List<(Gallery, CopyFacts)>>{};
  final _sourcesChanged = <String>{};
  final _foundSeen = <String, List<Gallery>>{};

  /// Series pages asked for and not in yet.
  final _pages = <String>{};
  var _rows = <BestRow>[];
  final _rowsByKey = <String, BestRow>{};
  final _open = <String, RowOpen>{};
  BestStatus? _status;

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

  /// Whether every source has answered.
  bool get done {
    read(donePart);
    return _answers.length == sources.length;
  }

  /// Whether the sources have nothing for this search, what the user's filters hide included. One
  /// too slow to wait for counts as answered until it does; when all of them fail, it isn't known.
  bool get nothing {
    read(nothingPart);
    return _nothing;
  }

  /// Works out [nothing] again. While it's so, each answer also changes who is [unanswered].
  void _checkNothing() {
    final was = _nothing;
    _nothing = _answers.length + _slow.length >= sources.length &&
        _answers.values.any((a) => a.error == null) &&
        _answers.values.every((a) => a.items.isEmpty);
    if (was || _nothing) _mark(const [nothingPart]);
  }

  /// Whether [id] failed or hasn't answered yet, as [nothing] last changed.
  bool unanswered(String id) {
    read(nothingPart);
    return _answers[id]?.error != null || !_answers.containsKey(id);
  }

  /// The keys of Best versions' rows, in order.
  List<String> get bestRows {
    read(bestPart);
    return [for (final r in _rows) r.key];
  }

  /// The row [key], or null once it's gone.
  BestRow? row(String key) {
    read(rowPart(key));
    return _rowsByKey[key];
  }

  /// What Best versions is still doing; null once nothing can change its rows.
  BestStatus? get status {
    read(statusPart);
    return _status;
  }

  /// Shows [open] of the row [key].
  void show(String key, RowOpen open) {
    _open[key] = open;
    _bestChanged();
  }

  /// [s] again, in its turn like the others.
  void retry(Source s) {
    final was = _answers.length == sources.length;
    if (_answers.remove(s.id) case (error: null, items: _, shown: _)) {
      _sourcesChanged.add(s.id);
      _bestDirty = true;
    }
    _mark([sourcePart(s.id), if (was) donePart]);
    _checkNothing();
    _run(s);
  }

  /// The query each source gets, a copy so no source changes another's.
  SearchQuery forEach() =>
      SearchQuery(text: query.text, include: [...query.include], exclude: [...query.exclude], minPages: query.minPages, maxPages: query.maxPages);

  void _run(Source s) {
    unawaited(_pool.run(() {
      final answered = s.search(forEach(), stop: _stop).then((r) => _answer(s, r.items, null), onError: (Object e) {
        if (e is! Stopped) _answer(s, const [], e);
      });
      return _stop.within(answered, copies?.sourceWithin ?? Copies.patience, onTimeout: () {
        _slow.add(s.id);
        _bestChanged();
        _checkNothing();
      });
    }, stop: _stop).catchError((Object _) {}, test: (e) => e is Stopped));
  }

  void _answer(Source s, List<Gallery> items, Object? error) {
    if (_stop.stopped) return;
    _slow.remove(s.id);
    _answers[s.id] = (items: items, shown: error == null ? _shownOf(s.id, items) : const [], error: error);
    if (error == null) {
      _sourcesChanged.add(s.id);
      _bestDirty = true;
    }
    _mark([sourcePart(s.id), if (_answers.length == sources.length) donePart]);
    _checkNothing();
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
      // Its series pages may now be hidden or shown, whether or not its results are.
      _sourcesChanged.add(id);
      final shown = _shownOf(id, a.items);
      if (listEquals(shown, a.shown)) continue;
      _answers[id] = (items: a.items, shown: shown, error: null);
      parts.add(sourcePart(id));
    }
    _bestDirty = true;
    _mark(parts);
  }

  void _setParallel() {
    final n = settings.d('search.parallel').round();
    _pool.setLimit(n);
    _other?.setParallel(n);
  }

  void _bestChanged() {
    if (_stop.stopped) return;
    _bestDirty = true;
    _mark(const []);
  }

  void _sourceChanged(String id) {
    _sourcesChanged.add(id);
    _bestChanged();
  }

  /// How deep to look or which copies count may have changed: every source's copies again.
  void _bestSettingsChanged() {
    _sourcesChanged.addAll(_answers.keys);
    _bestChanged();
  }

  void _foundChanged() {
    for (final MapEntry(key: id, value: l) in _other!.found.entries) {
      if (identical(_foundSeen[id], l)) continue;
      _foundSeen[id] = l;
      _sourcesChanged.add(id);
    }
    _bestChanged();
  }

  bool get _bestOn => _loader != null && sources.length > 1 && settings.b('versions.show');

  /// [id]'s copies: its first results as their series pages, which list alternative titles
  /// (search results seldom do: "So I'm a Spider, So What" is "Kumo Desu ga, Nani ka?" only
  /// there), asked for once; then the rest, and what it was found to have by other names.
  List<(Gallery, CopyFacts)> _copiesOf(String id, List<Gallery> shown) {
    final loader = _loader!;
    final depth = settings.d('versions.depth').round();
    final l = <(Gallery, CopyFacts)>[];
    for (final (i, g) in shown.indexed) {
      if (i >= depth) {
        l.add((g, _groups!.factsOf(g)));
        continue;
      }
      if (!loader.has(g) && _pages.add(g.key)) {
        unawaited(loader.fetch(g).then((_) {
          _pages.remove(g.key);
          if (!_stop.stopped) _sourceChanged(id);
        }));
      }
      final d = loader.fetched[g.key] ?? g;
      if (!_hidden(d)) l.add((d, _groups!.factsOf(d)));
    }
    final have = {for (final (g, _) in l) g.key};
    for (final g in _other!.found[id] ?? const <Gallery>[]) {
      if (!_hidden(g) && have.add(g.key)) l.add((g, _groups!.factsOf(g)));
    }
    return l;
  }

  /// Best versions brought up to date with everything that came in since the last batch, the
  /// parts that changed marked. Only the sources that changed are looked at again; grouping and
  /// the shown rows are worked out over everything.
  void _updateBest() {
    _bestDirty = false;
    if (!_bestOn) return;
    final loader = _loader!, other = _other!, c = copies!;
    for (final id in [..._sourcesChanged]) {
      _sourcesChanged.remove(id);
      if (_answers[id] case (error: null, :final shown, items: _)) {
        final l = _copiesOf(id, shown);
        _bySource[id] = l;
        other.update(id, l);
        // Each answer's as it comes: over every copy at once it held up a frame.
        if (!other.known) {
          for (final (g, _) in l) {
            _match.closeness(g);
          }
        }
      } else {
        if (_bySource.remove(id) != null) other.update(id, const []);
      }
    }
    final grouping = _groups!;
    grouping.update([
      for (final s in sources)
        if (_bySource[s.id] case final l?) [for (final (g, _) in l) g],
    ], settings.versionsApart);

    // With few answers in, any title looks like the only one meant.
    if (!other.known && _answers.length * 4 >= sources.length * 3) {
      final grouped = {for (final gr in grouping.groups) for (final g in gr.copies) g.key};
      final meant = _match.meant(grouping.groups, [
        for (final l in _bySource.values)
          for (final (g, _) in l)
            if (g.isSeries && !grouped.contains(g.key))
              if (loader.fetched[g.key] case final d? when !identical(d, g)) ...[if (!_hidden(d)) d] else g,
      ]);
      if (meant != null && meant.copies.length == 1) unawaited(loader.fetch(meant.copies.single));
      final paged = [for (final g in meant?.copies ?? const <Gallery>[]) if (g.isSeries && loader.has(g)) g];
      if (paged.isNotEmpty) {
        final title = paged.reduce((a, b) => _match.closeness(b) < _match.closeness(a) ? b : a);
        other.take(title, holding: _match.holding(title));
      }
    }
    final groups = _match.order(grouping.groups).take(settings.d('versions.count').round()).toList();
    for (final gr in groups) {
      grouping.load(gr, stop: _stop);
    }
    final mine = c.myLanguages(chapters: true).toList();
    final languages = [
      for (final gr in groups)
        for (final row in settings.b('versions.byLanguage') ? languageRows(gr, loader.languagesOf, mine: mine, query: query.text) : [LanguageRow('', gr)])
          (gr, row),
    ];
    final telling = {for (final (_, row) in languages) row.language}.length > 1;
    final rows = [
      for (final (gr, row) in languages)
        BestRow(row.key, row.language, gr, row.group.copies, loader.compare(row.group, partial: true, language: row.language),
            {for (final g in row.group.copies) if (loader.copy(g, language: row.language)?.$2 != null) g.key}, _open[row.key] ?? RowOpen.closed,
            telling: telling),
    ];
    final parts = <Object>[];
    if (!listEquals([for (final r in rows) r.key], [for (final r in _rows) r.key])) parts.add(bestPart);
    final byKey = {for (final r in rows) r.key: r};
    for (final k in {..._rowsByKey.keys, ...byKey.keys}) {
      final was = _rowsByKey[k], now = byKey[k];
      if (was == null || now == null || !was._same(now)) parts.add(rowPart(k));
    }
    _rows = rows;
    _rowsByKey
      ..clear()
      ..addAll(byKey);
    // One line for as long as anything may still change the groups: shown and hidden by each
    // answer and series page, it blinked at the bottom.
    final status = rows.isEmpty
        ? null
        : other.busy
            ? BestStatus.names
            : (_answers.length + _slow.length < sources.length || _pages.isNotEmpty || rows.any((r) => r.compared?.measuring ?? true) ? BestStatus.comparing : null);
    if (status != _status) parts.add(statusPart);
    _status = status;
    _dirty.addAll(parts);
  }

  void _mark(Iterable<Object> parts) {
    if (_stop.stopped) return;
    _dirty.addAll(parts);
    _tellBatch.mark();
  }

  void _tell() {
    while (_bestDirty && !_stop.stopped) {
      _updateBest();
    }
    if (_dirty.isEmpty) return;
    final parts = [..._dirty];
    _dirty.clear();
    changed(parts);
  }

  /// No source starts after this, answers still coming are dropped, and nothing is told. Series
  /// and sample pages already loading finish into [Copies]' cache for whoever asks next.
  @override
  void dispose() {
    _stop.stop();
    _tellBatch.close();
    _filters.removeListener(_refilter);
    _parallel.removeListener(_setParallel);
    _bestSettings?.removeListener(_bestSettingsChanged);
    library.removeListener(_libraryChanged);
    _other?.stop();
    _groups?.dispose();
    _loader?.dispose();
    super.dispose();
  }
}
