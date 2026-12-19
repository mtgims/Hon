import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;

import 'chapter_filter.dart';
import 'models.dart';
import 'telemetry.dart';

/// Copies of one title on several sources, from an all-sources search.

const _accents = {
  'á': 'a', 'à': 'a', 'ä': 'a', 'â': 'a', 'ã': 'a', 'å': 'a', 'é': 'e', 'è': 'e', 'ë': 'e', 'ê': 'e',
  'í': 'i', 'ì': 'i', 'ï': 'i', 'î': 'i', 'ó': 'o', 'ò': 'o', 'ö': 'o', 'ô': 'o', 'õ': 'o', 'ø': 'o',
  'ú': 'u', 'ù': 'u', 'ü': 'u', 'û': 'u', 'ū': 'u', 'ō': 'o', 'ā': 'a', 'ñ': 'n', 'ç': 'c', 'ß': 'ss',
};
final _brackets = RegExp(r'\([^)]*\)|\[[^\]]*\]|【[^】]*】');
final _notWord = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
/// Between the names in an alternative title: "Na Honjaman Level-Up; 나 혼자만 레벨업".
final altSeparators = RegExp(r'\s*(?:[;|\n]|\s/\s)\s*');

/// Bracketed words that say nothing about which work or edition it is: "(Official)", "[English]".
const _neutral = {
  'official', 'oficial', 'english', 'ingles', 'spanish', 'espanol', 'castellano', 'latino', 'en', 'es', 'raw', 'raws',
  'manga', 'manhwa', 'manhua', 'complete', 'completed', 'completo', 'finalizado', 'hd', 'scan', 'scans', 'sub',
};

final _plain = RegExp(r'^[\x00-\x7F]*$');

String _clean(String s) {
  final low = s.toLowerCase();
  return (_plain.hasMatch(low) ? low : low.split('').map((c) => _accents[c] ?? c).join()).replaceAll(_notWord, ' ').trim();
}

/// "Solo Leveling (Official)" and "solo-leveling" are the same key; "(Doujinshi)" or "[Web Novel]"
/// stay, since they name another work. Spaces don't count: sites split words their own way
/// ("The Extra'sAcademy", "Level Up" / "LevelUp", "Re:Zero" / "Re Zero").
String titleKey(String title) {
  // Best versions' language rows and the names search look the same titles up on every build.
  if (_keys.length > 20000) _keys.clear();
  return _keys[title] ??= _titleKey(title);
}

final _keys = <String, String>{};

String _titleKey(String title) {
  final key = _clean(title.replaceAllMapped(_brackets, (m) {
    final words = _clean(m[0]!).split(' ').where((w) => w.isNotEmpty);
    return words.every(_neutral.contains) ? ' ' : ' ${m[0]} ';
  }));
  return (key.isEmpty ? _clean(title) : key).replaceAll(' ', '');
}

/// The main title and each alternative one, as keys.
Set<String> titleKeys(Gallery g) => {
      for (final t in [g.title, ...g.titleAlt.split(altSeparators), for (final n in g.names) n.title])
        if (titleKey(t) case final k when k.length >= 3) k,
    };

const _editionWords = {
  'novel': 'novel', 'novela': 'novel', 'novels': 'novel', 'doujinshi': 'dj', 'doujin': 'dj', 'dj': 'dj',
  'color': 'color', 'colored': 'color', 'colour': 'color', 'coloured': 'color', 'coloreado': 'color', 'colorized': 'color',
  'anthology': 'anthology', 'antologia': 'anthology', 'oneshot': 'oneshot', 'webtoon': 'webtoon',
};

/// What kind of edition the main title says it is: a novel, a doujinshi, colored… Copies only match
/// their own kind (a colored edition's alternative title is often the plain one's name).
Set<String> edition(Gallery g) {
  final words = _clean(g.title).split(' ');
  return {
    for (final w in words) ?_editionWords[w],
    for (var i = 0; i + 1 < words.length; i++)
      if ('${words[i]} ${words[i + 1]}' case final two when two == 'one shot' || two == 'book version') two == 'one shot' ? 'oneshot' : 'book',
  };
}

final _parens = RegExp(r'\([^)]*\)');

const _notNames = {'studio', 'studios', 'desconocido', 'unknown', 'media', 'comics', 'webtoon', 'official'};

