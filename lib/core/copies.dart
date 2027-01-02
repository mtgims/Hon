import 'dart:async';
import 'dart:collection';

import 'package:extension_engine/extension_engine.dart' show Awake;
import 'package:flutter/foundation.dart';

import '../sources/source.dart';
import 'blacklist.dart';
import 'chapter_filter.dart';
import 'models.dart';
import 'names.dart';
import 'net.dart';
import 'page_check.dart';
import 'query.dart';
import 'series.dart';
import 'settings.dart';
import 'versions.dart';
import 'work.dart';

/// Copies of a title on other sources: their series pages, sample pages and stats, for Best
/// versions, Compare sources and Migrate library.
class Copies {
  Copies(this.sources, this.settings, this.series, this.net);
  final Map<String, Source> sources;
  final Settings settings;
  final SeriesPages series;
  final Net net;

  /// Series pages and sample pages loaded in the last few minutes: searching again, or
  /// comparing a title just seen in a search, needs no new requests.
  static const keepFor = Duration(minutes: 10);

  /// How long one source may hold up what waits for many: its search, its searches by name in
  /// all, a series page. A call may go on far longer (a site's Retry-After, a browser check).
  static const patience = Duration(seconds: 60);
  Duration sourceWithin = patience;

  /// How many sources are asked at once.
  static const sourcesAtOnce = 12;
  int atOnce = sourcesAtOnce;

  /// The sources whose last search on every source failed or took over [sourceWithin].
  final failing = <String>{};

  /// [l] with the [failing] ones at the end: they'd hold up the others while they fail again.
  List<T> failingLast<T>(Iterable<T> l, String Function(T) id) =>
      [...l.where((x) => !failing.contains(id(x))), ...l.where((x) => failing.contains(id(x)))];

  /// How many of a source's first results are opened as series pages.
  int depth = 2;

  /// How many titles Best versions compares.
  int compared = 3;

  /// The most searches by name one source gets for a title.
  int names = 3;
  final _recentChecks = Shared<String, PageCheck>(keep: keepFor);

  /// Browse's My languages as base codes; with [chapters], Chapter languages first when set.
  Set<String> myLanguages({bool chapters = false}) {
    final own = chapters ? parseLanguages(settings.s('chapters.languages')) : const <String>{};
    return {for (final l in own.isNotEmpty ? own : settings.browseLanguages) baseLanguage(l)};
  }

  /// The sources a title is looked for on.
  Iterable<Source> get searched => sources.values.where((s) => !settings.skipsSource(s.id));

  bool shown(Gallery g) => settings.verdict(g, 'browse').action != BlAction.hide;

  /// The language [g], with its chapters, is read in (a base code): what most of the chapters the
  /// user sees are in, or its source's only one. Empty when neither says.
  String languageOf(Gallery g) {
    final l = versionStats(g, settings.chapterFilterFor(g.seriesKey), languages: myLanguages(chapters: true)).language;
    return baseLanguage(l.isNotEmpty ? l : langOf(sources[g.source]));
  }

  /// The language of [s]'s titles, when it has only one.
  static String langOf(Source? s) => s != null && s.languages.length == 1 ? s.languages.single : '';

  /// [s] searched by [known]'s names, after those whose keys are in [asked] (which it adds to),
  /// until a result is the title or [NameList.next] has none left for it; [have] are results it
  /// already gave. A match's names join [known]. Returns [have] and what the searches added, the
  /// first few as series pages. Those the user's filters hide are in it, for when a filter goes,
  /// but count for nothing here. [deep]: only results already known to be the title are opened,
  /// or that many of the first when none is, for a search that needs no more than the title.
  /// [most]: names one source is asked, instead of [names].
  /// Throws when a search fails: another name won't answer either.
  Future<List<Gallery>> askByNames(Source s, NameList known, Set<String> asked, CopyLoader loader,
      {List<Gallery> have = const [], Stop? stop, int? deep, int? most}) async {
    var got = have;
    final facts = HashMap<Gallery, CopyFacts>.identity();
    bool matches(Gallery g) => shown(g) && known.matchesFacts(facts[g] ??= CopyFacts(g));
    while (!got.any(matches)) {
      final name = known.next(s.languages, asked, most: most ?? names);
      if (name == null) break;
      asked.add(titleKey(name));
      final r = await s.search(SearchQuery(text: name), stop: stop);
      stop?.check();
      final hits = deep == null ? const <Gallery>[] : [for (final x in r.items) if (matches(x)) x];
      final open = {for (final x in hits.isNotEmpty ? hits.take(depth) : r.items.where(shown).take(deep ?? depth)) x.key};
      final more = await Future.wait([for (final x in r.items) open.contains(x.key) ? loader.fetch(x).then((d) => d ?? x) : Future.value(x)]);
      stop?.check();
      final have = {for (final x in got) x.key};
      got = [...got, for (final x in more) if (have.add(x.key)) x];
    }
    for (final x in got) {
      if (matches(x)) known.learn(x, lang: langOf(s));
    }
    return got;
  }

