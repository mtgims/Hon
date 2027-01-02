import 'dart:collection';
import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show setEquals;

import 'chapter_filter.dart';
import 'fold.dart';
import 'models.dart';
import 'page_check.dart' show PageProbe;
import 'telemetry.dart';

/// Copies of one title on several sources, from an all-sources search.

final _brackets = RegExp(r'\([^)]*\)|\[[^\]]*\]|【[^】]*】');
final _notWord = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
/// Between the names in an alternative title: "Na Honjaman Level-Up; 나 혼자만 레벨업".
final altSeparators = RegExp(r'\s*(?:[;|\n]|\s/\s)\s*');

/// Bracketed words that say nothing about which work or edition it is: "(Official)", "[English]".
const _neutral = {
  'official', 'oficial', 'english', 'ingles', 'spanish', 'espanol', 'castellano', 'latino', 'en', 'es', 'raw', 'raws',
  'korean', 'japanese', 'chinese', 'french', 'german', 'deutsch', 'italian', 'portuguese', 'russian', 'polish', 'turkish', 'arabic',
  'indonesian', 'thai', 'vietnamese', 'manga', 'manhwa', 'manhua', 'complete', 'completed', 'completo', 'finalizado', 'hd', 'scan', 'scans', 'sub',
};

String _clean(String s) => fold(s).replaceAll(_notWord, ' ').trim();

