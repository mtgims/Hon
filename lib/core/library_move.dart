import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../sources/source.dart';
import 'background.dart' show otherWork;
import 'change.dart';
import 'chapter_filter.dart';
import 'copies.dart';
import 'history.dart';
import 'l10n.dart';
import 'migrate.dart';
import 'models.dart';
import 'query.dart';
import 'settings.dart';
import 'shelf.dart';
import 'telemetry.dart';
import 'versions.dart';
import 'work.dart';

/// Where a title of a [LibraryMove] is.
enum MoveState {
  waiting,

  /// Better elsewhere, for certain.
  ready,

  /// Better elsewhere, for the user to look at.
  check,

  /// No copy worth leaving its own for.
  best,

  /// Its own source is gone, and no other has it.
  missing,

  /// The sources didn't answer.
  failed,
  moved,
}

/// Why a copy is left for the user to look at.
enum MoveDoubt {
  /// Its own source didn't open it, so there's nothing to compare with but what the library has.
  silent,

  /// Its sample pages didn't load.
  broken,

  /// The title was matched only by other names of both.
  names,

  /// Other authors.
  authors,

  /// The source has several titles by that name.
  several,

  /// It has fewer chapters (or pages) than the library's copy.
  fewer,

  /// It lacks chapters the user read, whose progress would stay behind.
  unread,
}

/// Where an imported title was read: that site's [source], null when it isn't installed, and the
/// title's [page] there when its address says.
typedef Home = ({String? source, Gallery? page});

/// A library title being moved, by its series key: it's looked up in the library when needed.
class MovingTitle {
  MovingTitle(this.gallery, {this.leave = false, this.home});

  /// As it was in the library when it joined the move, for showing it.
  final Gallery gallery;

  /// It goes to its best copy elsewhere, however good its own is.
  final bool leave;

  /// An imported title, which nothing opens until it's on a source: it moves by itself once its
  /// copy is certain. That's looked for first on the site it was read on.
  final Home? home;

  /// [home]'s site didn't answer: another source's copy waits for the user.
  bool _homeSilent = false;

  /// It moved by itself and was put back: the user decides from there.
  bool _putBack = false;
  bool get _goes => home != null && !_homeSilent && !_putBack && !_settled;
  String get key => gallery.seriesKey;

  MoveState state = MoveState.waiting;

  /// What it's read in ([Copies.languageOf]).
  String _language = '';

  /// Its best copy, with chapters until it's moved.
  Gallery? to;
  Set<MoveDoubt> doubts = const {};

  /// Its own source not opening it is a reason to go, not to stay.
  bool get _sure => doubts.every((d) => d == MoveDoubt.silent);

  /// What the library's copy and [to] hold.
  VersionStats mine = const VersionStats(), stats = const VersionStats();

  /// Read chapters [to] lacks.
  int lost = 0;

  /// No other source has it: every one asked answered.
  bool alone = false;

  /// Nothing was found, but some sources failed.
  bool _unsure = false;

  /// Ticked: [LibraryMove.move] takes it.
  bool on = false;

  /// Taken out of the library since.
  bool _gone = false;

  /// The user ticked, unticked or picked its copy: it stays as they left it.
  bool _settled = false;

  /// The sources that answered for it: one that failed may still have it.
  final _answered = <String>{};

  /// Every source likely to have it was asked.
  bool _deep = false;
}

/// Migrate library: its titles compared on the sources in their language, ranked as Compare
/// sources does, several titles at a time. Someone with a hundred sources can't have each asked
/// for each of a thousand titles: a title is asked of the likeliest few, then of the next few, and
/// so on while that finds a better copy ([_Record] learns which they are); then those better elsewhere that the user leaves
/// ticked are moved together. It belongs to the app, not to a page: a big library takes a while,
/// and it goes on while the user reads.
///
/// Its parts are the titles' keys, [groupsPart] (which titles are where, and how many are
/// ticked) and [workPart] (what it's doing).
class LibraryMove extends ChangeNotifier with Store {
  LibraryMove({required this.copies, required this.shelf, required this.history, required this.settings, required this.filesKept, Duration batch = const Duration(milliseconds: 100), this.grace = const Duration(milliseconds: 2500), this.sluggish = const Duration(seconds: 2), this.patience = const Duration(seconds: 15), this.onMoved}) {
    _tell = Batch(batch, _told);
  }

  final Copies copies;
  final Shelf shelf;
  final History history;
  final Settings settings;

  /// Whether a series has downloads, which stay on disk.
  final bool Function(String seriesKey) filesKept;

  /// Told of each move made, before the next.
  final Future<void> Function(Migration)? onMoved;

  /// How long a title waits for a [wave] before going on with the copies that are in.
  final Duration grace;