  /// How wide [g]'s pages are: one page says, or with [all] three, a series' from the chapters of
  /// [sampleChapters] in the user's languages. Only the start of each file is downloaded, which
  /// holds its size.
  Future<PageProbe> probePages(Source src, Gallery g, {bool all = false}) async {
    Future<PageProbe> run() async {
      final check = await _recentChecks.get(g.key, () async => _check(src, g));
      return all ? check.all() : check.first();
    }

    try {
      return await Awake.within(run(), const Duration(seconds: 45), onTimeout: () => (px: 0, broken: false, slow: true));
    } catch (_) {
      return (px: 0, broken: true, slow: false);
    }
  }

  PageCheck _check(Source src, Gallery g) {
    final chapters = g.isSeries ? sampleChapters(g, settings.chapterFilterFor(g.key)) : null;
    final opened = <int, Future<Gallery>>{};
    final from = chapters?.length ?? 1;
    return PageCheck(from == 0 ? 0 : 3, (i, attempt) async {
      final target = chapters == null ? g : await (opened[i % from] ??= src.chapter(g, chapters[i % from].id));
      final pages = samplePages(target.pages);
      if (i ~/ from >= pages.length) throw NetException('No page to sample');
      final u = await src.pageUrl(target, pages[i ~/ from], attempt: attempt);
      final r = await net.getStart(u, _pageStart, source: src.id);
      if (r.noImage case final e?) throw e;
      return src.pageSize(u, r.bytes);
    });
  }

  /// Enough for the size and what most files put before it.
  static const _pageStart = 32 << 10;
}

/// What [CopyLoader.compare] gives: best first, those that couldn't be compared, those loading,
/// and whether the best ones' pages are being looked at closer.
typedef Compared = ({List<(Gallery, VersionStats)> ranked, List<Gallery> failed, List<Gallery> waiting, bool measuring});

/// A copy and what [CopyLoader.copy] says of it, null while it isn't in.
typedef _Held = (Gallery, (Gallery, VersionStats?)?);

/// Fetches copies' series pages and, when page quality is compared, a sample page; once each.
/// With [turns], they load when it's their turn, and only pages that could decide which copy is
/// the best are looked at.
class CopyLoader extends ChangeNotifier {
  CopyLoader(this.copies, {this.keep = true, Duration? within, this.turns}) : _within = within ?? copies.sourceWithin {
    copies.settings.addListener(_forget);
  }

  void _forget() => _stats.clear();
  final Copies copies;

  final Turns? turns;

  /// [SeriesPages.get]'s.
  final bool keep;
  final Duration _within;

  /// Each copy's series page, or null when it couldn't be fetched.
  final fetched = <String, Gallery?>{};
  final probed = <String, PageProbe>{};
  final _fetches = Shared<String, Gallery?>(), _probes = Shared<String, void>();

  /// The copies all of whose sample pages are asked for, and those of them not in yet.
  final _measured = <String>{}, _measuring = <String>{};
  final _stop = Stop();
  bool get quality => copies.settings.b('versions.quality');

  /// [g]'s series page, once. [fresh]: again even when [g] has chapters (a library copy's may be
  /// old). Null when it couldn't be fetched, or not within [Copies.sourceWithin]: it still counts
  /// once it comes. [level]: how soon, of [turns]; asked again at a lower one, it moves up.
  Future<Gallery?> fetch(Gallery g, {bool fresh = false, int level = 0}) {
    turns?.raise(g.key, level);
    return _fetches.get(g.key, () async {
      final t = turns;
      if (t == null || !g.isSeries || !fresh && g.chapters.isNotEmpty) return _fetch(g, fresh);
      try {
        return await t.run(g.key, level, () => _fetch(g, fresh), stop: _stop, letGo: copies.sources[g.source]?.onCheck);
      } on Stopped {
        return null;
      }
    });
  }

