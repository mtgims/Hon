import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../sources/source.dart';
import 'blacklist.dart';
import 'chapter_filter.dart';
import 'image_cache.dart';
import 'models.dart';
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

  /// [g] (its series page) searched on every other source by its title, and on those where that
  /// found nothing like it, by its alternative title: source id → results, the first few as
  /// series pages, hidden ones left out. Sources are asked a few at a time (`search.parallel`);
  /// [each] gets each source's results as they come. Once [stop] is stopped, no other source is
  /// asked.
  Future<Map<String, List<Gallery>>> searchOthers(Gallery g, CopyLoader loader,
      {void Function(String source, List<Gallery> results)? each, Stop? stop}) async {
    final depth = settings.d('versions.depth').round(), keys = titleKeys(g);
    final alt = g.titleAlt.split(RegExp(r'\s*[;|\n]\s*')).where((t) => titleKey(t) != titleKey(g.title) && RegExp(r'^[\x20-\x7E]{3,}$').hasMatch(t)).firstOrNull;
    Future<List<Gallery>> one(Source s, String text) async {
      final r = await s.search(SearchQuery(text: text), stop: stop);
      final items = r.items.where(shown).toList();
      final opened = await Future.wait([for (final x in items.take(depth)) loader.fetch(x).then((d) => d ?? x)]);
      return [...opened, ...items.skip(depth)].where(shown).toList();
    }

    final pool = Pool(settings.d('search.parallel').round());
    final out = <String, List<Gallery>>{};
    await Future.wait([
      for (final s in sources.values)
        if (s.id != g.source)
          pool.run(() async {
            var list = await one(s, g.title).catchError((Object _) => <Gallery>[]);
            if (alt != null && !list.any((x) => titleKeys(x).any(keys.contains))) {
              list = [...list, ...await one(s, alt).catchError((Object _) => <Gallery>[])];
            }
            if (stop?.stopped ?? false) return;
            out[s.id] = list;
            each?.call(s.id, list);
          }, stop: stop).catchError((Object _) {}, test: (e) => e is Stopped),
    ]);
    return out;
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
      return await run().timeout(const Duration(seconds: 45), onTimeout: () => (px: 0, broken: false, slow: true));
    } catch (_) {
      return (px: 0, broken: true, slow: false);
    }
  }
}

/// Fetches copies' series pages and, when page quality is compared, a sample page; once each.
class CopyLoader extends ChangeNotifier {
  CopyLoader(this.copies) {
    copies.settings.addListener(_stats.clear);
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

  /// The copy and its stats, or null while either is on its way; failed fetches have no stats.
  (Gallery, VersionStats?)? copy(Gallery g) {
    if (!fetched.containsKey(g.key)) return null;
    final d = fetched[g.key];
    if (d == null) return (g, null);
    if (quality && !probed.containsKey(g.key)) {
      _probe(d); // turned on after it loaded
      return null;
    }
    final probe = quality ? probed[g.key] : null;
    final kept = _stats[g.key];
    if (kept != null && identical(kept.$1, d) && identical(kept.$2, probe)) return (d, kept.$3);
    final st = versionStats(d, copies.settings.chapterFilterFor(d.key), probe: probe, languages: copies.myLanguages());
    _stats[g.key] = (d, probe, st);
    return (d, st);
  }

  /// Each copy's stats while its page, probe and the settings stay the same: every rebuild
  /// counted every copy's chapters again, a quarter of the UI thread in an all-sources search.
  final _stats = <String, (Gallery, PageProbe?, VersionStats)>{};

  /// Best first, the copies that couldn't be compared, and those still loading. Null until all
  /// are in or, with [partial], until two are: a slow source shouldn't hold up the rest.
  ({List<(Gallery, VersionStats)> ranked, List<Gallery> failed, List<Gallery> waiting})? compare(VersionGroup gr, {bool partial = false}) {
    final all = [for (final g in gr.copies) (g, copy(g))];
    final waiting = [for (final (g, k) in all) if (k == null) g];
    final known = [for (final (_, k) in all) ?k];
    if (waiting.isNotEmpty && (!partial || known.length < 2)) return null;
    final s = copies.settings, sources = copies.sources;
    final ranking = VersionRanking(
        by: s.s('versions.rank'), prefer: sourceList(s.s('versions.prefer')), avoid: sourceList(s.s('versions.avoid')), languages: copies.myLanguages(chapters: true));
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
    copies.settings.removeListener(_stats.clear);
    super.dispose();
  }
}