/// "Solo Leveling (Official)" and "solo-leveling" are the same key; "(Doujinshi)" or "[Web Novel]"
/// stay, since they name another work. Spaces don't count: sites split words their own way
/// ("The Extra'sAcademy", "Level Up" / "LevelUp", "Re:Zero" / "Re Zero").
String titleKey(String title) {
  // Best versions' language rows and the names it searches by look the same titles up in every
  // batch of a search.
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

/// The main title and each alternative one.
Iterable<String> namesOf(Gallery g) => [g.title, ...g.titleAlt.split(altSeparators), for (final n in g.names) n.title];

/// [namesOf], as keys.
Set<String> titleKeys(Gallery g) => {
      for (final t in namesOf(g))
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

/// One title found on several sources, in search order. One copy each, unless a source lists it
/// twice, once under each of its names.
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
/// list authors without one in common (and share fewer than three names, or end on other
/// chapters), or the link would put two copies from one source together that aren't the same title
/// listed twice ([CopyFacts.twin]).
/// A name one source gives only as an alternative title to two of its titles of one kind (a
/// franchise's) links only the copies it heads; one that is a main title there links only the
/// first title it heads.
List<VersionGroup> groupVersions(Map<String, List<Gallery>> results, {Set<String> apart = const {}}) {
  final copies = [for (final l in results.values) ...l];
  final groups = groupFacts([for (final l in results.values) [for (final g in l) CopyFacts(g)]], apart);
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
        main = titleKey(g.title),
        authors = authorWords(g),
        last = g.chapters.fold(0, (n, c) => math.max(n, c.number ?? 0)),
        kind = (edition(g).toList()..sort()).join(',');

  final String key, source, kind, main;
  final bool series;

  /// The highest chapter number, 0 while its series page isn't in.
  final double last;

  /// Each title key, and whether it's the main title's.
  final Map<String, bool> names;
  final Set<String> authors;

  /// Whether [o], from the same source, is the same title listed a second time under another of
  /// its names: one gives the other's name as its own, an author made both, and both reach about
  /// the same chapter. A sequel or a side story fails one of those; short ones often don't, so
  /// then each must give the other's name.
  bool twin(CopyFacts o) {
    final its = names.containsKey(o.main), mine = o.names.containsKey(main);
    return (tells(o) ? its || mine : its && mine) && authors.any(o.authors.contains) && reaches(o);
  }

  /// Whether both are known to reach about the same chapter.
  bool reaches(CopyFacts o) => last > 0 && (last - o.last).abs() <= math.max(last, o.last) * 0.05;

  /// Whether both are long enough that ending on the same chapter says they're one title: many
  /// short works end on chapter 1 or 5.
  bool tells(CopyFacts o) => math.min(last, o.last) >= 20;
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
  final franchise = <String>{};
  // By kind too: an edition never joins another kind, so it says nothing about their names.
  final bySource = <(String, bool, String), Map<String, List<int>>>{};
  for (final (i, g) in copies.indexed) {
    for (final k in names[i].keys) {
      bySource.putIfAbsent((g.source, g.series, g.kind), () => {}).putIfAbsent(k, () => []).add(i);
    }
  }
  for (final keys in bySource.values) {
    for (final MapEntry(key: k, value: holders) in keys.entries) {
      if (holders.length < 2) continue;
      final main = holders.where((i) => names[i][k]!).firstOrNull;
      if (main == null) {
        if (!holders.skip(1).every((i) => copies[holders.first].twin(copies[i]))) franchise.add(k);
      } else {
        for (final i in holders) {
          if (i != main && !copies[main].twin(copies[i])) names[i].remove(k);
        }
      }
    }
  }
  final holders = <String, List<int>>{};
  for (final (i, n) in names.indexed) {
    for (final k in n.keys) {
      if (n[k]! || !franchise.contains(k)) holders.putIfAbsent(k, () => []).add(i);
    }
  }
  final edges = <(int, int, int)>[];
  final shared = <(int, int), int>{};
  for (final MapEntry(key: k, value: l) in holders.entries) {
    for (var a = 0; a < l.length; a++) {
      for (var b = a + 1; b < l.length; b++) {
        final i = l[a], j = l[b];
        if (copies[i].series != copies[j].series || (copies[i].source == copies[j].source && !copies[i].twin(copies[j]))) continue;
        edges.add((i, j, (names[i][k]! ? 0 : 1) + (names[j][k]! ? 0 : 1)));
        if (copies[i].authors.isNotEmpty && copies[j].authors.isNotEmpty) shared.update((i, j), (n) => n + 1, ifAbsent: () => 1);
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

  // Sites credit pen names or real ones ("SoonQ", "Kwon Sun-gyu"), so other authors don't mean
  // another work when this much else is the same.
  final sure = [for (var i = 0; i < copies.length; i++) <int>[]];
  for (final MapEntry(key: (i, j), value: n) in shared.entries) {
    if (n < 3 || !copies[i].reaches(copies[j]) || !copies[i].tells(copies[j])) continue;
    sure[i].add(j);
    sure[j].add(i);
  }

  final parent = List<int>.generate(copies.length, (i) => i);
  int root(int i) => parent[i] == i ? i : parent[i] = root(parent[i]);
  final members = [for (var i = 0; i < copies.length; i++) [i]];
  final authors = [for (final c in copies) c.authors];
  final kinds = [for (final c in copies) c.kind];
  bool fits(int a, int b) {
    if (a == b || kinds[a] != kinds[b]) return false;
    if (authors[a].isNotEmpty && authors[b].isNotEmpty && !authors[a].any(authors[b].contains) &&
        !members[a].any((m) => sure[m].any((o) => root(o) == b))) {
      return false;
    }
    final held = <String, List<int>>{};
    for (final m in members[a]) {
      (held[copies[m].source] ??= []).add(m);
    }
    if (members[b].any((m) => held[copies[m].source]?.any((x) => !copies[x].twin(copies[m])) ?? false)) return false;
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

/// How close a title's names are to what was searched. Sites match words their own way ("latina
/// saga" finds Vinland Saga), so their order alone says little about what was meant.
class NameMatch {
  NameMatch(String query)
      : _key = titleKey(query),
        _words = _wordsOf(query);
  final String _key;
  final Set<String> _words;
  final _of = HashMap<Gallery, int>.identity();

  static Set<String> _wordsOf(String s) => {for (final w in _clean(s).split(' ')) if (w.isNotEmpty) w};

  /// [groups] with the closest names first, those as close in the order they came.
  List<VersionGroup> order(List<VersionGroup> groups) {
    if (_key.isEmpty) return groups;
    final by = [for (var i = 0; i <= _far; i++) <VersionGroup>[]];
    for (final gr in groups) {
      by[_rank(gr)].add(gr);
    }
    return [for (final l in by) ...l];
  }

  /// The one of [groups] that was meant: closer than every other, a novel or another edition of
  /// it aside. Null when several are as close ("saga"), or none is. [alone]: copies in no group,
  /// for a title only one source found, which counts when it's closer than every group.
  VersionGroup? meant(List<VersionGroup> groups, [Iterable<Gallery> alone = const []]) {
    if (_key.length < 3) return null;
    var (best, l) = _closest(groups, _far);
    final (near, ones) = _closest([for (final g in alone) VersionGroup([g])], best);
    if (near < best) l = ones;
    if (l.length > 1) l = [for (final gr in l) if (edition(gr.copies.first).isEmpty) gr];
    return l.length == 1 ? l.single : null;
  }

  /// The closest of [groups] and how close they are, when closer than [than].
  (int, List<VersionGroup>) _closest(List<VersionGroup> groups, int than) {
    var best = than, l = <VersionGroup>[];
    for (final gr in groups) {
      final r = _rank(gr);
      if (r < best) (best, l) = (r, []);
      if (r == best && r < than) l.add(gr);
    }
    return (best, l);
  }

  /// The name of [g] that has every word searched.
  String? holding(Gallery g) => namesOf(g).where((n) => _holds(titleKey(n), n)).firstOrNull;

  int _rank(VersionGroup gr) => gr.copies.fold(_far, (best, g) => math.min(best, closeness(g)));

  static const _far = 5;

  /// Whether [g] is titled as searched, by any of its names, but for a typo.
  bool named(Gallery g) => closeness(g) <= 2;

  /// Whether no name of [g] has what was searched.
  bool far(Gallery g) => closeness(g) >= _far;

  /// 0 when the main title is what was searched, 1 when another name is, 2 when a name is but for
  /// a typo, 3 when one has all of it, 4 when one does but for typos, else [_far].
  int closeness(Gallery g) => _of[g] ??= _closeness(g);

  int _closeness(Gallery g) {
    if (titleKey(g.title) == _key) return 0;
    var best = _far;
    for (final n in namesOf(g)) {
      final key = titleKey(n);
      if (key == _key) return 1;
      if (best > 2 && _typo(_key, key)) best = 2;
      if (best > 3 && _holds(key, n)) best = 3;
      if (best > 4 && _words.isNotEmpty) {
        final words = _wordsOf(n);
        if (_words.every((q) => words.any((w) => _typo(q, w)))) best = 4;
      }
    }
    return best;
  }

  bool _holds(String key, String name) => key.startsWith(_key) || (_words.isNotEmpty && _wordsOf(name).containsAll(_words));

  /// Whether [a] is [b] but for a letter or two wrong, missing or extra: none in a short word,
  /// where one makes another word.
  static bool _typo(String a, String b) {
    if (a == b) return true;
    final most = a.length < 4 ? 0 : (a.length < 8 ? 1 : 2);
    if ((a.length - b.length).abs() > most) return false;
    var row = [for (var j = 0; j <= b.length; j++) j];
    for (var i = 1; i <= a.length; i++) {
      final next = [i];
      for (var j = 1; j <= b.length; j++) {
        next.add(math.min(math.min(row[j], next[j - 1]) + 1, row[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)));
      }
      row = next;
    }
    return row.last <= most;
  }
}

/// [groupVersions] of an all-sources search as its sources answer, on another isolate, one at a
/// time, on the latest copies only: on the UI thread it took 13 ms a time with 160 sources.
/// [changed] is told when new [groups] are in.
class VersionGrouping {
  VersionGrouping({required this.changed, this.away = true});
  final void Function() changed;

  /// Off, it groups at once on this isolate, for widget tests, whose fake clock never lets
  /// another isolate answer.
  final bool away;

  List<VersionGroup> groups = const [];

  /// Whether copies it was given aren't in [groups] yet.
  bool get busy => _running || _next != null;

  ({List<List<(Gallery, CopyFacts)>> bySource, Set<String> apart})? _next;
  var _running = false, _disposed = false;
  _Grouper? _grouper;

  /// Groups [bySource], each source's copies in order with their facts. A source whose list is
  /// the same object as last time costs nothing.
  void update(List<List<(Gallery, CopyFacts)>> bySource, Set<String> apart) {
    if (_disposed) return;
    if (!away) {
      groups = _groupsOf(groupFacts([for (final l in bySource) [for (final (_, f) in l) f]], apart), bySource);
      return;
    }
    _next = (bySource: bySource, apart: apart);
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
          found = await Telemetry.span('group', () => g.group(n.bySource, n.apart), {'sources': n.bySource.length});
        } catch (_) {
          // The last groups stay up, and the next answer tries again with a new isolate, which
          // can't have missed any copy's facts.
          _grouper?.close();
          _grouper = null;
          continue;
        }
        if (_disposed) return;
        groups = _groupsOf(found, n.bySource);
        changed();
      }
    } finally {
      _running = false;
    }
  }

  void dispose() {
    _disposed = true;
    _grouper?.close();
  }
}

/// [groupFacts] on an isolate of its own that keeps every copy's facts it was sent: a search
/// regroups on each answer, and sending every copy's facts each time cost the UI thread more
/// than grouping them did. Each grouping sends only the sources whose list changed, their copies
/// as numbers, and the facts of those it hasn't seen.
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

  /// What the isolate has of each source, by its place.
  var _has = const <List<(Gallery, CopyFacts)>>[];

  Future<List<List<int>>> group(List<List<(Gallery, CopyFacts)>> bySource, Set<String> apart) async {
    final fresh = <CopyFacts>[];
    final changed = {
      for (final (i, l) in bySource.indexed)
        if (i >= _has.length || !identical(l, _has[i]))
          i: [
            for (final (_, f) in l)
              _ids[f] ??= () {
                fresh.add(f);
                return _sent++;
              }(),
          ],
    };
    _has = bySource;
    (await _port).send((fresh, bySource.length, changed, apart));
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
  var bySource = <List<CopyFacts>>[];
  final inbox = ReceivePort();
  ready.send(inbox.sendPort);
  inbox.listen((m) {
    if (m is! (List<CopyFacts>, int, Map<int, List<int>>, Set<String>)) {
      inbox.close();
      return;
    }
    final (fresh, sources, changed, apart) = m;
    known.addAll(fresh);
    bySource = [
      for (var i = 0; i < sources; i++)
        if (changed[i] case final l?) [for (final id in l) known[id]] else bySource[i],
    ];
    try {
      replies.send(groupFacts(bySource, apart));
    } catch (e) {
      replies.send('$e');
    }
  });
}

List<VersionGroup> _groupsOf(List<List<int>> found, List<List<(Gallery, CopyFacts)>> bySource) {
  final copies = [for (final l in bySource) for (final (g, _) in l) g];
  return [
    for (final l in found) VersionGroup([for (final i in l) copies[i]]),
  ];
}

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
/// nothing to choose from) unless [least] is 1; copies of unknown language join the first row.
List<LanguageRow> languageRows(VersionGroup gr, Set<String>? Function(Gallery) languagesOf,
    {List<String> mine = const [], String query = '', int least = 2}) {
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
  final rows = [for (final l in order) if (by[l]!.length >= least) l];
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

  /// How many pixels wide its pages are; 0 when unknown.
  final int px;

  /// Its sample pages didn't load, or one was slow to.
  final bool broken, slow;
  const VersionStats(
      {this.chapters = 0, this.last, this.missing = 0, this.updated, this.language = '', this.pages = 0, this.px = 0, this.broken = false, this.slow = false});

  /// The same chapters, with what sample pages showed.
  VersionStats withPages(PageProbe p) => VersionStats(
      chapters: chapters, last: last, missing: missing, updated: updated, language: language, pages: pages, px: p.px, broken: p.broken, slow: p.slow);
}

/// "es-419" → "es".
String baseLanguage(String code) => code.toLowerCase().split(_subtag).first;
final _subtag = RegExp('[-_]');

/// The languages [g]'s chapters name, as base codes.
Set<String> chapterLanguages(Gallery g) => {for (final l in _codesOf(g)) baseLanguage(l)};

/// The languages of [g]'s chapters, as its source writes them.
Set<String> _codesOf(Gallery g) => {for (final c in g.chapters) if (c.language.isNotEmpty) c.language};

/// [languages] (base codes, like Browse's My languages) count when [filter] names none.
VersionStats versionStats(Gallery g, ChapterFilter filter, {PageProbe? probe, Set<String> languages = const {}}) {
  final p = probe ?? (px: 0, broken: false, slow: false);
  if (!g.isSeries) return VersionStats(pages: g.pages, updated: g.posted, px: p.px, broken: p.broken, slow: p.slow);
  // As the series' own codes ("es-419" for "es"), before one upload per number is picked: picked
  // first, a number's Russian upload could win and then not count.
  final f = filter.languages.isEmpty && languages.isNotEmpty
      ? filter.copyWith(languages: {...languages, for (final l in _codesOf(g)) if (languages.contains(baseLanguage(l))) l})
      : filter;
  final shown = _numbered(readable(g, f));
  // Whole numbers: some sites number a chapter's parts 12.1, 12.2…
  final numbers = numbersInOrder([for (final c in shown) ?c.number]);
  var whole = 0;
  for (var i = 0; i < numbers.length; i++) {
    if (i == 0 || numbers[i].floor() != numbers[i - 1].floor()) whole++;
  }
  final unnumbered = shown.where((c) => c.number == null).length;
  DateTime? updated;
  final langs = <String, int>{};
  for (final c in shown) {
    if (c.posted != null && (updated == null || c.posted!.isAfter(updated))) updated = c.posted;
    if (c.language.isNotEmpty) langs[c.language] = (langs[c.language] ?? 0) + 1;
  }
  final gaps = chapterGaps(numbers);
  return VersionStats(
    chapters: whole + unnumbered,
    last: numbers.lastOrNull,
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

/// [chapters] without those whose number is wrong ([strayFrom]).
List<Chapter> _numbered(List<Chapter> chapters) {
  final stray = strayFrom([for (final c in chapters) ?c.number]);
  return stray == null ? chapters : [for (final c in chapters) if ((c.number ?? 0) < stray) c];
}

/// The chapters to take sample pages from, in order: the middle one, then one from each half. A
/// title's chapters can come from several uploaders, in sizes of their own, the latest above all:
/// that one is often a day old, or an extra.
List<Chapter> sampleChapters(Gallery series, ChapterFilter filter) {
  final shown = _numbered(readable(series, filter));
  final all = [for (final c in shown) if (c.number != null) c]..sort((a, b) => a.number!.compareTo(b.number!));
  final from = all.isEmpty ? shown : all;
  return from.isEmpty ? const [] : [for (final i in {from.length ~/ 2, from.length ~/ 4, from.length * 3 ~/ 4}) from[i]];
}

/// How copies are ordered, best first. Avoided sources go last, then copies whose pages didn't
/// load, then those not in the user's languages. A preferred one goes first among copies that are
/// as complete (or as new, or with pages as large).
class VersionRanking {
  /// `complete`: most chapters first; `fresh`: most recently updated first; `quality`: widest
  /// pages first.
  final String by;

  /// Source ids or names, lower case.
  final Set<String> prefer, avoid;

  /// The user's, as base codes: copies in them go first.
  final Set<String> languages;

  /// A source's name and its languages, by id.
  final String Function(String source)? nameOf;
  final List<String> Function(String source)? languagesOf;
  const VersionRanking(
      {this.by = 'complete', this.prefer = const {}, this.avoid = const {}, this.languages = const {}, this.nameOf, this.languagesOf});

  /// Whether [other] ranks the same copies alike.
  bool same(VersionRanking other) =>
      by == other.by && setEquals(prefer, other.prefer) && setEquals(avoid, other.avoid) && setEquals(languages, other.languages);

  bool _in(Set<String> s, Gallery g) => s.contains(g.source.toLowerCase()) || s.contains(nameOf?.call(g.source).toLowerCase());

  // 0 in the user's languages, 1 unknown, 2 another.
  int _language(Gallery g, VersionStats s) {
    if (languages.isEmpty) return 0;
    final l = s.language.isNotEmpty ? [s.language] : languagesOf?.call(g.source) ?? const [];
    return l.isEmpty ? 1 : l.any((x) => languages.contains(baseLanguage(x))) ? 0 : 2;
  }

  static int _day(DateTime? d) => d == null ? 0 : d.millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;

  /// In steps of 15%, so pages a site made a little smaller still count as the same.
  static int _width(VersionStats s) => s.px <= 0 ? 0 : (math.log(s.px) / math.log(1.15)).floor();

  /// What counts before the pages' width, and what counts after it: the lower the better, the
  /// first that differs decides.
  (List<num>, List<num>) _marks(Gallery g, VersionStats s) {
    final prefers = [_in(prefer, g) ? 0 : 1, s.missing];
    final size = s.chapters > 0 ? s.chapters : s.pages;
    final must = [_in(avoid, g) ? 1 : 0, s.broken ? 1 : 0, _language(g, s)];
    final rest = [-(s.last ?? 0), -_day(s.updated), s.slow ? 1 : 0];
    return switch (by) {
      'quality' => (must, [-size, ...prefers, ...rest]),
      'fresh' => ([...must, -_day(s.updated), -size, ...prefers], rest),
      _ => ([...must, -size, ...prefers], rest),
    };
  }

  static int _compare(List<num> a, List<num> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i].compareTo(b[i]) case final c when c != 0) return c;
    }
    return 0;
  }

  /// [copies], best first; those as good as each other keep their order.
  List<(Gallery, VersionStats)> rank(List<(Gallery, VersionStats)> copies) {
    final marks = [
      for (final (i, (g, s)) in copies.indexed)
        if (_marks(g, s) case (final before, final after)) (i, [...before, -_width(s), ...after, i]),
    ]..sort((a, b) => _compare(a.$2, b.$2));
    return [for (final (i, _) in marks) copies[i]];
  }

  /// Whether [a] is worth leaving [b] for, which being first of [rank] doesn't say: sites get a
  /// new chapter hours apart, and one more chapter is often only a chapter 0. [wider]: were its
  /// pages much wider.
  bool worthIt((Gallery, VersionStats) a, (Gallery, VersionStats) b, {DateTime? now, bool wider = false}) {
    final (ga, sa) = a;
    final (gb, sb) = b;
    List<num> must(Gallery g, VersionStats s) => [_in(avoid, g) ? 1 : 0, s.broken ? 1 : 0, _language(g, s)];
    if (_compare(must(ga, sa), must(gb, sb)) case final c when c != 0) return c < 0;
    final ahead = sa.updated == null || sb.updated == null ? 0 : _day(sa.updated) - _day(sb.updated);
    // Still coming out where it is, and stopped there, however its chapters are numbered.
    if (ahead <= -14 && _day(now ?? DateTime.now()) - _day(sb.updated) < 30) return false;
    final newer = ga.isSeries ? (sa.last ?? 0).floor() - (sb.last ?? 0).floor() : sa.pages - sb.pages;
    final filled = sb.missing - sa.missing, gain = newer + filled;
    if (newer < 0 || gain < 0) return false;
    // As many new gaps as new chapters: a stray number, or a list with holes.
    if (filled < 0 && -filled >= gain) return false;
    return filled > 0 ||
        gain >= 3 ||
        gain > 0 && ahead >= 14 ||
        sb.px > 0 && (wider || _wider(sa, sb)) ||
        _in(prefer, ga) && !_in(prefer, gb);
  }

  static bool _wider(VersionStats a, VersionStats b) => b.px > 0 && a.px >= b.px * 1.25;

  /// The one of [ranked] (from [rank]) to leave [mine] for, null when none is worth it; [mine]
  /// null: the title has to go. One more chapter than on other sites is often a day's lead, so
  /// much wider pages count for more. [held]: what the library's copy holds, which that never
  /// falls short of.
  (Gallery, VersionStats)? moveTo(List<(Gallery, VersionStats)> ranked, (Gallery, VersionStats)? mine, VersionStats held) {
    final worth = [for (final c in ranked) if (_worth(c, mine)) c];
    if (worth.isEmpty) return null;
    var best = worth.first;
    for (final c in worth.skip(1)) {
      if (_nearly(c, worth.first, held) && _wider(c.$2, worth.first.$2) && _width(c.$2) > _width(best.$2)) best = c;
    }
    return best;
  }

  /// Those of [ranked] whose pages' width could change [moveTo].
  List<Gallery> undecided(List<(Gallery, VersionStats)> ranked, (Gallery, VersionStats)? mine, VersionStats held) {
    final best = ranked.where((c) => _worth(c, mine)).firstOrNull;
    return [
      for (final c in ranked)
        if (c.$1.key != mine?.$1.key && (mine == null || worthIt(c, mine, wider: true)) && (best == null || _nearly(c, best, held))) c.$1,
    ];
  }

  bool _worth((Gallery, VersionStats) c, (Gallery, VersionStats)? mine) => mine == null || c.$1.key != mine.$1.key && worthIt(c, mine);

  /// Whether [c] is as good as [best] but for its latest chapter and its pages' width.
  bool _nearly((Gallery, VersionStats) c, (Gallery, VersionStats) best, VersionStats held) {
    final (gc, sc) = c;
    final (gb, sb) = best;
    if (by != 'complete' || sc.chapters == 0) return false;
    return sb.chapters - sc.chapters <= 1 &&
        sc.missing <= sb.missing &&
        (sc.chapters >= held.chapters || sc.chapters >= sb.chapters) &&
        _day(sb.updated) - _day(sc.updated) < 14 &&
        !sc.broken &&
        _in(avoid, gc) == _in(avoid, gb) &&
        (_in(prefer, gc) || !_in(prefer, gb)) &&
        _language(gc, sc) <= _language(gb, sb);
  }

  /// Those of [ranked] (from [rank]) that only their pages' width tells from the best one.
  List<Gallery> tied(List<(Gallery, VersionStats)> ranked) {
    if (ranked.length < 2) return const [];
    final (first, stats) = ranked.first;
    final best = _marks(first, stats).$1;
    final l = [for (final (g, s) in ranked) if (_compare(_marks(g, s).$1, best) == 0) g];
    return l.length < 2 ? const [] : l;
  }
}

/// "Name, other" → {"name", "other"}.
Set<String> sourceList(String text) =>
    {for (final s in text.split(',')) if (s.trim().toLowerCase() case final t when t.isNotEmpty) t};