  Future<Gallery?> _fetch(Gallery g, bool fresh) async {
    final src = copies.sources[g.source];
    Gallery? d = src == null ? null : g;
    if (src != null && g.isSeries && (fresh || g.chapters.isEmpty)) {
      var late = false;
      // Nobody else waits for a page that isn't kept.
      final loading = keep ? null : _stop.child();
      final page = copies.series.get(src, g, within: fresh ? null : Copies.keepFor, keep: keep, stop: loading).then<Gallery?>((d) {
        if (late && !_stop.stopped) {
          _pageIn(g, d);
        }
        return d;
      }, onError: (Object _) => null);
      try {
        d = await _stop.within(page, _within, held: () => src.heldBack, onTimeout: () {
          late = true;
          loading?.stop();
          return null;
        });
      } on Stopped {
        return null;
      }
    }
    _pageIn(g, d);
    return d;
  }

  void _pageIn(Gallery g, Gallery? d) {
    fetched[g.key] = d;
    pagesIn.update(g.source, (n) => n + 1, ifAbsent: () => 1);
    _changed();
  }

  /// How many series pages came in from each source, by its id.
  final pagesIn = <String, int>{};

  /// Whether [g]'s series page is in, or failed.
  bool has(Gallery g) => fetched.containsKey(g.key);

  Future<void> _probe(Gallery d) => _probes.get(d.key, () async {
        final src = copies.sources[d.source];
        probed[d.key] = src == null ? (px: 0, broken: false, slow: false) : await _pagesOf(src, d);
        _changed();
      });

  Future<PageProbe> _pagesOf(Source src, Gallery d, {bool all = false}) async {
    final t = turns;
    if (t == null) return copies.probePages(src, d, all: all);
    try {
      return await t.run('pages ${d.key}', 0, () => copies.probePages(src, d, all: all), stop: _stop, letGo: src.onCheck);
    } on Stopped {
      return (px: 0, broken: false, slow: false);
    }
  }

  /// Looks at the pages of the best of [ranked] and of those only their pages tell from it: one
  /// each, then closer. Whether any is still on its way.
  bool _decide(VersionRanking by, List<(Gallery, VersionStats)> ranked) {
    if (ranked.isEmpty) return false;
    final tied = by.tied(ranked);
    final unseen = [for (final g in {ranked.first.$1, ...tied}) if (!probed.containsKey(g.key)) g];
    unseen.forEach(_probe);
    return unseen.isNotEmpty || _measure(tied);
  }

  /// Copies only their pages' width tells apart ([VersionRanking.tied]), all of whose sample pages
  /// are asked for: one page can be an odd one. Told together once they're in, so the best copy
  /// changes at most once. Whether any still is on its way.
  bool _measure(List<Gallery> tied) {
    final fresh = [for (final g in tied) if (_measured.add(g.key)) g];
    if (fresh.isNotEmpty) {
      _measuring.addAll([for (final g in fresh) g.key]);
      unawaited(_measureAll(fresh));
    }
    return tied.any((g) => _measuring.contains(g.key));
  }

  Future<void> _measureAll(List<Gallery> fresh) async {
    final found = await Future.wait([
      for (final g in fresh)
        if (copies.sources[g.source] case final src?) _pagesOf(src, g, all: true).then((p) => (g.key, p)),
    ]);
    for (final (k, p) in found) {
      // Nothing learned (a timeout): what the first page said stands.
      if (p.px > 0) probed[k] = p;
    }
    _measuring.removeAll([for (final g in fresh) g.key]);
    _changed();
  }

  /// The copies [load] asked for, with [turns].
  final _wanted = <String>{};

  /// Everything [compare] needs for [gr]. Once [stop] is stopped, nothing more starts, and it
  /// throws [Stopped] when what's running is in. With [turns], only what no earlier [load] asked
  /// for: a search asks again at every update.
  Future<void> load(VersionGroup gr, {String? fresh, Stop? stop}) async {
    stop?.check();
    await Future.wait([
      for (final g in gr.copies)
        if (turns == null || !has(g) && _wanted.add(g.key)) fetch(g, fresh: g.key == fresh).then((d) {
          if (d == null || !quality || turns != null || (stop?.stopped ?? false)) return null;
          return _probe(d);
        }),
    ]);
    stop?.check();
  }