  /// A source whose answers take longer is asked last: only for what no other has. Less than
  /// [grace], or one dropped after it would never be known as slow.
  final Duration sluggish;

  /// How long a source's search may take, for a title nothing was found for yet.
  final Duration patience;

  static const groupsPart = #groups, workPart = #work;

  /// Titles compared at once, so a slow source holds up its own answers and not the others'.
  static const atOnce = 10;

  /// Titles one source is asked for at once, until its rate limit holds them back: then one, as
  /// more would only wait on each other.
  static const perSource = 3;

  /// Sources a title is asked of at a time, and after how many it's given up as missing,
  /// once the sources left are known not to have much.
  static const wave = 8, waves = 4;

  /// Sources whose copies are the best one's length that say it's complete.
  static const agreeing = 3;

  /// Titles moved in one go: the most a stop waits for.
  static const chunk = 50;

  /// Failures in a row after which a source isn't asked again, and titles in a row without any
  /// answer after which the search pauses.
  static const failuresInARow = 3;

  final _titles = <String, MovingTitle>{};
  final _queue = ListQueue<String>();
  final _groups = {for (final s in MoveState.values) s: <String>[]};
  final _done = <Migration>[];
  final _stop = Stop();
  late final Batch _tell;
  final _changed = <Object>{};
  Stop? _searching, _moving;
  var _failures = 0, _chosen = 0;
  String? _trouble;
  late final _pool = Pool(2 * copies.atOnce);
  final _turns = <String, Pool>{};

  /// What the titles so far said of each source.
  final _records = <String, _Record>{};

  /// Failures in a row of each source's searches, and of its own titles' pages.
  final _missed = <String, int>{}, _missedPages = <String, int>{};

  /// How long each source's answers took lately, in milliseconds, and how many there were.
  final _pace = <String, (double, int)>{};

  bool _isSluggish(String source) => switch (_pace[source]) { (final ms, final n) => n > 1 && ms > sluggish.inMilliseconds, null => false };

  /// [ended] false: it was dropped after [took], so it takes at least that.
  void _timed(String source, Duration took, {bool ended = true}) {
    if (!ended && took <= sluggish) return;
    final (ms, n) = _pace[source] ?? (0.0, 0);
    final now = math.max(took.inMilliseconds.toDouble(), ended ? 0.0 : ms);
    _pace[source] = (n == 0 ? now : ms + (now - ms) * .3, n + 1);
  }

  /// [titles] join it, those it doesn't have yet. [leave]: whatever their own copies are like.
  /// [home]: they were imported ([MovingTitle.home]).
  void add(Iterable<Gallery> titles, {bool leave = false, Home Function(Gallery)? home}) {
    for (final g in titles) {
      // The user's own files aren't a site's.
      if (g.source == 'local') continue;
      final old = _titles[g.seriesKey];
      if (old != null) {
        if (_moving != null || _going.contains(old.key) || _goingDeeper.contains(old.key) || old.leave == leave && (old.home != null || home == null) && !old._gone) continue;
        _drop([old]);
        _queue.remove(old.key);
        _deeper.remove(old.key);
      }
      _titles[g.seriesKey] = MovingTitle(g, leave: leave, home: home?.call(g));
      if (old == null && !leave) _held[g.source] = (_held[g.source] ?? 0) + 1;
      _queue.add(g.seriesKey);
    }
    _mark([groupsPart, workPart]);
  }

  int get total => _titles.length;
  bool get hasImported => _titles.values.any((t) => t.home != null);

  /// How many were looked for.
  int get looked {
    read(workPart);
    return _titles.length - _queue.length - _going.length;
  }

  final _going = <String>{};

  /// Titles compared, but not yet on every source likely to have them: they're looked for there
  /// once each title has its first answer. One can have larger pages than those that agreed on
  /// the chapters.
  final _deeper = ListQueue<String>();
  final _goingDeeper = <String>{};
  var _deeperOf = 0;

  /// How that goes; null while titles still wait for their first answer, or when it's over.
  ({int done, int of})? get deeper {
    read(workPart);
    if (_queue.isNotEmpty || _going.isNotEmpty || _deeper.isEmpty && _goingDeeper.isEmpty) return null;
    return (done: _deeperOf - _deeper.length - _goingDeeper.length, of: _deeperOf);
  }

  /// About how long the rest takes, once enough titles are in to say.
  Duration? get left {
    read(workPart);
    final (at, of) = switch (deeper) { (:final done, :final of) => (done, of), null => (looked, total) };
    final done = at - _before;
    if (_searching == null || done < atOnce) return null;
    return _took.elapsed * ((of - at) / done);
  }

  final _took = Stopwatch();
  var _before = 0;

  bool get searching {
    read(workPart);
    return _searching != null;
  }

  bool get moving {
    read(workPart);
    return _moving != null;
  }

