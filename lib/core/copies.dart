import 'dart:async';
import 'dart:math' as math;

import 'package:extension_engine/extension_engine.dart' show Awake;
import 'package:flutter/foundation.dart';

import '../sources/source.dart';
import 'blacklist.dart';
import 'chapter_filter.dart';
import 'image_cache.dart';
import 'models.dart';
import 'names.dart';
import 'query.dart';
import 'series.dart';
import 'settings.dart';
import 'unscramble.dart' show imageSize;
import 'versions.dart';
import 'work.dart';

/// Copies of a title on other sources: their series pages, sample pages and stats, for Best
/// versions, Compare sources and Better sources.
class Copies {
  Copies(this.sources, this.settings, this.series, this.images);
  final Map<String, Source> sources;
  final Settings settings;
  final SeriesPages series;
  final ImageCacheDisk images;

  /// Series pages and sample pages loaded in the last few minutes: searching again, or
  /// comparing a title just seen in a search, needs no new requests.
  static const keepFor = Duration(minutes: 10);
  final _recentSeries = Shared<String, Gallery>(keep: keepFor);
  final _recentProbes = Shared<String, PageProbe>(keep: keepFor);

  /// Browse's My languages as base codes; with [chapters], Chapter languages first when set.
  Set<String> myLanguages({bool chapters = false}) {
    final own = chapters ? parseLanguages(settings.s('chapters.languages')) : const <String>{};
    return {for (final l in own.isNotEmpty ? own : settings.browseLanguages) baseLanguage(l)};
  }

  bool shown(Gallery g) => settings.verdict(g, 'browse').action != BlAction.hide;

  /// [g] (its series page) searched on every other source by its names until one of the results
  /// is it ([askByNames]). A copy found brings its own names, and the sources that found nothing
  /// are asked again with those, so a site that only lists a title in Spanish is found through a
  /// copy elsewhere that names it in Spanish. Returns source id → the results, the first few as
  /// series pages, hidden ones left out. Sources are asked a few at a time (`search.parallel`);
  /// [each] gets each source's results as they come. Once [stop] is stopped, no other source is
  /// asked.
  Future<Map<String, List<Gallery>>> searchOthers(Gallery g, CopyLoader loader,
      {void Function(String source, List<Gallery> results)? each, Stop? stop}) async {
    final known = NameList(g, lang: langOf(sources[g.source]));
    final pool = Pool(settings.d('search.parallel').round());
    final out = <String, List<Gallery>>{}, asked = <String, Set<String>>{}, failed = <String>{};
    Future<void> round(List<Source> list) => Future.wait([
          for (final s in list)
            pool.run(() async {
              try {
                out[s.id] = await askByNames(s, known, asked.putIfAbsent(s.id, () => {}), loader, have: out[s.id] ?? const [], stop: stop);
              } on Stopped {
                rethrow;
              } catch (_) {
                failed.add(s.id);
                out[s.id] ??= const [];
              }
              each?.call(s.id, out[s.id]!);
            }, stop: stop).catchError((Object _) {}, test: (e) => e is Stopped),
        ]);

    final others = [for (final s in sources.values) if (s.id != g.source) s];
    await round(others);
    while (!(stop?.stopped ?? false)) {
      final again = [
        for (final s in others)
          if (!failed.contains(s.id) && !out[s.id]!.any(known.matches) && known.next(s.languages, asked[s.id]!, most: names) != null) s,
      ];
      if (again.isEmpty) break;
      await round(again);
    }
    return out;
  }

  /// `versions.names`: the most searches by name one source gets for a title.
  int get names => settings.d('versions.names').round();

  /// The language of [s]'s titles, when it has only one.
  static String langOf(Source? s) => s != null && s.languages.length == 1 ? s.languages.single : '';