  /// The languages [g]'s chapters are in (base codes), from its series page once it's in; its
  /// source's when the chapters don't say and the source has one; null when unknown.
  Set<String>? languagesOf(Gallery g) {
    final d = fetched[g.key] ?? g;
    final kept = _languages[g.key];
    final own = kept != null && identical(kept.$1, d.chapters) ? kept.$2 : chapterLanguages(d);
    _languages[g.key] = (d.chapters, own);
    if (own.isNotEmpty) return own;
    final s = copies.sources[g.source]?.languages ?? const [];
    return s.length == 1 ? {baseLanguage(s.single)} : null;
  }

  /// The copy and its stats, or null while either is on its way; failed fetches have no stats.
  /// [language]: counting only its chapters (and those that don't say), whatever the chapter
  /// filter's languages; otherwise as the chapter filter or My languages say.
  (Gallery, VersionStats?)? copy(Gallery g, {String language = ''}) {
    if (!fetched.containsKey(g.key)) return null;
    final d = fetched[g.key];
    if (d == null) return (g, null);
    if (quality && turns == null && !probed.containsKey(g.key)) {
      _probe(d); // turned on after it loaded
      return null;
    }
    return (d, _statsOf(d, language));
  }

  VersionStats _statsOf(Gallery d, String language) {
    final probe = quality ? probed[d.key] : null;
    final k = '${d.key}|$language';
    final kept = _stats[k];
    if (kept != null && identical(kept.$1, d) && identical(kept.$2, probe)) return kept.$3;
    final VersionStats st;
    if (kept != null && identical(kept.$1, d)) {
      st = kept.$3.withPages(probe ?? (px: 0, broken: false, slow: false));
    } else {
      final filter = copies.settings.chapterFilterFor(d.key);
      st = language.isEmpty
          ? versionStats(d, filter, probe: probe, languages: copies.myLanguages())
          : versionStats(d, filter.copyWith(languages: const {}), probe: probe, languages: {language});
    }
    _stats[k] = (d, probe, st);
    return st;
  }

  VersionRanking ranking({String language = ''}) {
    final s = copies.settings, sources = copies.sources;
    return VersionRanking(
        by: s.s('versions.rank'),
        prefer: sourceList(s.s('versions.prefer')),
        avoid: sourceList(s.s('versions.avoid')),
        languages: language.isEmpty ? copies.myLanguages(chapters: true) : {language},
        nameOf: (id) => sources[id]?.name ?? id,
        languagesOf: (id) => sources[id]?.languages ?? const []);
  }

  /// [all] ranked as [compare] ranks them, best first, looking only at the pages of the first of
  /// [all] and of copies that could come first: for many titles, where only the best one counts. Copies that couldn't be
  /// fetched are left out.
  /// [pages] off: by their chapters alone, as far as that tells.
  Future<List<(Gallery, VersionStats)>> rank(Iterable<Gallery> all, {String language = '', Stop? stop, bool pages = true}) async {
    Future<T> step<T>(Future<T> f) => stop == null ? f : stop.step(f);
    final got = [for (final d in await step(Future.wait([for (final g in all) fetch(g)]))) ?d];
    final first = got.firstOrNull;
    while (true) {
      final by = ranking(language: language);
      final ranked = by.rank([for (final d in got) (d, _statsOf(d, language))]);
      if (!quality || !pages || ranked.isEmpty) return ranked;
      final tied = by.tied(ranked), best = ranked.first.$1;
      final unseen = [for (final g in {if (tied.isEmpty) best, ...tied, ?first}) if (!probed.containsKey(g.key)) g];
      if (unseen.isNotEmpty) {
        await step(Future.wait([for (final g in unseen) _probe(g)]));
        continue;
      }
      // One page can be an odd one: the best, and the first it would replace, say it with three.
      final closer = [for (final g in tied) if ((g.key == best.key || g.key == first?.key) && _measured.add(g.key)) g];
      if (closer.isEmpty) return ranked;
      await step(_measureAll(closer));
    }
  }

