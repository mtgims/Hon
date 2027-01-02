import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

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

/// One title of a whole search, once however many of the sources have it.
class FoundTitle {
  const FoundTitle(this.key, this.copies, {this.languages = const [], this.rows = const []});

  /// [VersionGroup.key].
  final String key;

  /// One per source, in every language.
  final List<Gallery> copies;

  /// The base codes its copies are known to be in, the user's first.
  final List<String> languages;

  /// Its copies compared, a row for each language, as [languages] goes; one row when the user
  /// wants no row per language. Empty for one copy, and until [SearchSession.compare] asks.
  final List<BestRow> rows;

  /// What the title shows until another language is asked for.
  BestRow? get row => rows.firstOrNull;
  Gallery get head => row?.head ?? copies.first;

  bool _same(FoundTitle o) =>
      o.key == key &&
      _sameList(o.copies, copies) &&
      listEquals(o.languages, languages) &&
      o.rows.length == rows.length &&
      [for (var i = 0; i < rows.length; i++) i].every((i) => rows[i]._same(o.rows[i]));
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
/// pages (the likely ones first, [_levelOf]), the title under its other names, the copies grouped by title on another isolate, and
/// each shown row's copies compared. Each of those happens once per batch, never while drawing.
class SearchSession extends ChangeNotifier with Store {
  SearchSession(this.sources, this.query,
      {required this.settings, required this.library, this.copies, this.batch = const Duration(milliseconds: 100), bool away = true, int? atOnce})
      : _atOnce = atOnce ?? copies?.atOnce ?? Copies.sourcesAtOnce {
    _tellBatch = Batch(batch, _tell);
    _filters = Listenable.merge([for (final k in _filterParts) settings.part(k)])..addListener(_refilter);
    library.addListener(_libraryChanged);
    if (copies case final c?) {
      _loader = CopyLoader(c, turns: _turns)..addListener(_bestChanged);
      _other = NameSearch.search(c, _loader!, query.text, changed: _foundChanged)..order = _quickest;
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

  /// [nothing] or [empty] changed.
  static const nothingPart = #nothing;

  /// Which Best versions rows there are, or their order.
  static const bestPart = #best;

  /// [status] changed.
  static const statusPart = #status;

  /// Which [titles] there are, or their order.
  static const titlesPart = #titles;
  static Object titlePart(String key) => ('title', key);

  /// [answered], [failed] or [hidden] changed.
  static const answersPart = #answers;

  /// Everything [_hidden] reads.
  static const _filterParts = [...Settings.filterParts, 'grid.hideSaved'];

  /// Everything Best versions reads besides the answers.
  static const _bestParts = ['versions.', Settings.chapterPart, 'browse.languages'];

  final int _atOnce;
  late final _pool = Pool(_atOnce);
  final _stop = Stop();
  late final Listenable _filters;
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
  final _bySource = <String, List<Gallery>>{};
  final _sourcesChanged = <String>{};
  final _foundSeen = <String, List<Gallery>>{};

  /// Series pages asked for and not in yet.
  final _pages = <String>{};

  /// Series and sample pages at once: more keep the processor from drawing.
  static const _loads = 32, _loadsScrolling = 8, _urgentScrolling = 16, _loadsCovered = 2;
  final _turns = Turns(_loads, patience: const Duration(seconds: 2), spare: 8);

  Timer? _still;
  var _moving = false, _covered = false;

  /// Fewer pages load while the results are scrolled, and until they've been still for a moment:
  /// one swipe seldom comes alone.
  void scrolling(bool now) {
    _still?.cancel();
    if (_stop.stopped) return;
    if (now) {
      _moving = true;
      _setLimits();
    } else {
      _still = Timer(const Duration(seconds: 1), () {
        _moving = false;
        _setLimits();
      });
    }
  }

  /// While another page covers the results little more is started, so that page gets the
  /// processor; the rest goes on once they show again.
  void covered(bool now) {
    if (_stop.stopped || now == _covered) return;
    _covered = now;
    _setLimits();
    if (now) return;
    _resting?.cancel();
    if (_bestDirty) _mark(const []);
  }

  void _setLimits() {
    _pool.setLimit(_covered ? 1 : _atOnce);
    _other?.setLimit(_covered ? 1 : copies!.atOnce);
    _covered
        ? _turns.setLimit(_loadsCovered)
        : _moving
            ? _turns.setLimit(_loadsScrolling, urgent: _urgentScrolling)
            : _turns.setLimit(_loads);
  }

  static const _unlikely = 3;

  /// How soon the series page of [g], a source's result number [i] of [n], is wanted: 0 when it's
  /// the title by a name known so far, or titled as searched; 1 the first of a few that show
  /// nothing of the words, which the site found by a name it doesn't show; 2 titled with the words
  /// among others; else [_unlikely].
  int _levelOf(Gallery g, int i, int n) {
    if (_isTitle(g) || _match.named(g)) return 0;
    return !_match.far(g) ? 2 : (i == 0 && n <= 3 ? 1 : _unlikely);
  }

  bool _isTitle(Gallery g) => _other!.names?.matchesFacts(_groups!.factsOf(g)) ?? false;

  void _open(Gallery g, int level, void Function(Gallery? d) then) {
    if (_loader!.has(g) || !_pages.add(g.key)) return;
    unawaited(_loader!.fetch(g, level: level).then((d) {
      _pages.remove(g.key);
      if (_stop.stopped) return;
      if (d != null) _workOut(d);
      then(d);
    }));
  }

  /// What Best versions will want to know of [g], worked out as it comes in: a whole batch's at
  /// once holds up a frame.
  void _workOut(Gallery g) {
    _match.closeness(g);
    _loader!.languagesOf(g);
    if (_isTitle(g) || !_match.far(g)) {
      final by = settings.b('versions.byLanguage') ? _loader!.languagesOf(g) ?? const {''} : const {''};
      for (final l in by) {
        _loader!.copy(g, language: l);
      }
    }
  }

  /// When each source answered.
  final _answeredAt = <String, Duration>{};
  final _began = Stopwatch()..start();

  /// Sources in the user's languages, or in several, first; of those, the quickest to answer.
  List<String> _quickest(Set<String> ids) {
    final mine = copies!.myLanguages(chapters: true);
    final by = {
      for (final id in ids)
        id: (
          switch (copies!.sources[id]?.languages) { [final l] when mine.isNotEmpty && !mine.contains(baseLanguage(l)) => 1, _ => 0 },
          _answeredAt[id] ?? Duration.zero,
        ),
    };
    return [...ids]..sort((a, b) {
        final x = by[a]!, y = by[b]!;
        return x.$1 != y.$1 ? x.$1 - y.$1 : x.$2.compareTo(y.$2);
      });
  }

  /// Each source's results by name as they were last looked at.
  final _looked = <String, List<Gallery>>{};

  /// Opens the first results of the searches by name that don't say they're the title: their
  /// series pages may.
  void _openFound() {
    final other = _other!;
    for (final MapEntry(key: id, value: l) in other.results.entries) {
      if (identical(_looked[id], l)) continue;
      _looked[id] = l;
      if (other.found[id]?.isNotEmpty ?? false) continue;
      for (final g in l.where((g) => g.isSeries && copies!.shown(g)).take(copies!.depth)) {
        _open(g, _unlikely, (d) {
          if (d == null) return;
          other.pageIn(id, d);
          _foundChanged();
        });
      }
    }
  }

  var _rows = <BestRow>[];
  final _rowsByKey = <String, BestRow>{};
  final _shownAs = <String, RowOpen>{};
  BestStatus? _status;

  /// Every group, the closest to the words searched first, and the rows made of the compared ones.
  var _groupsInOrder = const <VersionGroup>[];

  /// The groups compared.
  final _comparing = <VersionGroup>{};
  final _also = <String>{};
  var _listed = false;
  var _titles = <FoundTitle>[];
  final _titlesByKey = <String, FoundTitle>{};

  /// Works out [titles] from now on.
  void listTitles() {
    if (_listed) return;
    _listed = true;
    _bestChanged();
  }

  /// Every title found, once however many sources have it and in whatever languages, the closest
  /// to the words searched first. Empty until [listTitles].
  List<FoundTitle> get titles {
    read(titlesPart);
    return _titles;
  }

  FoundTitle? title(String key) {
    read(titlePart(key));
    return _titlesByKey[key];
  }

  /// The title [g] is a copy of, whatever its key is by now.
  FoundTitle? titleWith(Gallery g) => _titles.where((t) => t.copies.any((c) => c.key == g.key)).firstOrNull;

  /// Compares [t]'s copies, if they aren't yet.
  void compare(FoundTitle t) {
    if (t.row == null && t.copies.length > 1 && _also.add(t.copies.first.key)) _bestChanged();
  }

  /// How many sources have answered, with an error too.
  int get answered {
    read(answersPart);
    return _answers.length;
  }

  /// The sources whose search failed.
  List<(Source, Object)> get failed {
    read(answersPart);
    return [for (final s in sources) if (_answers[s.id]?.error case final e?) (s, e)];
  }

  /// How many results the user's filters hide.
  int get hidden {
    read(answersPart);
    return _answers.values.fold(0, (n, a) => n + a.items.length - a.shown.length);
  }

  void start() {
    Telemetry.log('allSearch', {'sources': sources.length});
    (copies?.failingLast(sources, (s) => s.id) ?? sources).forEach(_run);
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

  /// [nothing], and no Best versions rows either (from titles searched under other names).
  bool get empty {
    read(nothingPart);
    return _nothing && _rows.isEmpty;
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
    _shownAs[key] = open;
    _bestChanged();
  }

  /// [s] again, in its turn like the others.
  void retry(Source s) {
    final was = _answers.length == sources.length;
    if (_answers.remove(s.id) case (error: null, items: _, shown: _)) {
      _sourcesChanged.add(s.id);
      _bestDirty = true;
    }
    _mark([sourcePart(s.id), answersPart, if (was) donePart]);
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
        copies?.failing.add(s.id);
        _bestChanged();
        _checkNothing();
      });
    }, stop: _stop, letGo: s.onCheck).catchError((Object _) {}, test: (e) => e is Stopped));
  }

  void _answer(Source s, List<Gallery> items, Object? error) {
    if (_stop.stopped) return;
    _slow.remove(s.id);
    _answeredAt[s.id] ??= _began.elapsed;
    error == null ? copies?.failing.remove(s.id) : copies?.failing.add(s.id);
    _answers[s.id] = (items: items, shown: error == null ? _shownOf(s.id, items) : const [], error: error);
    if (error == null) {
      if (_bestOn) _answers[s.id]!.shown.forEach(_match.closeness);
      _sourcesChanged.add(s.id);
      _bestDirty = true;
    }
    _mark([sourcePart(s.id), answersPart, if (_answers.length == sources.length) donePart]);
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
      parts.addAll([sourcePart(id), answersPart]);
    }
    _bestDirty = true;
    _mark(parts);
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
    final depth = copies!.depth;
    final l = <(Gallery, CopyFacts)>[];
    for (final (i, g) in shown.indexed) {
      if (i >= depth) {
        l.add((g, _groups!.factsOf(g)));
        continue;
      }
      _open(g, _levelOf(g, i, shown.length), (_) => _sourceChanged(id));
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
    if (!_bestOn) {
      _groupsInOrder = const [];
      _comparing.clear();
      _updateTitles();
      return;
    }
    final loader = _loader!, other = _other!, c = copies!;
    final answers = <String, List<(Gallery, CopyFacts)>>{};
    for (final id in [..._sourcesChanged]) {
      _sourcesChanged.remove(id);
      if (_answers[id] case (error: null, :final shown, items: _)) {
        final l = answers[id] = _copiesOf(id, shown);
        _bySource[id] = [for (final (g, _) in l) g];
      } else {
        if (_bySource.remove(id) != null) answers[id] = const [];
      }
    }
    other.update(answers);
    _openFound();
    final grouping = _groups!;
    grouping.update([
      for (final s in sources) _bySource[s.id] ?? const [],
    ], settings.versionsApart);

    // With few answers in, any title looks like the only one meant.
    if (!other.known && _answers.length * 4 >= sources.length * 3) {
      final grouped = {for (final gr in grouping.groups) for (final g in gr.copies) g.key};
      final meant = _match.meant(grouping.groups, [
        for (final l in _bySource.values)
          for (final g in l)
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
    final inOrder = _groupsInOrder = _match.order(grouping.groups), first = copies!.compared;
    final groups = [
      ...inOrder.take(first),
      if (_also.isNotEmpty)
        for (final gr in inOrder.skip(first))
          if (gr.copies.any((g) => _also.contains(g.key))) gr,
    ];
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
        _bestRow(gr, row, telling: telling),
    ];
    final parts = <Object>[];
    if (!listEquals([for (final r in rows) r.key], [for (final r in _rows) r.key])) parts.add(bestPart);
    if (_nothing && rows.isEmpty != _rows.isEmpty) parts.add(nothingPart);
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
    _comparing
      ..clear()
      ..addAll(groups);
    _updateTitles();
  }

  BestRow _bestRow(VersionGroup whole, LanguageRow row, {required bool telling}) {
    final loader = _loader!, copies = row.group.copies;
    return BestRow(row.key, row.language, whole, copies, loader.compare(row.group, partial: true, language: row.language),
        {for (final g in copies) if (loader.copy(g, language: row.language)?.$2 != null) g.key}, _shownAs[row.key] ?? RowOpen.closed,
        telling: telling);
  }

  FoundTitle _titleOf(VersionGroup gr) {
    final loader = _loader;
    if (loader == null) return FoundTitle(gr.key, BestRow._onePerSource(gr.copies));
    final by = languageRows(gr, loader.languagesOf, mine: copies!.myLanguages(chapters: true).toList(), query: query.text, least: 1);
    return FoundTitle(
      gr.key,
      BestRow._onePerSource(gr.copies),
      languages: [for (final r in by) if (r.language.isNotEmpty) r.language],
      rows: [
        if (_comparing.contains(gr))
          for (final r in settings.b('versions.byLanguage') ? by : [LanguageRow('', gr)]) _bestRow(gr, r, telling: by.length > 1),
      ],
    );
  }

  void _updateTitles() {
    if (!_listed) return;
    final all = <({int close, int single, int place, FoundTitle title})>[];
    final placed = <String>{};
    void add(FoundTitle t, int place) {
      placed.addAll([for (final g in t.copies) g.key]);
      all.add((close: t.copies.map(_match.closeness).reduce(math.min), single: t.copies.length > 1 ? 0 : 1, place: place, title: t));
    }

    for (final gr in _groupsInOrder) {
      // A source can list one title twice; the second is no other title.
      placed.addAll([for (final g in gr.copies) g.key]);
      add(_titleOf(gr), all.length);
    }
    for (final s in sources) {
      final found = _bestOn ? _bySource[s.id] ?? const <Gallery>[] : _answers[s.id]?.shown ?? const [];
      for (final (i, g) in found.indexed) {
        if (!placed.contains(g.key)) add(_titleOf(VersionGroup([g])), i);
      }
    }
    final order = [for (var i = 0; i < all.length; i++) i]
      ..sort((a, b) {
        final x = all[a], y = all[b];
        final by = x.close != y.close ? x.close - y.close : x.single != y.single ? x.single - y.single : x.place - y.place;
        return by != 0 ? by : a - b;
      });
    final titles = [for (final i in order) all[i].title];
    final byKey = {for (final t in titles) t.key: t};
    if (!listEquals([for (final t in titles) t.key], [for (final t in _titles) t.key])) _dirty.add(titlesPart);
    for (final MapEntry(key: k, value: was) in _titlesByKey.entries) {
      final now = byKey[k];
      if (now == null || !now._same(was)) _dirty.add(titlePart(k));
    }
    _titles = titles;
    _titlesByKey
      ..clear()
      ..addAll(byKey);
  }

  void _mark(Iterable<Object> parts) {
    if (_stop.stopped) return;
    _dirty.addAll(parts);
    _tellBatch.mark();
  }

  /// Until when Best versions waits to be brought up to date again, so that it takes no more than
  /// a small part of the time however many copies there are, and less while the results are
  /// scrolled or covered. Answers are told meanwhile.
  Timer? _resting;
  static const _restMost = Duration(milliseconds: 250), _restMoving = Duration(milliseconds: 600);

  void _rest(Duration worked) {
    if (batch == Duration.zero || _stop.stopped) return;
    final slow = _moving || _covered, d = slow ? _restMoving : worked * 10;
    if (d <= batch) return;
    _resting = Timer(slow || d < _restMost ? d : _restMost, () {
      if (_bestDirty) _mark(const []);
    });
  }

  void _tell() {
    if (!(_resting?.isActive ?? false)) {
      final worked = Stopwatch()..start();
      while (_bestDirty && !_stop.stopped) {
        _updateBest();
      }
      _rest(worked.elapsed);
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
    _resting?.cancel();
    _still?.cancel();
    _filters.removeListener(_refilter);
    _bestSettings?.removeListener(_bestSettingsChanged);
    library.removeListener(_libraryChanged);
    _other?.stop();
    _groups?.dispose();
    _loader?.dispose();
    super.dispose();
  }
}