  /// [s] searched by [known]'s names, after those whose keys are in [asked] (which it adds to),
  /// until a result is the title or [NameList.next] has none left for it; [have] are results it
  /// already gave. A match's names join [known]. Returns [have] and what the searches added, the
  /// first few as series pages, hidden ones left out. Throws when a search fails: another name
  /// won't answer either.
  Future<List<Gallery>> askByNames(Source s, NameList known, Set<String> asked, CopyLoader loader,
      {List<Gallery> have = const [], Stop? stop}) async {
    final depth = settings.d('versions.depth').round();
    var got = have;
    while (!got.any(known.matches)) {
      final name = known.next(s.languages, asked, most: names);
      if (name == null) break;
      asked.add(titleKey(name));
      final r = await s.search(SearchQuery(text: name), stop: stop);
      stop?.check();
      final items = r.items.where(shown).toList();
      final opened = await Future.wait([for (final x in items.take(depth)) loader.fetch(x).then((d) => d ?? x)]);
      stop?.check();
      final more = [...opened, ...items.skip(depth)].where(shown);
      got = [...got, for (final x in more) if (!got.any((y) => y.key == x.key)) x];
    }
    for (final x in got) {
      if (known.matches(x)) known.learn(x, lang: langOf(s));
    }
    return got;
  }

  /// The copies of [g] among [others], [g] first; null when no other source has it.
  VersionGroup? groupWith(Gallery g, Map<String, List<Gallery>> others) =>
      groupVersions({g.source: [g], ...others}, apart: settings.versionsApart).where((gr) => gr.copies.any((c) => c.key == g.key)).firstOrNull;

  /// Loads one page of [g] (a series: of its latest chapter in the user's languages) through the
  /// image cache, as the reader would, so reading it later costs nothing more.
  Future<PageProbe> probePages(Source src, Gallery g) async {
    const unknown = (px: 0, broken: false, slow: false);
    Future<PageProbe> run() async {
      var target = g;
      if (g.isSeries) {
        final c = sampleChapter(g, settings.chapterFilterFor(g.key));
        if (c == null) return unknown;
        target = await src.chapter(g, c.id);
      }
      for (final i in samplePages(target.pages)) {
        try {
          final took = Stopwatch()..start();
          final bytes = await images.get('${target.key}#$i', (a) => src.pageUrl(target, i, attempt: a), fix: src.fixPage, check: () => src.listedPageUrl(target, i), source: src.id);
          final size = imageSize(bytes);
          return (px: size == null ? 0 : math.min(size.width, size.height), broken: false, slow: took.elapsed > const Duration(seconds: 6));
        } catch (_) {
          // Next candidate.
        }
      }
      return (px: 0, broken: true, slow: false);
    }

    try {
      return await Awake.within(run(), const Duration(seconds: 45), onTimeout: () => (px: 0, broken: false, slow: true));
    } catch (_) {
      return (px: 0, broken: true, slow: false);
    }
  }
}

/// What [CopyLoader.compare] gives: best first, those that couldn't be compared, those loading.
typedef Compared = ({List<(Gallery, VersionStats)> ranked, List<Gallery> failed, List<Gallery> waiting});

/// Fetches copies' series pages and, when page quality is compared, a sample page; once each.
class CopyLoader extends ChangeNotifier {
  CopyLoader(this.copies) {
    copies.settings.addListener(_forget);
  }

  void _forget() {
    _stats.clear();
    _compared.clear();
  }
  final Copies copies;

  /// Each copy's series page, or null when it couldn't be fetched.
  final fetched = <String, Gallery?>{};
  final probed = <String, PageProbe>{};
  final _fetches = Shared<String, Gallery?>(), _probes = Shared<String, void>();
  bool _gone = false;
  bool get quality => copies.settings.b('versions.quality');

  /// [g]'s series page, once. [fresh]: again even when [g] has chapters (a library copy's may be
  /// old). Null when it couldn't be fetched.
  Future<Gallery?> fetch(Gallery g, {bool fresh = false}) => _fetches.get(g.key, () async {
        final src = copies.sources[g.source];
        Gallery? d = src == null ? null : g;
        if (src != null && g.isSeries && (fresh || g.chapters.isEmpty)) {
          try {
            d = await copies._recentSeries.get(g.key, () => copies.series.get(src, g), fresh: fresh);
          } catch (_) {
            d = null;
          }
        }
        fetched[g.key] = d;
        _changed();
        return d;
      });

  /// Whether [g]'s series page is in, or failed.
  bool has(Gallery g) => fetched.containsKey(g.key);