  /// The copy of [others] to leave [own] for ([VersionRanking.moveTo]) and [own]'s stats, looking
  /// only at the pages that could decide it. [own] null: the title has to go.
  Future<({(Gallery, VersionStats)? best, VersionStats? mine})> moveTo(Iterable<Gallery> others, {Gallery? own, required VersionStats held, String language = '', Stop? stop}) async {
    Future<T> step<T>(Future<T> f) => stop == null ? f : stop.step(f);
    while (true) {
      final ranked = [
        for (final c in await rank([?own, ...others], language: language, stop: stop))
          if (c.$1.key == own?.key || language.isEmpty || (languagesOf(c.$1)?.contains(language) ?? true)) c,
      ];
      final mine = own == null ? null : ranked.where((c) => c.$1.key == own.key).firstOrNull;
      final by = ranking(language: language), best = by.moveTo(ranked, mine, held);
      if (quality) {
        final unseen = [for (final g in by.undecided(ranked, mine, held)) if (!probed.containsKey(g.key)) g];
        if (unseen.isNotEmpty) {
          await step(Future.wait([for (final g in unseen) _probe(g)]));
          continue;
        }
        // One page can be an odd one.
        final closer = [for (final g in [?best?.$1, if (best != null) ?mine?.$1]) if (_measured.add(g.key)) g];
        if (closer.isNotEmpty) {
          await step(_measureAll(closer));
          continue;
        }
      }
      return (best: best, mine: mine?.$2);
    }
  }

  /// Each copy's chapter languages while its chapter list stays the same: a series page that
  /// comes in parts gets a new list for each.
  final _languages = <String, (List<Chapter>, Set<String>)>{};

  /// Each copy's stats while its page, probe and the settings stay the same.
  final _stats = <String, (Gallery, PageProbe?, VersionStats)>{};

  /// Best first, one copy per source, the copies that couldn't be compared, and those still
  /// loading. Null until all are in or, with [partial], until two are: a slow source shouldn't
  /// hold up the rest. [language]: the copies compared in it alone ([copy]). [keep]: a copy that
  /// stays even when its source has a better one.
  Compared? compare(VersionGroup gr, {bool partial = false, String language = '', String? keep}) {
    final all = [for (final g in gr.copies) (g, copy(g, language: language))];
    final by = ranking(language: language), key = '${gr.copies.firstOrNull?.key}|$language';
    if (_compared[key] case final was?
        when was.partial == partial && was.keep == keep && was.quality == quality && was.by.same(by) && _same(was.all, all)) {
      return was.now;
    }
    final now = _compare(all, by, partial, keep);
    // While pages are measured, asking again is what tells when they're in.
    if (now?.measuring ?? false) {
      _compared.remove(key);
    } else {
      _compared[key] = (all: all, by: by, partial: partial, keep: keep, quality: quality, now: now);
    }
    return now;
  }

  static bool _same(List<_Held> a, List<_Held> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i].$1, b[i].$1) || !identical(a[i].$2?.$1, b[i].$2?.$1) || !identical(a[i].$2?.$2, b[i].$2?.$2)) return false;
    }
    return true;
  }

  /// What [compare] gave last, and from what.
  final _compared = <String, ({List<_Held> all, VersionRanking by, bool partial, String? keep, bool quality, Compared? now})>{};

  Compared? _compare(List<_Held> all, VersionRanking ranking, bool partial, String? keep) {
    final waiting = [for (final (g, k) in all) if (k == null) g];
    final known = [for (final (_, k) in all) ?k];
    if (waiting.isNotEmpty && (!partial || known.length < 2)) return null;
    final seen = <String>{};
    final ranked = [
      for (final c in ranking.rank([for (final k in known) if (k.$2 case final st?) (k.$1, st)]))
        if (seen.add(c.$1.source) || c.$1.key == keep) c,
    ];
    return (
      ranked: ranked,
      failed: [for (final k in known) if (k.$2 == null && seen.add(k.$1.source)) k.$1],
      waiting: waiting,
      measuring: quality &&
          (turns == null ? waiting.isEmpty && _measure(ranking.tied(ranked)) : waiting.length * 2 <= all.length && _decide(ranking, ranked)),
    );
  }

  void _changed() {
    if (!_stop.stopped) notifyListeners();
  }

  @override
  void dispose() {
    _stop.stop();
    copies.settings.removeListener(_forget);
    super.dispose();
  }
}