  /// How many sources stopped answering, and are left out.
  @visibleForTesting
  int get silent {
    read(workPart);
    return _missed.values.where((n) => n >= failuresInARow).length;
  }

  /// Why the search paused, or a move failed.
  String? get trouble {
    read(workPart);
    return _trouble;
  }

  /// Whether titles are left to look for.
  bool get unfinished {
    read(workPart);
    return _queue.isNotEmpty || _deeper.isNotEmpty;
  }

  /// The keys of the titles in [state], in the order they got there.
  List<String> group(MoveState state) {
    read(groupsPart);
    return _groups[state]!;
  }

  /// How many are ticked.
  int get chosen {
    read(groupsPart);
    return _chosen;
  }

  bool get canUndo {
    read(groupsPart);
    return _done.isNotEmpty;
  }

  MovingTitle title(String key) {
    read(key);
    return _titles[key]!;
  }

  void _mark(Iterable<Object> parts) {
    _changed.addAll(parts);
    _tell.mark();
  }

  void _told() {
    final parts = [..._changed];
    _changed.clear();
    changed(parts);
  }

  void _put(MovingTitle t, MoveState state, {bool on = false}) {
    if (t.state != state) {
      if (t.state != MoveState.waiting) _groups[t.state]!.remove(t.key);
      if (state != MoveState.waiting) _groups[state]!.add(t.key);
      t.state = state;
    }
    _tick(t, on);
    _mark([t.key, groupsPart, workPart]);
  }

  void _tick(MovingTitle t, bool on) {
    if (t.on == on) return;
    t.on = on;
    _chosen += on ? 1 : -1;
  }

  // ---------------------------------------------------------------- looking

  /// Looks for the titles not looked for yet. Done when it's over, paused or stopped.
  Future<void> search() async {
    if (_searching != null || _stop.stopped || _queue.isEmpty && _deeper.isEmpty) return;
    final stop = _searching = _stop.child();
    _trouble = null;
    _failures = 0;
    _restart(looked);
    _missed.clear();
    _pace.clear();
    _missedPages.clear();
    _mark([workPart]);
    try {
      while (!stop.stopped && (_queue.isNotEmpty || _deeper.isNotEmpty)) {
        if (_queue.isNotEmpty) {
          _restart(looked);
          await Future.wait([for (var i = 0; i < atOnce; i++) _look(stop)]);
          if (stop.stopped) break;
          _goDeeper();
        }
        _restart(deeper?.done ?? 0);
        await Future.wait([for (var i = 0; i < atOnce; i++) _lookDeeper(stop)]);
      }
    } finally {
      _searching = null;
      _mark([workPart]);
      _notice();
    }
  }

  void _restart(int done) {
    _before = done;
    _took
      ..reset()
      ..start();
  }

  /// Queues every title that has its first answer; without page sizes only those nothing was found
  /// for while some source failed, as the rest have nothing more to find.
  void _goDeeper() {
    final all = settings.b('versions.quality');
    if (_deeper.isEmpty) _deeperOf = 0;
    final waiting = {..._deeper};
    for (final s in const [MoveState.best, MoveState.missing, MoveState.check, MoveState.ready]) {
      for (final k in _groups[s]!) {
        final t = _titles[k]!;
        if (t._settled || t._deep || waiting.contains(k) || !all && !t._unsure) continue;
        _deeper.add(k);
        _deeperOf++;
      }
    }
    _mark([workPart]);
  }

  /// Titles added meanwhile get their first answer before the rest of these.
  Future<void> _lookDeeper(Stop stop) async {
    while (_deeper.isNotEmpty && _queue.isEmpty && !stop.stopped) {
      final t = _titles[_deeper.removeFirst()];
      if (t == null || t._settled || t._gone || t.state == MoveState.moved) continue;
      _goingDeeper.add(t.key);
      _notice();
      try {
        await _find(t, stop, deep: true);
        t._deep = true;
        _failures = 0;
        _goSoon();
      } on Stopped {
        _deeper.addFirst(t.key);
      } catch (e) {
        if (stop.stopped) {
          _deeper.addFirst(t.key);
        } else if (++_failures >= failuresInARow) {
          _trouble = '$e';
          _deeper.addFirst(t.key);
          stop.stop(StopReason.paused);
        }
      } finally {
        _goingDeeper.remove(t.key);
        _mark([workPart]);
      }
    }
  }

  /// Stops looking; [search] goes on from there.
  void pause() => _searching?.stop(StopReason.paused);