  Future<void> _probe(Gallery d) => _probes.get(d.key, () async {
        final src = copies.sources[d.source];
        if (src == null) return;
        probed[d.key] = await copies._recentProbes.get(d.key, () => copies.probePages(src, d));
        _changed();
      });

  /// Everything [compare] needs for [gr].
  Future<void> load(VersionGroup gr, {String? fresh}) => Future.wait([
        for (final g in gr.copies)
          fetch(g, fresh: g.key == fresh).then((d) => d != null && quality ? _probe(d) : null),
      ]);

  /// The languages [g]'s chapters are in (base codes), from its series page once it's in; its
  /// source's when the chapters don't say and the source has one; null when unknown.
  Set<String>? languagesOf(Gallery g) {
    final d = fetched[g.key] ?? g;
    final own = chapterLanguages(d);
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
    if (quality && !probed.containsKey(g.key)) {
      _probe(d); // turned on after it loaded
      return null;
    }
    final probe = quality ? probed[g.key] : null;
    final k = '${g.key}|$language';
    final kept = _stats[k];
    if (kept != null && identical(kept.$1, d) && identical(kept.$2, probe)) return (d, kept.$3);
    final filter = copies.settings.chapterFilterFor(d.key);
    final st = language.isEmpty
        ? versionStats(d, filter, probe: probe, languages: copies.myLanguages())
        : versionStats(d, filter.copyWith(languages: const {}), probe: probe, languages: {language});
    _stats[k] = (d, probe, st);
    return (d, st);
  }

  /// Each copy's stats while its page, probe and the settings stay the same: every rebuild
  /// counted every copy's chapters again, a quarter of the UI thread in an all-sources search.
  final _stats = <String, (Gallery, PageProbe?, VersionStats)>{};

  /// Best first, the copies that couldn't be compared, and those still loading. Null until all
  /// are in or, with [partial], until two are: a slow source shouldn't hold up the rest.
  /// [language]: the copies compared in it alone ([copy]).
  Compared? compare(VersionGroup gr, {bool partial = false, String language = ''}) {
    final all = [for (final g in gr.copies) (g, copy(g, language: language))];
    final key = '$partial|$language|${gr.copies.map((g) => g.key).join('\n')}';
    final kept = _compared[key];
    if (kept != null && _sameCopies(kept.$1, all)) return kept.$2;
    final r = _compare(all, partial, language);
    _compared[key] = (all, r);
    return r;
  }

  /// Each row's ranking while its copies and their stats stay the same objects: rows are built
  /// again whenever a source answers.
  final _compared = <String, (List<(Gallery, (Gallery, VersionStats?)?)>, Compared?)>{};

  static bool _sameCopies(List<(Gallery, (Gallery, VersionStats?)?)> a, List<(Gallery, (Gallery, VersionStats?)?)> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final (x, y) = (a[i].$2, b[i].$2);
      if (!identical(a[i].$1, b[i].$1) || (x == null) != (y == null)) return false;
      if (x != null && (!identical(x.$1, y!.$1) || !identical(x.$2, y.$2))) return false;
    }
    return true;
  }

  Compared? _compare(List<(Gallery, (Gallery, VersionStats?)?)> all, bool partial, String language) {
    final waiting = [for (final (g, k) in all) if (k == null) g];
    final known = [for (final (_, k) in all) ?k];
    if (waiting.isNotEmpty && (!partial || known.length < 2)) return null;
    final s = copies.settings, sources = copies.sources;
    final ranking = VersionRanking(
        by: s.s('versions.rank'),
        prefer: sourceList(s.s('versions.prefer')),
        avoid: sourceList(s.s('versions.avoid')),
        languages: language.isEmpty ? copies.myLanguages(chapters: true) : {language});
    return (
      ranked: rankVersions([for (final k in known) if (k.$2 case final st?) (k.$1, st)], ranking,
          nameOf: (id) => sources[id]?.name ?? id, languagesOf: (id) => sources[id]?.languages ?? const []),
      failed: [for (final k in known) if (k.$2 == null) k.$1],
      waiting: waiting,
    );
  }

  /// Results with the first [depth] replaced by their series pages, which list alternative
  /// titles (search results seldom do: "So I'm a Spider, So What" is "Kumo Desu ga, Nani ka?"
  /// only there). [ready] is false while some are on their way.
  ({List<Gallery> items, bool ready}) withSeriesPages(List<Gallery> items, int depth) {
    var ready = true;
    final out = <Gallery>[];
    for (final (i, g) in items.indexed) {
      if (i >= depth) {
        out.add(g);
        continue;
      }
      fetch(g);
      if (!has(g)) ready = false;
      final d = fetched[g.key] ?? g;
      if (copies.shown(d)) out.add(d);
    }
    return (items: out, ready: ready);
  }

  void _changed() {
    if (!_gone) notifyListeners();
  }

  @override
  void dispose() {
    _gone = true;
    copies.settings.removeListener(_forget);
    super.dispose();
  }
}