/// Copies from every source grouped by title, for Best versions and Compare sources: each copy's
/// facts worked out once, the copies grouped on another isolate only when they or the titles kept
/// apart changed, and a group's series and sample pages loaded when asked for.
class CopyGroups {
  CopyGroups(this.loader, {required void Function() changed, bool away = true}) : _grouping = VersionGrouping(away: away, changed: changed) {
    final settings = loader.copies.settings;
    _filters = Listenable.merge([for (final k in Settings.filterParts) settings.part(k)])
      ..addListener(_refilter = () {
        _shown.clear();
        _filtered = true;
        changed();
      });
  }

  final CopyLoader loader;
  final VersionGrouping _grouping;
  final _facts = HashMap<Gallery, CopyFacts>.identity();
  /// Each source's copies as last grouped, by its place: from which list and how many of its
  /// pages were in.
  var _sent = <({List<Gallery> from, int pages, List<(Gallery, CopyFacts)> copies})>[];
  Set<String> _apart = const {};
  String? _keep;
  late final Listenable _filters;
  late final void Function() _refilter;
  var _filtered = false;

  /// Whether the user's filters leave each copy, until they change.
  final _shown = HashMap<Gallery, bool>.identity();

  CopyFacts factsOf(Gallery g) => _facts[g] ??= CopyFacts(g);

  /// The titles found on two sources or more, as of the last grouping.
  List<VersionGroup> get groups => _grouping.groups;

  /// Whether copies it was given aren't in [groups] yet.
  bool get busy => _grouping.busy;

  /// [results], each source's copies in order, as their series pages once those are in (a group's
  /// come in when it's loaded, and may say it's one title with another), grouped again unless
  /// they (the same objects) and [apart] are what was grouped last. A copy the user's filters
  /// hide, by its series page too, is left out, except [keep]. A source given the same list as
  /// last time, with no page of its come in since, isn't looked at again.
  void update(List<List<Gallery>> results, Set<String> apart, {String? keep}) {
    final again = _filtered || keep != _keep;
    _filtered = false;
    _keep = keep;
    var changed = results.length != _sent.length || !setEquals(apart, _apart);
    _sent = [
      for (final (i, l) in results.indexed)
        () {
          final was = i < _sent.length ? _sent[i] : null, pages = l.isEmpty ? 0 : loader.pagesIn[l.first.source] ?? 0;
          if (!again && was != null && identical(was.from, l) && was.pages == pages) return was;
          final copies = [
            for (final g in l)
              if (loader.fetched[g.key] ?? g case final d when d.key == keep || (_shown[d] ??= loader.copies.shown(d))) (d, factsOf(d)),
          ];
          if (was != null && _same(copies, was.copies)) return (from: l, pages: pages, copies: was.copies);
          changed = true;
          return (from: l, pages: pages, copies: copies);
        }(),
    ];
    if (!changed) return;
    _apart = apart;
    _grouping.update([for (final s in _sent) s.copies], apart);
  }

  /// [gr]'s copies loaded for comparing ([CopyLoader.load]); stopping ends it quietly.
  void load(VersionGroup gr, {String? fresh, Stop? stop}) =>
      unawaited(loader.load(gr, fresh: fresh, stop: stop).catchError((Object _) {}, test: (e) => e is Stopped));

  static bool _same(List<(Gallery, CopyFacts)> a, List<(Gallery, CopyFacts)> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i].$1, b[i].$1)) return false;
    }
    return true;
  }

  void dispose() {
    _filters.removeListener(_refilter);
    _grouping.dispose();
  }
}

/// Runs [job], which asks [s], when it's its turn.
typedef SourceRun = Future<List<Gallery>> Function(Source s, Future<List<Gallery>> Function() job, Stop stop);

/// A title looked for under its names on the sources that don't have it yet, as their answers
/// come: nothing waits for the slowest source. A copy found brings its own names, and a source
/// that hasn't the title is asked again by them, so a site that only lists a title in Spanish is
/// found through a copy elsewhere that names it in Spanish ([Copies.askByNames]).
///
/// [NameSearch.search]: a search's title, from the sources' answers to the words searched
/// ([update]), once one of them is a series titled as searched or [take] says which it is.
/// [NameSearch.title]: a title
/// already known, asked of the sources given to [askAll] from its own name on.
class NameSearch {
  NameSearch.search(this.copies, this.loader, String query, {required this.changed})
      : _query = titleKey(query),
        _stop = Stop(),
        _run = null,
        _within = null,
        _deep = 0 {
    _stop.onStop(_over);
  }