  Future<void> _look(Stop stop) async {
    while (_queue.isNotEmpty && !stop.stopped) {
      final t = _titles[_queue.removeFirst()]!;
      _going.add(t.key);
      _notice();
      try {
        await _find(t, stop);
        _failures = 0;
        _goSoon();
      } on Stopped {
        _queue.addFirst(t.key);
      } catch (e) {
        if (stop.stopped) {
          _queue.addFirst(t.key);
        } else {
          _put(t, MoveState.failed);
          if (++_failures >= failuresInARow) {
            _trouble = '$e';
            // They failed for the connection's sake, not their own.
            for (final k in [..._groups[MoveState.failed]!]) {
              _put(_titles[k]!, MoveState.waiting);
              _queue.addFirst(k);
            }
            stop.stop(StopReason.paused);
          }
        }
      } finally {
        _going.remove(t.key);
      }
    }
  }

  /// [job], which asks [s], in its turn: [perSource] of them at once, and twice [Copies.atOnce] in
  /// all. [missed] counts the source's failures in a row; past [failuresInARow] it isn't asked.
  Future<T> _ask<T>(Source s, Map<String, int> missed, Stop stop, Future<T> Function() job) {
    final turns = _turns[s.id] ??= Pool(perSource);
    return turns.run(() => _pool.run(() async {
          if ((missed[s.id] ?? 0) >= failuresInARow) throw SourceException(tr("{site} isn't answering", {'site': s.name}));
          final took = Stopwatch()..start(), before = s.heldBack, sharing = turns.running;
          void timed({bool ended = true}) {
            if (identical(missed, _missedPages)) return;
            // Titles held back together each waited for the others' requests too.
            _timed(s.id, took.elapsed - (s.heldBack - before) * (1 - 1 / sharing), ended: ended);
          }

          try {
            final r = await job();
            missed[s.id] = 0;
            timed();
            return r;
          } on Stopped {
            timed(ended: false);
            rethrow;
          } catch (_) {
            timed(ended: false);
            if (!stop.stopped) missed[s.id] = (missed[s.id] ?? 0) + 1;
            rethrow;
          } finally {
            if (s.heldBack > before) turns.setLimit(1);
          }
        }, stop: stop), stop: stop);
  }

  /// The sources [t] can be on: not its own, and in [language] when they say theirs.
  List<Source> _sourcesFor(MovingTitle t, String language) => [
        for (final s in copies.searched)
          if (s.id != t.gallery.source && (_missed[s.id] ?? 0) < failuresInARow && (language.isEmpty || s.languages.isEmpty || s.languages.any((l) => baseLanguage(l) == language))) s,
      ];

  /// [_sourcesFor], the likeliest to have the best copy first: as the titles so far went, and at
  /// first those the user uses.
  List<Source> _likeliest(MovingTitle t, String language) {
    final s = settings, prefer = sourceList(s.s('versions.prefer')), avoid = sourceList(s.s('versions.avoid'));
    final used = {...s.pinnedSources, ...s.sourceUse.keys};
    double score(Source x) {
      bool isIn(Set<String> l) => l.contains(x.id.toLowerCase()) || l.contains(x.name.toLowerCase());
      if (isIn(avoid)) return -1;
      if (isIn(prefer)) return 10;
      if (_isSluggish(x.id)) return 0;
      return (_records[x.id] ?? _Record()).score(used.contains(x.id) || (_held[x.id] ?? 0) > 0);
    }

    final all = [for (final (i, x) in _sourcesFor(t, language).indexed) (x, score(x), i)]
      ..sort((a, b) => a.$2 == b.$2 ? a.$3 - b.$3 : b.$2.compareTo(a.$2));
    return [for (final (x, _, _) in all) x];
  }

  /// Whether [s] may have a title the likelier ones don't: it wasn't tried enough to say no.
  bool _promising(Source s) => (_missed[s.id] ?? 0) == 0 && (_records[s.id] ?? _Record()).score(false) > .3;

  /// How many of the titles each source holds.
  final _held = <String, int>{};

  Future<Gallery> _kept(Gallery g, Stop stop) async =>
      g.isSeries ? (Gallery.fromJson(g.toJson())..chapters = await stop.step(shelf.chaptersOf(g.seriesKey))) : g;

  /// Whether [s], which hasn't answered for a title, is worth asking for larger pages: it answers
  /// in time, and has some of what it's asked for.
  /// Every one that failed is, for a title nothing was found for.
  bool _worthAsking(MovingTitle t, Source s) => t._unsure || !_isSluggish(s.id) && switch (_records[s.id]) { final r? => r.asked < 8 || r.had * 20 >= r.asked, null => true };

