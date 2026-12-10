import 'dart:math' as math;

import 'chapter_filter.dart';
import 'models.dart';

/// Copies of one title on several sources, from an all-sources search.

const _accents = {
  'á': 'a', 'à': 'a', 'ä': 'a', 'â': 'a', 'ã': 'a', 'å': 'a', 'é': 'e', 'è': 'e', 'ë': 'e', 'ê': 'e',
  'í': 'i', 'ì': 'i', 'ï': 'i', 'î': 'i', 'ó': 'o', 'ò': 'o', 'ö': 'o', 'ô': 'o', 'õ': 'o', 'ø': 'o',
  'ú': 'u', 'ù': 'u', 'ü': 'u', 'û': 'u', 'ū': 'u', 'ō': 'o', 'ā': 'a', 'ñ': 'n', 'ç': 'c', 'ß': 'ss',
};
final _brackets = RegExp(r'\([^)]*\)|\[[^\]]*\]|【[^】]*】');
final _notWord = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
final _altSplit = RegExp(r'\s*(?:[;|\n]|\s/\s)\s*');

/// "Solo Leveling (Official)" and "solo-leveling" are the same key.
String titleKey(String title) {
  String clean(String s) =>
      s.toLowerCase().split('').map((c) => _accents[c] ?? c).join().replaceAll(_notWord, ' ').trim();
  final key = clean(title.replaceAll(_brackets, ' '));
  return key.isEmpty ? clean(title) : key;
}

/// The main title and each alternative one, as keys.
Set<String> titleKeys(Gallery g) => {
      for (final t in [g.title, ...g.titleAlt.split(_altSplit)])
        if (titleKey(t) case final k when k.length >= 3) k,
    };

/// One title found on several sources: at most one copy each, in search order.
class VersionGroup {
  final List<Gallery> copies;
  const VersionGroup(this.copies);
  String get key => copies.first.key;
}

/// How [apart] stores two copies the user said are different titles.
String apartKey(Gallery a, Gallery b) => a.key.compareTo(b.key) < 0 ? '${a.key}|${b.key}' : '${b.key}|${a.key}';

/// Results that share a title (or an alternative one) across two or more sources, the titles
/// near the top of a source's results first. [results] is source id → results in order; [apart]
/// holds [apartKey]s of copies never grouped together.
List<VersionGroup> groupVersions(Map<String, List<Gallery>> results, {Set<String> apart = const {}}) {
  final copies = <Gallery>[], rank = <Gallery, int>{};
  for (final list in results.values) {
    for (final (i, g) in list.indexed) {
      copies.add(g);
      rank[g] = i;
    }
  }
  // Union by shared key; series and single galleries never match each other.
  final parent = List<int>.generate(copies.length, (i) => i);
  int root(int i) => parent[i] == i ? i : parent[i] = root(parent[i]);
  final byKey = <String, int>{};
  for (final (i, g) in copies.indexed) {
    for (final k in titleKeys(g)) {
      final other = byKey.putIfAbsent('${g.isSeries}|$k', () => i);
      parent[root(i)] = root(other);
    }
  }
  final groups = <int, List<Gallery>>{};
  for (final (i, g) in copies.indexed) {
    final list = groups.putIfAbsent(root(i), () => []);
    // A source listing the same title twice: the first one counts.
    if (!list.any((c) => c.source == g.source || apart.contains(apartKey(c, g)))) list.add(g);
  }
  final out = [for (final l in groups.values) if (l.length >= 2) l];
  int best(List<Gallery> l) => l.map((g) => rank[g]!).reduce((a, b) => a < b ? a : b);
  out.sort((a, b) {
    final r = best(a).compareTo(best(b));
    return r != 0 ? r : b.length.compareTo(a.length);
  });
  return [for (final l in out) VersionGroup(l)];
}

/// What a copy holds, counting only chapters the user's chapter filter shows (a chapter not in
/// their language is missing for them).
class VersionStats {
  /// Chapters, one per number when they have numbers.
  final int chapters;
  final double? last;

  /// Whole numbers absent between the first and the last.
  final int missing;
  final DateTime? updated;

  /// The language most chapters are in; empty when the site doesn't say.
  final String language;
  final int pages;

  /// A sample page's shorter side in pixels; 0 when unknown.
  final int px;

  /// The sample page didn't load, or loaded slowly.
  final bool broken, slow;
  const VersionStats(
      {this.chapters = 0, this.last, this.missing = 0, this.updated, this.language = '', this.pages = 0, this.px = 0, this.broken = false, this.slow = false});
}

/// What loading a sample page showed.
typedef PageProbe = ({int px, bool broken, bool slow});