/// Author and artist names as loose word sets: "Urasawa Naoki" = "naoki urasawa", "Kentarou" =
/// "Kentaro", "Do Dang" = "Dangdo".
Set<String> authorWords(Gallery g) {
  final out = <String>{};
  for (final t in g.tags) {
    if (t.ns != 'author' && t.ns != 'artist') continue;
    final w = [
      for (final x in _clean(t.name.replaceAll(_parens, ' ')).split(' '))
        if (x.replaceAll('ou', 'o').replaceAll('uu', 'u') case final y when y.isNotEmpty && !_notNames.contains(y)) y,
    ];
    out.addAll(w.where((x) => x.length >= 3));
    for (var i = 0; i + 1 < w.length; i++) {
      out.addAll(['${w[i]}${w[i + 1]}', '${w[i + 1]}${w[i]}']);
    }
  }
  return out;
}

/// One title found on several sources: at most one copy each, in search order.
class VersionGroup {
  final List<Gallery> copies;
  const VersionGroup(this.copies);
  String get key => copies.first.key;
}

/// How [apart] stores two copies the user said are different titles.
String apartKey(Gallery a, Gallery b) => _apartKey(a.key, b.key);

String _apartKey(String a, String b) => a.compareTo(b) < 0 ? '$a|$b' : '$b|$a';

/// Results that share a title (or an alternative one) across two or more sources, the titles
/// near the top of a source's results first. [results] is source id → results in order; [apart]
/// holds [apartKey]s of copies never grouped together.
///
/// Names link copies, strongest first (main title to main title, then to an alternative one, then
/// alternative to alternative), unless the copies are different kinds (series or not, [edition]),
/// list authors without one in common, or the link would put two copies from one source together.
/// A name one source gives only as an alternative title to two of its titles (a franchise's) links
/// nothing; one that is a main title there links only the first title it heads.
List<VersionGroup> groupVersions(Map<String, List<Gallery>> results, {Set<String> apart = const {}}) {
  final copies = [for (final l in results.values) ...l];
  final groups = groupFacts([for (final l in results.values) [for (final g in l) CopyFacts.of(g)]], apart);
  return [for (final l in groups) VersionGroup([for (final i in l) copies[i]])];
}

/// What grouping needs to know of a copy: worked out once per copy, and sendable to another
/// isolate.
class CopyFacts {
  CopyFacts(Gallery g)
      : key = g.key,
        source = g.source,
        series = g.isSeries,
        names = {for (final k in titleKeys(g)) k: k == titleKey(g.title)},
        authors = authorWords(g),
        kind = (edition(g).toList()..sort()).join(',');

  /// [g]'s, worked out once: a search's copies are read again each time an answer comes in.
  static CopyFacts of(Gallery g) => _of[g] ??= CopyFacts(g);
  static final _of = Expando<CopyFacts>();

  final String key, source, kind;
  final bool series;

  /// Each title key, and whether it's the main title's.
  final Map<String, bool> names;
  final Set<String> authors;
}