  /// [deep]: on the sources that haven't answered for it yet, against the copy found before; what
  /// was found stays unless one of them is better.
  Future<void> _find(MovingTitle t, Stop stop, {bool deep = false}) async {
    final from = t.gallery;
    if (!shelf.contains(from)) return _drop([t]);
    final kept = await _kept(from, stop), language = copies.languageOf(kept);
    t._language = language;
    if (t.home?.source != null && (!deep || t._homeSilent) && await _findHome(t, kept, stop)) return;
    final sources = [for (final s in _likeliest(t, language)) if (!deep || !t._answered.contains(s.id) && _worthAsking(t, s)) s];
    if (deep && sources.isEmpty) return;
    final before = deep ? t.to : null;
    final loader = CopyLoader(copies, keep: false, within: patience);
    NameSearch? search;
    try {
      final src = copies.sources[from.source];
      Gallery? own;
      if (src != null && !t.leave) {
        try {
          own = await _ask(src, _missedPages, stop, () async => await stop.step(loader.fetch(from, fresh: true)) ?? (throw SourceException(tr("Its page didn't load"))));
        } on SourceException {
          own = null;
        }
      }
      // It opened before: a passing failure says nothing about its copy.
      if (deep && own == null && src != null && !t.leave && !t.doubts.contains(MoveDoubt.silent)) return;
      final title = own ?? kept;
      final answered = <String>{};
      Object? error;
      final names = search = NameSearch.title(copies, loader, title, deep: 0, most: 1, within: patience, stop: stop, changed: () {}, run: (s, job, inner) async {
        try {
          final r = await _ask(s, _missed, inner, job);
          answered.add(s.id);
          return r;
        } on Stopped {
          rethrow;
        } catch (e) {
          error = e;
          rethrow;
        }
      });
      List<List<Gallery>> matching() => [
            for (final l in names.results.values)
              [for (final g in l) if (loader.fetched[g.key] ?? g case final d when d.isSeries == title.isSeries && copies.shown(d) && names.names!.matches(d)) d],
          ];
      var found = const <List<Gallery>>[];
      var agreed = false;
      // The title's copies among them, best first by what their series pages say.
      Future<List<Gallery>> copiesFound() async {
        found = matching();
        final all = [title, for (final l in found) ...l];
        final facts = [for (final g in all) CopyFacts(g)];
        var at = 1;
        final group = groupFacts([
          [facts.first],
          for (final l in found) facts.sublist(at, at += l.length),
        ], settings.versionsApart).where((g) => g.contains(0)).firstOrNull;
        final ranked = await loader.rank([
          for (final i in group ?? const <int>[])
            if (i != 0) all[i],
        ], language: language, stop: stop, pages: false);
        final mine = [for (final c in ranked) if (language.isEmpty || (loader.languagesOf(c.$1)?.contains(language) ?? true)) c];
        // Sources that agree on how many chapters there are have them all.
        final most = mine.isEmpty ? 0 : mine.first.$2.chapters;
        agreed = settings.s('versions.rank') == 'complete' && most > 0 && {for (final (g, s) in mine) if (s.chapters == most && s.missing == 0) g.source}.length >= agreeing;
        return [for (final (g, _) in mine) g];
      }

      var others = const <Gallery>[];
      if (deep) {
        names.askAll(sources);
        await stop.step(names.done);
        others = await copiesFound();
      }
      for (var i = 0, dry = 0; !deep && i < sources.length && !agreed && (others.isEmpty ? dry < waves || _promising(sources[i]) : dry < 1); i += wave) {
        final first = others.firstOrNull?.key;
        names.askAll(sources.skip(i).take(wave));
        // Whoever answers later still counts if the title isn't decided by then.
        for (var over = false; !over;) {
          over = await stop.within(names.done.then((_) => true), grace, onTimeout: () => false);
          others = await copiesFound();
          if (others.isNotEmpty) break;
        }
        dry = others.isEmpty || others.first.key == first ? dry + 1 : 0;
      }
      if (answered.isEmpty && error != null) throw error!;
      if (others.isEmpty && !deep) {
        // Under its other names, and then the first results' own pages: a title listed under
        // another name says the one searched only there.
        names.most = null;
        names.askAll(const []);
        await stop.step(names.done);
        others = await copiesFound();
        if (others.isEmpty) {
          await stop.step(Future.wait([
            for (final l in names.results.values)
              for (final g in l.where((g) => g.isSeries == title.isSeries && copies.shown(g)).take(2)) _pool.run(() => loader.fetch(g), stop: stop),
          ]));
          others = await copiesFound();
        }
      }
      t._answered.addAll(answered);
      for (final id in answered) {
        (_records[id] ??= _Record())
          ..asked += 1
          ..had += others.any((g) => g.source == id) ? 1 : 0
          ..best += others.firstOrNull?.source == id ? 1 : 0;
      }
      if (others.isEmpty) {
        t._unsure = error != null;
        if (deep) {
          t.alone = own != null && !t._unsure;
          return _mark([t.key]);
        }
        final hits = [for (final l in found) ...l];
        if (hits.isNotEmpty && hits.every((g) => loader.fetched[g.key] == null)) throw SourceException(tr("Its page didn't load"));
        if (t._homeSilent) return _put(t, MoveState.failed);
        return _stays(t, own, alone: !t._unsure);
      }

      final held = versionStats(kept, settings.chapterFilterFor(from.seriesKey).copyWith(languages: const {}), languages: {if (language.isNotEmpty) language});
      final (:best, :mine) = await loader.moveTo([?before, ...others], own: own, held: held, language: language, stop: stop);
      if (deep && (best == null || best.$1.key == before?.key || t._settled || t._gone || t.state == MoveState.moved || !shelf.contains(from))) return;
      if (best == null) return _stays(t, own);

      final ours = CopyFacts(title), theirs = CopyFacts(best.$1);
      final match = _Match(theirs, ours);
      await _weigh(t, best, mine ?? held, stop, {
        if (own == null && src != null && !t.leave) MoveDoubt.silent,
        if (best.$2.broken) MoveDoubt.broken,
        if (match.names == 2 && match.authors != true) MoveDoubt.names,
        // Sites credit pen names or real ones: ending on the same chapter of many says it's one title.
        if (match.authors == false && !(ours.reaches(theirs) && ours.tells(theirs))) MoveDoubt.authors,
        if (found.expand((l) => l).any((g) => g.source == best.$1.source && g.key != best.$1.key && _Match(CopyFacts(g), ours).rank <= match.rank)) MoveDoubt.several,
      });
    } finally {
      search?.stop();
      loader.dispose();
    }
  }