VersionStats versionStats(Gallery g, ChapterFilter filter, {PageProbe? probe}) {
  final p = probe ?? (px: 0, broken: false, slow: false);
  if (!g.isSeries) return VersionStats(pages: g.pages, updated: g.posted, px: p.px, broken: p.broken, slow: p.slow);
  final shown = readable(g, filter);
  final numbers = {for (final c in shown) if (c.number != null) c.number!};
  final unnumbered = shown.where((c) => c.number == null).length;
  DateTime? updated;
  final langs = <String, int>{};
  for (final c in shown) {
    if (c.posted != null && (updated == null || c.posted!.isAfter(updated))) updated = c.posted;
    if (c.language.isNotEmpty) langs[c.language] = (langs[c.language] ?? 0) + 1;
  }
  final gaps = chapterGaps(numbers);
  return VersionStats(
    chapters: numbers.length + unnumbered,
    last: numbers.isEmpty ? null : numbers.reduce((a, b) => a > b ? a : b),
    missing: gaps.fold(0, (n, r) => n + r.$2 - r.$1 + 1),
    updated: updated ?? g.posted,
    language: langs.isEmpty ? '' : (langs.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).first.key,
    pages: g.pages,
    px: p.px,
    broken: p.broken,
    slow: p.slow,
  );
}

/// The chapters [filter] shows, read or not, saved or not.
List<Chapter> readable(Gallery series, ChapterFilter filter) =>
    pickChapters(series.chapters, filter.copyWith(read: 'all', saved: 'all'), (c) => c, isRead: (_) => false, isSaved: (_) => false);

/// The chapter to take a sample page from: the latest, as the site uploads now.
Chapter? sampleChapter(Gallery series, ChapterFilter filter) =>
    readable(series, filter).fold<Chapter?>(null, (best, c) => best == null || (c.number ?? -1) > (best.number ?? -1) ? c : best);

/// Pages to try for a sample, in order: one from the middle (first pages are often covers or
/// credits), then the first.
List<int> samplePages(int pages) => {if (pages >= 3) pages ~/ 2, if (pages == 0) 1, 0}.toList();

/// How [rankVersions] orders copies.
class VersionRanking {
  /// `complete`: most chapters first; `fresh`: most recently updated first; `quality`: sharpest
  /// pages first.
  final String by;

  /// Source ids or names, lower case.
  final Set<String> prefer, avoid;
  const VersionRanking({this.by = 'complete', this.prefer = const {}, this.avoid = const {}});
}

/// Best first. Avoided sources go last, then copies whose pages didn't load; a preferred one goes
/// first among copies that are as complete (or as fresh, or as sharp). Sizes within 15% count as
/// the same: sites recompress.
List<(Gallery, VersionStats)> rankVersions(List<(Gallery, VersionStats)> copies, VersionRanking r,
    {String Function(String source)? nameOf}) {
  bool inSet(Set<String> s, Gallery g) => s.contains(g.source.toLowerCase()) || s.contains(nameOf?.call(g.source).toLowerCase());
  int day(DateTime? d) => d == null ? 0 : d.millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
  int size(VersionStats s) => s.chapters > 0 ? s.chapters : s.pages;
  int sharp(VersionStats s) => s.px <= 0 ? 0 : (math.log(s.px) / math.log(1.15)).floor();
  final order = {for (final (i, c) in copies.indexed) c.$1: i};
  int compare((Gallery, VersionStats) a, (Gallery, VersionStats) b) {
    final (ga, sa) = a;
    final (gb, sb) = b;
    final steps = <int>[
      (inSet(r.avoid, ga) ? 1 : 0).compareTo(inSet(r.avoid, gb) ? 1 : 0),
      (sa.broken ? 1 : 0).compareTo(sb.broken ? 1 : 0),
      if (r.by == 'fresh') day(sb.updated).compareTo(day(sa.updated)),
      if (r.by == 'quality') sharp(sb).compareTo(sharp(sa)),
      size(sb).compareTo(size(sa)),
      (inSet(r.prefer, ga) ? 0 : 1).compareTo(inSet(r.prefer, gb) ? 0 : 1),
      sharp(sb).compareTo(sharp(sa)),
      (sb.last ?? 0).compareTo(sa.last ?? 0),
      sa.missing.compareTo(sb.missing),
      day(sb.updated).compareTo(day(sa.updated)),
      (sa.slow ? 1 : 0).compareTo(sb.slow ? 1 : 0),
      order[ga]!.compareTo(order[gb]!),
    ];
    return steps.firstWhere((s) => s != 0, orElse: () => 0);
  }

  return [...copies]..sort(compare);
}

/// "Name, other" → {"name", "other"}.
Set<String> sourceList(String text) =>
    {for (final s in text.split(',')) if (s.trim().toLowerCase() case final t when t.isNotEmpty) t};