/// [groupVersions] of [bySources], each source's copies in order: each group as indexes into all
/// the copies in that order.
List<List<int>> groupFacts(List<List<CopyFacts>> bySources, Set<String> apart) {
  final copies = <CopyFacts>[], rank = <int>[];
  for (final list in bySources) {
    for (final (i, g) in list.indexed) {
      copies.add(g);
      rank.add(i);
    }
  }
  // Names per copy: key → main title or not.
  final names = [for (final c in copies) {...c.names}];
  final banned = <String>{};
  final bySource = <String, Map<String, List<int>>>{};
  for (final (i, g) in copies.indexed) {
    for (final k in names[i].keys) {
      bySource.putIfAbsent(g.source, () => {}).putIfAbsent(k, () => []).add(i);
    }
  }
  for (final keys in bySource.values) {
    for (final MapEntry(key: k, value: holders) in keys.entries) {
      if (holders.length < 2) continue;
      final main = holders.where((i) => names[i][k]!).firstOrNull;
      if (main == null) {
        banned.add(k);
      } else {
        for (final i in holders) {
          if (i != main) names[i].remove(k);
        }
      }
    }
  }
  final holders = <String, List<int>>{};
  for (final (i, n) in names.indexed) {
    for (final k in n.keys) {
      if (!banned.contains(k)) holders.putIfAbsent(k, () => []).add(i);
    }
  }
  final edges = <(int, int, int)>[];
  for (final MapEntry(key: k, value: l) in holders.entries) {
    for (var a = 0; a < l.length; a++) {
      for (var b = a + 1; b < l.length; b++) {
        final i = l[a], j = l[b];
        if (copies[i].source == copies[j].source || copies[i].series != copies[j].series) continue;
        edges.add((i, j, (names[i][k]! ? 0 : 1) + (names[j][k]! ? 0 : 1)));
      }
    }
  }
  edges.sort((x, y) => x.$3.compareTo(y.$3));
  // Each copy's links, strongest first: looking them up in all edges per copy took seconds with
  // a hundred sources.
  final links = [for (var i = 0; i < copies.length; i++) <(int, int)>[]];
  for (final (a, b, w) in edges) {
    links[a].add((b, w));
    links[b].add((a, w));
  }

  final parent = List<int>.generate(copies.length, (i) => i);
  int root(int i) => parent[i] == i ? i : parent[i] = root(parent[i]);
  final members = [for (var i = 0; i < copies.length; i++) [i]];
  final authors = [for (final c in copies) c.authors];
  final kinds = [for (final c in copies) c.kind];
  bool fits(int a, int b) {
    if (a == b || kinds[a] != kinds[b]) return false;
    if (authors[a].isNotEmpty && authors[b].isNotEmpty && !authors[a].any(authors[b].contains)) return false;
    final sources = {for (final m in members[a]) copies[m].source};
    if (members[b].any((m) => sources.contains(copies[m].source))) return false;
    return apart.isEmpty || !members[a].any((x) => members[b].any((y) => apart.contains(_apartKey(copies[x].key, copies[y].key))));
  }

  void join(int a, int b) {
    parent[b] = a;
    members[a].addAll(members[b]);
    authors[a] = {...authors[a], ...authors[b]};
  }

  // Copies that list authors first; a copy without them could otherwise tie two groups' fate to
  // whichever it met first.
  final credited = [for (final c in copies) c.authors.isNotEmpty];
  for (final (i, j, _) in edges) {
    if (credited[i] && credited[j] && fits(root(i), root(j))) join(root(i), root(j));
  }
  // Then each of the others joins the group it links to most, by its strongest names.
  for (var i = 0; i < copies.length; i++) {
    if (credited[i]) continue;
    final votes = <int, (int, int)>{};
    for (final (other, w) in links[i]) {
      if (!credited[other]) continue;
      final r = root(other);
      final (bw, n) = votes[r] ?? (9, 0);
      votes[r] = (math.min(bw, w), n + 1);
    }
    final pick = (votes.entries.where((e) => fits(e.key, root(i))).toList()
          ..sort((x, y) => x.value.$1 != y.value.$1 ? x.value.$1.compareTo(y.value.$1) : y.value.$2.compareTo(x.value.$2)))
        .firstOrNull;
    if (pick != null) join(pick.key, root(i));
  }
  for (final (i, j, _) in edges) {
    if (fits(root(i), root(j))) join(root(i), root(j));
  }
  final groups = <int, List<int>>{};
  for (var i = 0; i < copies.length; i++) {
    groups.putIfAbsent(root(i), () => []).add(i);
  }
  final out = [for (final l in groups.values) if (l.length >= 2) l];
  int best(List<int> l) => l.map((i) => rank[i]).reduce(math.min);
  out.sort((a, b) {
    final r = best(a).compareTo(best(b));
    return r != 0 ? r : b.length.compareTo(a.length);
  });
  return out;
}

/// [groupVersions] of an all-sources search as its sources answer. Each copy's [CopyFacts] are
/// worked out once, and the grouping runs on another isolate, one at a time, on the latest
/// results only: on the UI thread it took 13 ms a time with 160 sources, once per answer.
/// [changed] is told when new [groups] are in.
class VersionGrouping {
  VersionGrouping({required this.changed, this.away = true});
  final void Function() changed;

  /// Off, it groups at once on this isolate, for widget tests, whose fake clock never lets
  /// another isolate answer.
  final bool away;

  List<VersionGroup> groups = const [];

  Map<String, List<Gallery>> _results = const {};
  Set<String> _apart = const {};
  ({List<Gallery> copies, List<List<CopyFacts>> facts, Set<String> apart})? _next;
  var _running = false, _disposed = false;
  _Grouper? _grouper;

  /// Groups [results] (source id → its results in order) unless they're the same copies as last
  /// time. Cheap to call on every build.
  void update(Map<String, List<Gallery>> results, Set<String> apart) {
    if (_disposed || _same(results, apart)) return;
    _results = results;
    _apart = {...apart};
    final copies = [for (final l in results.values) ...l];
    final facts = [
      for (final l in results.values) [for (final g in l) CopyFacts.of(g)],
    ];
    if (!away) {
      groups = _groupsOf(groupFacts(facts, _apart), copies);
      return;
    }
    _next = (copies: copies, facts: facts, apart: _apart);
    if (!_running) unawaited(_run());
  }