  /// Looks for [t] on the site it was read on: at its address there, else by name. Whether it has it.
  Future<bool> _findHome(MovingTitle t, Gallery kept, Stop stop) async {
    final src = copies.sources[t.home!.source];
    if (src == null) return false;
    t._homeSilent = false;
    final loader = CopyLoader(copies, keep: false, within: patience), ours = CopyFacts(kept);
    NameSearch? search;
    Future<Gallery?> open(Gallery g) async {
      try {
        final d = await _ask(src, _missedPages, stop, () async => await stop.step(loader.fetch(g)) ?? (throw SourceException(tr("Its page didn't load"))));
        return d.chapters.isEmpty ? null : d;
      } on SourceException {
        t._homeSilent = true;
        return null;
      }
    }

    try {
      var doubts = const <MoveDoubt>{};
      Gallery? page;
      if (t.home!.page case final at?) {
        page = await open(at);
        if (page != null && !CopyFacts(page).names.keys.any(ours.names.containsKey)) page = null;
      }
      if (page == null) {
        final names = search = NameSearch.title(copies, loader, kept, deep: 0, most: 2, within: patience, stop: stop, changed: () {}, run: (s, job, inner) async {
          try {
            final r = await _ask(s, _missed, inner, job);
            // It answers, so an address it didn't open is an old one.
            t._homeSilent = false;
            return r;
          } on Stopped {
            rethrow;
          } catch (_) {
            t._homeSilent = true;
            rethrow;
          }
        });
        names.askAll([src]);
        await stop.step(names.done);
        final same = [
          for (final g in names.results[src.id] ?? const <Gallery>[])
            if (loader.fetched[g.key] ?? g case final d when d.isSeries == kept.isSeries && copies.shown(d) && names.names!.matches(d)) (d, _Match(CopyFacts(d), ours).rank),
        ]..sort((a, b) => a.$2 - b.$2);
        if (same.isEmpty) return false;
        page = same.first.$1.chapters.isEmpty ? await open(same.first.$1) : same.first.$1;
        if (page == null) return false;
        final theirs = CopyFacts(page), match = _Match(theirs, ours);
        doubts = {
          if (match.names == 2 && match.authors != true) MoveDoubt.names,
          if (match.authors == false && !(ours.reaches(theirs) && ours.tells(theirs))) MoveDoubt.authors,
          if (same.length > 1 && same[1].$2 <= same.first.$2) MoveDoubt.several,
        };
      }
      t._homeSilent = false;
      final filter = settings.chapterFilterFor(t.key);
      VersionStats stats(Gallery g) => versionStats(g, filter, languages: copies.myLanguages());
      await _weigh(t, (page, stats(page)), stats(kept), stop, doubts);
      return true;
    } finally {
      search?.stop();
      loader.dispose();
    }
  }

  /// [own] null: its source is gone, or is to be left.
  void _stays(MovingTitle t, Gallery? own, {bool alone = false}) {
    t.alone = alone;
    _put(t, own == null ? MoveState.missing : MoveState.best);
  }

