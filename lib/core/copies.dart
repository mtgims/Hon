import 'dart:async';
import 'dart:collection';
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
    final facts = HashMap<Gallery, CopyFacts>.identity();
    bool matches(Gallery g) => known.matchesFacts(facts[g] ??= CopyFacts(g));
    while (!got.any(matches)) {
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
      if (matches(x)) known.learn(x, lang: langOf(s));
    }
    return got;
  }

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

  void _forget() => _stats.clear();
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

  /// Everything [compare] needs for [gr]. Once [stop] is stopped, nothing more starts, and it
  /// throws [Stopped] when what's running is in.
  Future<void> load(VersionGroup gr, {String? fresh, Stop? stop}) async {
    stop?.check();
    await Future.wait([
      for (final g in gr.copies)
        fetch(g, fresh: g.key == fresh).then((d) {
          if (d == null || !quality || (stop?.stopped ?? false)) return null;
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

  /// Each copy's chapter languages while its chapter list stays the same: a series page that
  /// comes in parts gets a new list for each.
  final _languages = <String, (List<Chapter>, Set<String>)>{};

  /// Each copy's stats while its page, probe and the settings stay the same.
  final _stats = <String, (Gallery, PageProbe?, VersionStats)>{};

  /// Best first, the copies that couldn't be compared, and those still loading. Null until all
  /// are in or, with [partial], until two are: a slow source shouldn't hold up the rest.
  /// [language]: the copies compared in it alone ([copy]).
  Compared? compare(VersionGroup gr, {bool partial = false, String language = ''}) =>
      _compare([for (final g in gr.copies) (g, copy(g, language: language))], partial, language);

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

  /// Called when [found] or [busy] changes, never from [update] itself.
  final void Function() changed;
  final String _key;
  final _stop = Stop();
  late final _pool = Pool(copies.settings.d('search.parallel').round());

  NameList? _names;
  final _asked = <String, Set<String>>{}, _running = <String>{}, _failed = <String>{};

  /// Source id → its results that are the title, found by another name.
  final found = <String, List<Gallery>>{};

  /// Whether a source is being asked.
  bool get busy => _running.isNotEmpty;

  final _copies = <String, List<_Copy>>{};

  /// Title key → the copies that carry it, so a name learned looks up the copies it makes the
  /// title instead of checking every one again.
  final _byKey = <String, Set<_Copy>>{};
  final _matched = HashSet<_Copy>.identity();

  /// Sources with a copy that is the title.
  final _has = <String>{};

  /// How many of the names' keys were looked up in [_byKey].
  var _looked = 0;

  /// [source]'s copies in order with their facts, replacing those it gave before: the first few
  /// as series pages, [found] among them. Once one is a series titled as searched, with its
  /// series page in, the names of every copy that is the title are learned, and the sources
  /// without it are asked by them. Costs what [source]'s copies and the names they bring in do.
  void update(String source, List<(Gallery, CopyFacts)> copies) {
    if (_stop.stopped || _key.length < 3 || this.copies.names < 2) return;
    for (final c in _copies[source] ?? const <_Copy>[]) {
      _matched.remove(c);
      for (final k in c.facts.names.keys) {
        _byKey[k]?.remove(c);
      }
    }
    final mine = [for (final (g, f) in copies) _Copy(g, f)];
    _copies[source] = mine;
    _has.remove(source);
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
    _learn(names);
    _askMissing(names);
  }

  NameList? _seed(List<_Copy> copies) {
    for (final c in copies) {
      if (c.gallery.isSeries && loader.has(c.gallery) && c.facts.names.containsKey(_key)) {
        return NameList(c.gallery, lang: Copies.langOf(this.copies.sources[c.gallery.source]));
      }
    }
    return null;
  }

  void _match(_Copy c, NameList names) {
    if (!_matched.add(c)) return;
    _has.add(c.gallery.source);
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
    for (final id in _copies.keys) {
      final s = copies.sources[id];
      if (s == null || _has.contains(id) || _running.contains(id) || _failed.contains(id)) continue;
      if (found[id]?.isNotEmpty ?? false) continue;
      final asked = _asked.putIfAbsent(id, () => {_key});
      if (names.next(s.languages, asked, most: copies.names) == null) continue;
      _running.add(id);
      unawaited(_ask(s, names, asked));
    }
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
    // The copies it found brought their names in.
    _learn(names);
    _askMissing(names);
    changed();
  }

  /// `search.parallel` changed.
  void setParallel(int n) => _pool.setLimit(n);

  void stop() => _stop.stop();
}

class _Copy {
  _Copy(this.gallery, this.facts);
  final Gallery gallery;
  final CopyFacts facts;
}