  void _over() {
    if (!_done.isCompleted) _done.complete();
  }

  /// [run]: gives each source's searches their turn, instead of a few at once for this title
  /// alone. [deep] and [most]: [Copies.askByNames]'s.
  NameSearch.title(this.copies, this.loader, Gallery title, {required this.changed, this._run, this._deep, this.most, this._within, Stop? stop})
      : _query = null,
        _stop = stop?.child() ?? Stop() {
    _stop.onStop(_over);
    _names = NameList(title, lang: Copies.langOf(copies.sources[title.source]));
  }

  final Copies copies;
  final CopyLoader loader;

  /// Called when [results], [found] or [busy] change, never from [update] or [askAll] themselves.
  final void Function() changed;

  final SourceRun? _run;
  final int? _deep;

  /// How long a source's searches may take, instead of [Copies.sourceWithin].
  final Duration? _within;

  /// Names one source is asked, instead of [Copies.names].
  int? most;

  /// The order the sources are asked in, when not as they answered.
  List<String> Function(Set<String> ids)? order;

  /// [d], the series page of one of [source]'s [results], is in, and may say it's the title.
  void pageIn(String source, Gallery d) {
    final had = results[source], names = _names;
    if (_stop.stopped || had == null || names == null) return;
    final got = results[source] = [for (final g in had) g.key == d.key ? d : g];
    found[source] = [for (final g in got) if (names.matches(g)) g];
    _set(source, true, [for (final g in got) if (copies.shown(g)) (g, CopyFacts(g))]);
    _go();
  }

  /// The names the title is known by so far.
  NameList? get names => _names;

  /// The words searched, as a key; null for a known title.
  final String? _query;
  final Stop _stop;
  late final _pool = Pool(copies.atOnce);

  NameList? _names;
  final _asked = <String, Set<String>>{}, _running = <String>{}, _failed = <String>{}, _sources = <String>{};

  /// Source id → every result its searches by name gave, the first few that are the title as
  /// series pages; empty when its search failed. Those the user's filters hide are in it, and in
  /// [found].
  final results = <String, List<Gallery>>{};

  /// Source id → its [results] that are the title.
  final found = <String, List<Gallery>>{};

  /// Whether a source is being asked.
  bool get busy => _running.isNotEmpty;

  /// Each source's copies by where they came from: its answer to the search, and its searches by
  /// name.
  final _copies = <(String, bool), List<_Copy>>{};

  /// Title key → the copies that carry it, so a name learned looks up the copies it makes the
  /// title instead of checking every one again.
  final _byKey = <String, Set<_Copy>>{};
  final _matched = HashSet<_Copy>.identity();

  /// How many of the names' keys were looked up in [_byKey].
  var _looked = 0;

  /// Completes once every source given to [askAll] has answered and none is asked any more, or
  /// once stopped.
  Future<void> get done => _done.future;
  var _done = Completer<void>();

  /// Sources' answers to the search, by id: their copies in order with their facts, replacing
  /// those they gave before, the first few as series pages. Costs what those copies and the names
  /// they bring in do, and one look at which sources to ask.
  void update(Map<String, List<(Gallery, CopyFacts)>> answers) {
    if (_stop.stopped || answers.isEmpty) return;
    for (final MapEntry(key: source, value: copies) in answers.entries) {
      _sources.add(source);
      _set(source, false, copies);
    }
    _go();
  }

  /// Whether it's known which title was searched.
  bool get known => _names != null;

  /// The title searched is [title], though no copy is titled as searched: a typo, or part of its
  /// name. [holding]: its name that has all of what was searched, so a source that found nothing
  /// isn't asked in that language again.
  void take(Gallery title, {String? holding}) {
    if (known || _stop.stopped) return;
    _holding = holding == null ? null : titleKey(holding);
    _names = NameList(title, lang: Copies.langOf(copies.sources[title.source]));
    _go();
  }

  String? _holding;