  /// [best] is [t]'s copy to go to. [doubts] null: the user picked it.
  Future<void> _weigh(MovingTitle t, (Gallery, VersionStats) best, VersionStats mine, Stop stop, Set<MoveDoubt>? doubts) async {
    final from = t.gallery;
    final (page, stats) = best;
    final was = t.state;
    final reading = history.anyIn(from.seriesKey)
        ? await stop.step(history.wouldCopy((from: from, to: page, filter: filterAlong(settings, from, page, t._language))))
        : null;
    // Moved, or settled by the user, while that was read.
    if (t._gone || t.state != was || doubts != null && t._settled) return;
    t
      ..to = page
      ..stats = stats
      ..mine = mine
      ..lost = reading?.unmatched ?? 0;
    t.doubts = {
      ...?doubts,
      // Its own site's list is what there is to read there.
      if (page.source != t.home?.source && (page.isSeries ? stats.chapters < mine.chapters : stats.pages < mine.pages)) MoveDoubt.fewer,
      if (t.lost > 0) MoveDoubt.unread,
    };
    final sure = doubts == null || t._sure;
    _put(t, sure ? MoveState.ready : MoveState.check, on: sure);
  }

  /// What the sources in the title [key]'s language answer to [text], without what the user's
  /// filters hide; [found] is told as they answer. Throws when none does.
  Future<void> results(String key, String text, void Function(List<Gallery>) found, {required Stop stop}) async {
    final t = _titles[key]!;
    final asked = _sourcesFor(t, copies.languageOf(await _kept(t.gallery, stop)));
    Object? error;
    var answered = false;
    final got = <Gallery>[];
    await stop.step(Future.wait([
      for (final s in asked)
        _pool.run(() => stop.within(s.search(SearchQuery(text: text), stop: stop), copies.sourceWithin, onTimeout: () => throw TimeoutException(null, copies.sourceWithin)), stop: stop).then((r) {
          if (stop.stopped) return;
          answered = true;
          got.addAll([for (final g in r.items) if (g.isSeries == t.gallery.isSeries && copies.shown(g)) g]);
          found([...got]);
        }, onError: (Object e) {
          error = e;
        }),
    ]));
    if (!answered && error != null) throw error!;
  }

  /// The user says [copy] is the title [key].
  Future<void> pick(String key, Gallery copy) async {
    final src = copies.sources[copy.source], t = _titles[key]!;
    if (src == null || t.state == MoveState.moved) return;
    final page = await _stop.step(copies.series.get(src, copy, stop: _stop, within: Copies.keepFor, keep: false));
    final own = await _kept(t.gallery, _stop);
    t._language = copies.languageOf(own);
    final filter = settings.chapterFilterFor(key);
    await _auto;
    if (t.state == MoveState.moved || _moving != null || !identical(_titles[key], t)) return;
    _queue.remove(key);
    t._settled = true;
    VersionStats stats(Gallery g) => versionStats(g, filter, languages: copies.myLanguages());
    await _weigh(t, (page, stats(page)), stats(own), _stop, null);
  }

  /// Looks again for the titles no source answered for.
  Future<void> retry() {
    for (final k in [..._groups[MoveState.failed]!]) {
      _put(_titles[k]!, MoveState.waiting);
      _queue.add(k);
    }
    return search();
  }

  // ---------------------------------------------------------------- moving

  void toggle(String key) {
    final t = _titles[key]!;
    if (t.state != MoveState.ready && t.state != MoveState.check || _moving != null) return;
    t._settled = true;
    _tick(t, !t.on);
    _mark([key, groupsPart]);
  }

  void tickAll(MoveState state, bool on) {
    if (state != MoveState.ready && state != MoveState.check || _moving != null) return;
    for (final k in _groups[state]!) {
      _tick(_titles[k]!, on);
    }
    _mark([..._groups[state]!, groupsPart]);
  }

  /// Moves the ticked titles, [chunk] at a time. Stopped, or failing, it keeps those already
  /// moved. How many it moved.
  Future<int> move() async {
    await _auto;
    return _move([
      for (final s in const [MoveState.ready, MoveState.check])
        for (final k in _groups[s]!)
          if (_titles[k]!.on) k,
    ]);
  }

  Future<void>? _auto;
  void _goSoon() => unawaited(_auto ??= _go().whenComplete(() => _auto = null));

  /// Moves the titles that go by themselves and are certain, until there's none.
  Future<void> _go() async {
    while (true) {
      final keys = [for (final k in _groups[MoveState.ready]!) if (_titles[k] case final t? when t._goes && t.on) k];
      if (keys.isEmpty || await _move(keys) == 0) return;
    }
  }

  /// Stops looking and moving; done once nothing is being moved any more.
  Future<void> halt() async {
    pause();
    stopMoving();
    await _auto;
    await _moved?.future;
  }

  Completer<void>? _moved;