/// An all-sources search's title looked for under its other names on the sources that answered
/// without it, as they answer: nothing waits for the slowest source. A source is asked by the
/// names known when it answered, and again when a copy found elsewhere brings a name it wasn't
/// asked in ([Copies.askByNames]).
class OtherNames {
  OtherNames(this.copies, this.loader, String query, {required this.changed}) : _key = titleKey(query);

  final Copies copies;
  final CopyLoader loader;

  /// Called when [found] or [busy] changes, never from [offer] itself.
  final void Function() changed;
  final String _key;
  final _stop = Stop();
  late final _pool = Pool(copies.settings.d('search.parallel').round());

  NameList? _names;
  final _asked = <String, Set<String>>{}, _running = <String>{}, _failed = <String>{};
  final _learned = Set<Gallery>.identity();

  /// How many names a result was found not to match: it can only match once there are more.
  final _missed = Expando<int>();

  bool _matches(NameList names, Gallery g) {
    if (_learned.contains(g)) return true;
    if (_missed[g] == names.size) return false;
    final yes = names.matches(g);
    if (!yes) _missed[g] = names.size;
    return yes;
  }
  Map<String, List<Gallery>> _results = const {};

  /// Source id → its results that are the title, found by another name.
  final found = <String, List<Gallery>>{};

  /// Whether a source is being asked.
  bool get busy => _running.isNotEmpty;

  /// The search's answers so far (source id → results, the first few as series pages; sources
  /// that failed or are still searching absent). Once one is a series titled as searched, with
  /// its series page in, the sources without it are asked by its other names.
  void offer(Map<String, List<Gallery>> results) {
    if (_stop.stopped || _key.length < 3 || copies.names < 2) return;
    _results = results;
    final names = _names ??= _seed(results);
    if (names == null) return;
    for (final l in [...results.values, ...found.values]) {
      for (final g in l) {
        if (!_learned.contains(g) && _matches(names, g)) {
          _learned.add(g);
          names.learn(g, lang: Copies.langOf(copies.sources[g.source]));
        }
      }
    }
    for (final MapEntry(key: id, value: l) in results.entries) {
      final s = copies.sources[id];
      if (s == null || _running.contains(id) || _failed.contains(id)) continue;
      if (l.any((g) => _matches(names, g)) || (found[id]?.isNotEmpty ?? false)) continue;
      final asked = _asked.putIfAbsent(id, () => {_key});
      if (names.next(s.languages, asked, most: copies.names) == null) continue;
      _running.add(id);
      unawaited(_ask(s, names, asked));
    }
  }

  NameList? _seed(Map<String, List<Gallery>> results) {
    for (final l in results.values) {
      for (final g in l) {
        if (g.isSeries && loader.has(g) && CopyFacts.of(g).names.containsKey(_key)) return NameList(g, lang: Copies.langOf(copies.sources[g.source]));
      }
    }
    return null;
  }

  Future<void> _ask(Source s, NameList names, Set<String> asked) async {
    try {
      final got = await _pool.run(() => copies.askByNames(s, names, asked, loader, stop: _stop), stop: _stop);
      found[s.id] = [for (final g in got) if (names.matches(g)) g];
    } on Stopped {
      return;
    } catch (_) {
      _failed.add(s.id);
    } finally {
      _running.remove(s.id);
    }
    // Its copy may have brought names the others weren't asked in.
    offer(_results);
    changed();
  }

  void stop() => _stop.stop();
}