  Future<void> _run() async {
    _running = true;
    try {
      while (!_disposed) {
        final n = _next;
        if (n == null) break;
        _next = null;
        final List<List<int>> found;
        try {
          final g = _grouper ??= _Grouper();
          found = await Telemetry.span('group', () => g.group(n.facts, n.apart), {'copies': n.copies.length});
        } catch (_) {
          // The last groups stay up, and the next answer tries again with a new isolate, which
          // can't have missed any copy's facts.
          _grouper?.close();
          _grouper = null;
          continue;
        }
        if (_disposed) return;
        groups = _groupsOf(found, n.copies);
        changed();
      }
    } finally {
      _running = false;
    }
  }

  bool _same(Map<String, List<Gallery>> results, Set<String> apart) {
    bool sameList(List<Gallery>? a, List<Gallery> b) {
      if (a == null || a.length != b.length) return false;
      for (var i = 0; i < b.length; i++) {
        if (!identical(a[i], b[i])) return false;
      }
      return true;
    }

    return _apart.length == apart.length &&
        _apart.containsAll(apart) &&
        _results.length == results.length &&
        results.entries.every((e) => sameList(_results[e.key], e.value));
  }

  void dispose() {
    _disposed = true;
    _grouper?.close();
  }
}

/// [groupFacts] on an isolate of its own that keeps every copy's facts it was sent: a search
/// regroups on each answer, and sending every copy's facts each time cost the UI thread more
/// than grouping them did. Each grouping sends only copies it hasn't seen, and the order as
/// numbers.
class _Grouper {
  final _ids = Expando<int>();
  var _sent = 0;
  final _replies = ReceivePort();
  late final Future<SendPort> _port = () async {
    final ready = ReceivePort();
    await Isolate.spawn(_groupWorker, (ready.sendPort, _replies.sendPort));
    return await ready.first as SendPort;
  }();
  late final _answers = StreamIterator(_replies);

  Future<List<List<int>>> group(List<List<CopyFacts>> bySources, Set<String> apart) async {
    final fresh = <CopyFacts>[];
    final order = [
      for (final l in bySources)
        [
          for (final f in l)
            _ids[f] ??= () {
              fresh.add(f);
              return _sent++;
            }(),
        ],
    ];
    (await _port).send((fresh, order, apart));
    if (!await _answers.moveNext()) throw StateError('The grouping isolate is gone');
    final found = _answers.current;
    if (found is! List<List<int>>) throw StateError('$found');
    return found;
  }

  void close() {
    unawaited(_port.then((p) => p.send(null), onError: (_) {}));
    unawaited(_answers.cancel());
  }
}

void _groupWorker((SendPort, SendPort) ports) {
  final (ready, replies) = ports;
  final known = <CopyFacts>[];
  final inbox = ReceivePort();
  ready.send(inbox.sendPort);
  inbox.listen((m) {
    if (m is! (List<CopyFacts>, List<List<int>>, Set<String>)) {
      inbox.close();
      return;
    }
    final (fresh, order, apart) = m;
    known.addAll(fresh);
    try {
      replies.send(groupFacts([for (final l in order) [for (final i in l) known[i]]], apart));
    } catch (e) {
      replies.send('$e');
    }
  });
}

List<VersionGroup> _groupsOf(List<List<int>> found, List<Gallery> copies) => [
      for (final l in found) VersionGroup([for (final i in l) copies[i]]),
    ];


/// One title's copies in one language, for picking the best of them to read in it.
class LanguageRow {
  /// A base code ("es"); empty when no copy says.
  final String language;
  final VersionGroup group;
  const LanguageRow(this.language, this.group);
  String get key => '${group.key}|$language';
}