  /// [sources] asked from the title's own name on, with those asked before that have a name left
  /// to try. [done] is then these's.
  void askAll(Iterable<Source> sources) {
    if (_done.isCompleted && !_stop.stopped) _done = Completer();
    for (final s in sources) {
      _sources.add(s.id);
      _asked.putIfAbsent(s.id, () => {});
    }
    _go();
    _settle();
  }

  void _set(String source, bool asked, List<(Gallery, CopyFacts)> copies) {
    for (final c in _copies[(source, asked)] ?? const <_Copy>[]) {
      _matched.remove(c);
      for (final k in c.facts.names.keys) {
        _byKey[k]?.remove(c);
      }
    }
    final mine = [for (final (g, f) in copies) _Copy(g, f)];
    _copies[(source, asked)] = mine;
    for (final c in mine) {
      for (final k in c.facts.names.keys) {
        (_byKey[k] ??= HashSet.identity()).add(c);
      }
    }
    final names = _names ??= _seed(mine);
    if (names == null) return;
    for (final c in mine) {
      if (names.matchesFacts(c.facts)) _match(c, names);
    }
  }

  void _go() {
    final names = _names;
    if (names == null) return;
    _learn(names);
    _askMissing(names);
  }

  NameList? _seed(List<_Copy> copies) {
    final q = _query;
    if (q == null || q.length < 3) return null;
    for (final c in copies) {
      if (c.gallery.isSeries && loader.has(c.gallery) && c.facts.names.containsKey(q)) {
        return NameList(c.gallery, lang: Copies.langOf(this.copies.sources[c.gallery.source]));
      }
    }
    return null;
  }

  void _match(_Copy c, NameList names) {
    if (!_matched.add(c)) return;
    names.learn(c.gallery, lang: Copies.langOf(copies.sources[c.gallery.source]));
  }

  /// Each name not yet looked up makes the copies that carry it the title, whose own names are
  /// then looked up in turn.
  void _learn(NameList names) {
    for (var keys = names.keys; _looked < keys.length; keys = names.keys) {
      for (final c in [...?_byKey[keys[_looked++]]]) {
        if (names.matchesFacts(c.facts)) _match(c, names);
      }
    }
  }

  void _askMissing(NameList names) {
    final have = {for (final c in _matched) c.gallery.source};
    for (final id in copies.failingLast(order?.call(_sources) ?? _sources, (id) => id)) {
      final s = copies.sources[id];
      if (s == null || _running.contains(id) || _failed.contains(id) || have.contains(id)) continue;
      final asked = _asked.putIfAbsent(id, () => {?(_holding ?? _query)});
      if (names.next(s.languages, asked, most: most ?? copies.names) == null) {
        // No name worth a search there: it answered nothing.
        results[id] ??= const [];
        continue;
      }
      _running.add(id);
      unawaited(_ask(s, names, asked));
    }
  }

  Future<void> _ask(Source s, NameList names, Set<String> asked) async {
    final stop = _stop.child();
    try {
      Future<List<Gallery>> ask() =>
          stop.within(copies.askByNames(s, names, asked, loader, have: results[s.id] ?? const [], stop: stop, deep: _deep, most: most), _within ?? copies.sourceWithin, held: () => s.heldBack, onTimeout: () {
            stop.stop();
            throw TimeoutException(null, _within ?? copies.sourceWithin);
          });
      final got = await (_run == null ? _pool.run(ask, stop: stop, letGo: s.onCheck) : _run(s, ask, stop));
      results[s.id] = got;
      found[s.id] = [for (final g in got) if (names.matches(g)) g];
      _set(s.id, true, [for (final g in got) if (copies.shown(g)) (g, CopyFacts(g))]);
    } on Stopped {
      return;
    } catch (_) {
      _failed.add(s.id);
      results[s.id] ??= const [];
    } finally {
      _running.remove(s.id);
    }
    // The copies it found brought their names in.
    _go();
    _settle();
    changed();
  }

  void _settle() {
    if (!_done.isCompleted && !busy && _sources.every(results.containsKey)) _done.complete();
  }

  /// How many sources are asked at once.
  void setLimit(int n) => _pool.setLimit(n);

  void stop() => _stop.stop();
}

class _Copy {
  _Copy(this.gallery, this.facts);
  final Gallery gallery;
  final CopyFacts facts;
}