  Future<int> _move(List<String> keys) async {
    if (_moving != null || _stop.stopped) return 0;
    final stop = _moving = _stop.child(), over = _moved = Completer<void>();
    _trouble = null;
    _mark([workPart]);
    var moved = 0;
    try {
      for (var i = 0; i < keys.length && !stop.stopped; i += chunk) {
        final now = [for (final k in keys.skip(i).take(chunk)) _titles[k]!];
        // Taken out of the library, or moved by hand, since they were looked for.
        _drop([for (final t in now) if (!shelf.contains(t.gallery)) t]);
        final here = [for (final t in now) if (shelf[t.key] case final e?) (t, (from: e.gallery, to: t.to!, filesKept: filesKept(t.key), language: t._language))];
        if (here.isEmpty) continue;
        final m = await Telemetry.span('library.move', () => migrate([for (final (_, m) in here) m], history: history, shelf: shelf, settings: settings), {'titles': here.length});
        _done.add(m);
        await onMoved?.call(m);
        moved += here.length;
        _putAll([for (final (t, _) in here) t], MoveState.moved);
        // A frame between two chunks.
        await Future<void>.delayed(Duration.zero);
      }
    } on StateError catch (e) {
      _trouble = e.message;
    } finally {
      _moving = null;
      over.complete();
      _mark([workPart]);
    }
    return moved;
  }

  // One pass over the groups, however many titles leave them.
  void _putAll(List<MovingTitle> l, MoveState state) {
    final keys = {for (final t in l) t.key};
    for (final g in _groups.values) {
      g.removeWhere(keys.contains);
    }
    for (final t in l) {
      _groups[state]!.add(t.key);
      t.state = state;
      _tick(t, false);
    }
    _mark([...keys, groupsPart, workPart]);
  }

  /// No longer in the library: nothing to move.
  void _drop(List<MovingTitle> l) {
    if (l.isEmpty) return;
    final keys = {for (final t in l) t.key};
    for (final g in _groups.values) {
      g.removeWhere(keys.contains);
    }
    for (final t in l) {
      t._gone = true;
      _tick(t, false);
    }
    _mark([groupsPart, workPart]);
  }

  void stopMoving() => _moving?.stop(StopReason.paused);

  /// Puts every title moved so far back where it was.
  Future<void> undo() async {
    await _auto;
    if (_moving != null || _done.isEmpty) return;
    _moving = _stop.child();
    _trouble = null;
    _mark([workPart]);
    try {
      while (_done.isNotEmpty) {
        await _done.last.undo();
        _done.removeLast();
        await Future<void>.delayed(Duration.zero);
      }
      final back = [for (final k in _groups[MoveState.moved]!) _titles[k]!.._putBack = true];
      final sure = [for (final t in back) if (t._sure) t];
      _putAll(sure, MoveState.ready);
      _putAll([for (final t in back) if (!t._sure) t], MoveState.check);
      for (final t in sure) {
        _tick(t, true);
      }
    } on StateError catch (e) {
      _trouble = e.message;
    } finally {
      _moving = null;
      _mark([groupsPart, workPart]);
    }
  }

  // ---------------------------------------------------------------- the rest

  String? _notice_;

  /// Keeps Hon running with the screen off while it looks.
  void _notice() {
    if (otherWork.value != null && otherWork.value != _notice_) return;
    otherWork.value = _notice_ = _searching == null ? null : switch (deeper) {
      (:final done, :final of) => tr('Looking for larger pages: {done} of {n}', {'done': done, 'n': of}),
      null => tr('Comparing sources: {done} of {n}', {'done': total - _queue.length - _going.length, 'n': total}),
    };
  }

  /// Nothing more is looked for or moved, and nothing is told.
  @override
  void dispose() {
    _stop.stop();
    _tell.close();
    if (_notice_ != null && otherWork.value == _notice_) otherWork.value = null;
    super.dispose();
  }
}

/// How a source did with the titles it was asked for.
class _Record {
  int asked = 0, had = 0, best = 0;

  /// The higher, the sooner it's asked. One not asked yet stands between those that have most
  /// titles and those that have few, so each gets its try.
  double score(bool used) => (had + 2 * best + (used ? 2 : 1)) / (asked + 2);
}

/// How surely a copy is the title.
class _Match {
  _Match(CopyFacts copy, CopyFacts title)
      : names = copy.main == title.main ? 0 : title.names.containsKey(copy.main) || copy.names.containsKey(title.main) ? 1 : 2,
        authors = copy.authors.isEmpty || title.authors.isEmpty ? null : copy.authors.any(title.authors.contains);

  /// 0: one main title; 1: one's main title is another name of the other's; 2: only other names.
  final int names;

  /// Whether they share an author; null when one doesn't say.
  final bool? authors;

  /// Lower is closer.
  int get rank => (authors == false ? 10 : 0) + names * 2 + (authors == true ? 0 : 1);
}