/// [gr] split by the language each copy's chapters are in ([languagesOf]: base codes, null or
/// empty when unknown), a copy with chapters in several in each of them. The user's languages
/// ([mine], in order) come first; then the language of the copies titled as [query]; then the
/// language most copies are in. Only languages with two copies or more make a row (one copy is
/// nothing to choose from); copies of unknown language join the first row.
List<LanguageRow> languageRows(VersionGroup gr, Set<String>? Function(Gallery) languagesOf, {List<String> mine = const [], String query = ''}) {
  final by = <String, List<Gallery>>{};
  final unknown = <Gallery>[];
  final key = titleKey(query);
  final asked = <String, int>{};
  for (final g in gr.copies) {
    final l = languagesOf(g) ?? const {};
    if (l.isEmpty) unknown.add(g);
    for (final x in l) {
      by.putIfAbsent(x, () => []).add(g);
      if (key.length >= 3 && titleKey(g.title) == key) asked[x] = (asked[x] ?? 0) + 1;
    }
  }
  if (by.isEmpty) return [LanguageRow('', gr)];
  final seen = by.keys.toList();
  int rank(String l) => mine.contains(l) ? mine.indexOf(l) : mine.length;
  final order = [...seen]..sort((a, b) {
      final steps = [
        rank(a).compareTo(rank(b)),
        (asked[b] ?? 0).compareTo(asked[a] ?? 0),
        by[b]!.length.compareTo(by[a]!.length),
        seen.indexOf(a).compareTo(seen.indexOf(b)),
      ];
      return steps.firstWhere((s) => s != 0, orElse: () => 0);
    });
  final rows = [for (final l in order) if (by[l]!.length >= 2) l];
  // Copies of unknown language join the first row of two known copies or, when there's none, the
  // first language's one copy.
  final joins = rows.isNotEmpty ? rows.first : (by[order.first]!.length + unknown.length >= 2 ? order.first : null);
  return [
    for (final l in [...rows, if (rows.isEmpty && joins != null) joins])
      LanguageRow(l, VersionGroup([for (final g in gr.copies) if (by[l]!.contains(g) || (l == joins && unknown.contains(g))) g])),
  ];
}

/// What a copy holds, counting only chapters the user's chapter filter shows (a chapter not in
/// their language is missing for them).
class VersionStats {
  /// Chapters, one per whole number when they have numbers.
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

/// "es-419" → "es".
String baseLanguage(String code) => code.toLowerCase().split(_subtag).first;
final _subtag = RegExp('[-_]');

/// The languages [g]'s chapters name, as base codes. Kept by chapter list: a series page that
/// comes in parts gets a new list for each.
Set<String> chapterLanguages(Gallery g) =>
    _chapterLanguages[g.chapters] ??= {for (final c in g.chapters) if (c.language.isNotEmpty) baseLanguage(c.language)};
final _chapterLanguages = Expando<Set<String>>();

/// [languages] (base codes, like Browse's My languages) count when [filter] names none.
VersionStats versionStats(Gallery g, ChapterFilter filter, {PageProbe? probe, Set<String> languages = const {}}) {
  final p = probe ?? (px: 0, broken: false, slow: false);
  if (!g.isSeries) return VersionStats(pages: g.pages, updated: g.posted, px: p.px, broken: p.broken, slow: p.slow);
  // As the series' own codes ("es-419" for "es"), before one upload per number is picked: picked
  // first, a number's Russian upload could win and then not count.
  final f = filter.languages.isEmpty && languages.isNotEmpty
      ? filter.copyWith(languages: {...languages, for (final c in g.chapters) if (c.language.isNotEmpty && languages.contains(baseLanguage(c.language))) c.language})
      : filter;
  final shown = readable(g, f);
  // Whole numbers: some sites number a chapter's parts 12.1, 12.2…
  final numbers = {for (final c in shown) if (c.number != null) c.number!};
  final whole = {for (final n in numbers) n.floor()};
  final unnumbered = shown.where((c) => c.number == null).length;
  DateTime? updated;
  final langs = <String, int>{};
  for (final c in shown) {
    if (c.posted != null && (updated == null || c.posted!.isAfter(updated))) updated = c.posted;
    if (c.language.isNotEmpty) langs[c.language] = (langs[c.language] ?? 0) + 1;
  }
  final gaps = chapterGaps(numbers);
  return VersionStats(
    chapters: whole.length + unnumbered,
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

  /// The user's, as base codes: copies in them go first.
  final Set<String> languages;
  const VersionRanking({this.by = 'complete', this.prefer = const {}, this.avoid = const {}, this.languages = const {}});
}

/// Best first. Avoided sources go last, then copies whose pages didn't load, then those not in the
/// user's languages; a preferred one goes
/// first among copies that are as complete (or as fresh, or as sharp). Sizes within 15% count as
/// the same: sites recompress.
List<(Gallery, VersionStats)> rankVersions(List<(Gallery, VersionStats)> copies, VersionRanking r,
    {String Function(String source)? nameOf, List<String> Function(String source)? languagesOf}) {
  // 0 in the user's languages, 1 unknown, 2 another.
  int lang((Gallery, VersionStats) c) {
    if (r.languages.isEmpty) return 0;
    final l = c.$2.language.isNotEmpty ? [c.$2.language] : languagesOf?.call(c.$1.source) ?? const [];
    return l.isEmpty ? 1 : l.any((x) => r.languages.contains(baseLanguage(x))) ? 0 : 2;
  }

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
      lang(a).compareTo(lang(b)),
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
