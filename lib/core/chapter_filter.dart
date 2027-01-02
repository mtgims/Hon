import 'models.dart';
import 'settings.dart';
import 'l10n.dart';

/// Which chapters of a series to show, download and read through. Set per series; the rest use
/// the defaults in Settings › Title page.
class ChapterFilter {
  final Set<String> languages; // shown; empty = all
  final Set<String> hiddenGroups; // Chapter.groups joined with ', '; '' = chapters with none
  final String read; // all, unread, read
  final String saved; // all, saved, missing
  final bool onePerNumber;
  final Set<String> preferred; // win when several groups have the same chapter

  const ChapterFilter({
    this.languages = const {},
    this.hiddenGroups = const {},
    this.read = 'all',
    this.saved = 'all',
    this.onePerNumber = false,
    this.preferred = const {},
  });

  /// Hides anything.
  bool get active => languages.isNotEmpty || hiddenGroups.isNotEmpty || read != 'all' || saved != 'all' || onePerNumber;

  ChapterFilter copyWith({Set<String>? languages, Set<String>? hiddenGroups, String? read, String? saved, bool? onePerNumber, Set<String>? preferred}) =>
      ChapterFilter(
        languages: languages ?? this.languages,
        hiddenGroups: hiddenGroups ?? this.hiddenGroups,
        read: read ?? this.read,
        saved: saved ?? this.saved,
        onePerNumber: onePerNumber ?? this.onePerNumber,
        preferred: preferred ?? this.preferred,
      );

  Map<String, dynamic> toJson() => {
        if (languages.isNotEmpty) 'languages': languages.toList(),
        if (hiddenGroups.isNotEmpty) 'hiddenGroups': hiddenGroups.toList(),
        if (read != 'all') 'read': read,
        if (saved != 'all') 'saved': saved,
        if (onePerNumber) 'onePerNumber': true,
        if (preferred.isNotEmpty) 'preferred': preferred.toList(),
      };

  static Set<String> _set(Object? v) => {for (final x in v is List ? v : const []) if (x is String) x};

  factory ChapterFilter.fromJson(Map j) => ChapterFilter(
        languages: _set(j['languages']),
        hiddenGroups: _set(j['hiddenGroups']),
        read: const {'unread', 'read'}.contains(j['read']) ? j['read'] as String : 'all',
        saved: const {'saved', 'missing'}.contains(j['saved']) ? j['saved'] as String : 'all',
        onePerNumber: j['onePerNumber'] == true,
        preferred: _set(j['preferred']),
      );

  @override
  bool operator ==(Object other) => other is ChapterFilter && _json(other) == _json(this);
  @override
  int get hashCode => _json(this).hashCode;
  static String _json(ChapterFilter f) => f.toJson().toString();
}

/// Chapters of the list [old] that [now] has under another id, by the old id: the same number and
/// language from the same groups, or with only one of each left, whichever groups they name. One
/// without a number goes by its title. Where several could be the same one, none is.
Map<String, Chapter> relisted(List<Chapter> old, List<Chapter> now) {
  final before = {for (final c in old) c.id}, after = {for (final c in now) c.id};
  final gone = [for (final c in old) if (!after.contains(c.id)) c], come = [for (final c in now) if (!before.contains(c.id)) c];
  final out = <String, Chapter>{};
  void pair(Object? Function(Chapter) by) {
    if (gone.isEmpty || come.isEmpty) return;
    Map<Object, List<Chapter>> sorted(List<Chapter> l) {
      final m = <Object, List<Chapter>>{};
      for (final c in l) {
        if (by(c) case final k?) (m[k] ??= []).add(c);
      }
      return m;
    }

    final there = sorted(come);
    for (final MapEntry(:key, :value) in sorted(gone).entries) {
      if ((value, there[key]) case ([final from], [final to])) {
        out[from.id] = to;
        gone.remove(from);
        come.remove(to);
      }
    }
  }

  Object? named(Chapter c) => c.number ?? (c.title.isEmpty ? null : c.title);
  pair((c) => switch (named(c)) { null => null, final n => (n, c.language, groupKey(c)) });
  pair((c) => switch (named(c)) { null => null, final n => (n, c.language) });
  return out;
}

/// The chapters of the list [now] that are news to someone who had [old] and reads through [f]: not
/// those it hides, nor with one copy of each chapter another upload of one they had. What's read or
/// [saved] hides none. The only place that decides this: Updates, its count, the notices and
/// automatic downloads all go by it.
List<Chapter> newChapters(List<Chapter> old, List<Chapter> now, ChapterFilter f, {Set<String> saved = const {}}) {
  final known = {for (final c in old) c.id};
  final had = {if (f.onePerNumber) for (final c in old) if (_shown(c, f)) ?c.number};
  return [
    for (final c in pickChapters(now, f.copyWith(read: 'all', saved: 'all'), (c) => c, isRead: (_) => false, isSaved: (c) => saved.contains(c.id)))
      if (!known.contains(c.id) && !had.contains(c.number)) c,
  ];
}

/// Of the chapters [found] by earlier checks, by when, the ones that were only another upload of a
/// chapter the list [now] had by then.
Set<String> extraCopies(Map<String, int> found, List<Chapter> now, ChapterFilter f, {Set<String> saved = const {}}) {
  final out = <String>{};
  for (final at in {...found.values}) {
    final before = [for (final c in now) if ((found[c.id] ?? at - 1) < at) c], then = [for (final c in now) if ((found[c.id] ?? at) <= at) c];
    final news = {for (final c in newChapters(before, then, f, saved: saved)) c.id};
    out.addAll([for (final c in then) if (found[c.id] == at && _shown(c, f) && !news.contains(c.id)) c.id]);
  }
  return out;
}

/// As shown in lists and stored in [ChapterFilter.hiddenGroups].
String groupKey(Chapter c) => c.groups.join(', ');

/// "en, es pt-br" → {en, es, pt-br}.
Set<String> parseLanguages(String s) => {for (final l in s.toLowerCase().split(RegExp(r'[\s,;]+'))) if (l.isNotEmpty) l};

extension ChapterFilters on Settings {
  ChapterFilter get defaultChapterFilter =>
      ChapterFilter(languages: parseLanguages(s('chapters.languages')), onePerNumber: b('chapters.onePerNumber'));

  Map get _filters => raw('chapterFilters') is Map ? raw('chapterFilters') as Map : const {};

  bool hasChapterFilter(String seriesKey) => _filters[seriesKey] is Map;

  ChapterFilter chapterFilterFor(String seriesKey) {
    final j = _filters[seriesKey];
    return j is Map ? ChapterFilter.fromJson(j) : defaultChapterFilter;
  }

  /// Null goes back to the defaults.
  void setChapterFilter(String seriesKey, ChapterFilter? f) => setChapterFilters({seriesKey: f});

  void setChapterFilters(Map<String, ChapterFilter?> filters) {
    if (filters.isEmpty) return;
    final all = Map<String, dynamic>.from(_filters);
    for (final MapEntry(:key, :value) in filters.entries) {
      value == null ? all.remove(key) : all[key] = value.toJson();
    }
    set('chapterFilters', all.isEmpty ? null : all);
  }
}

/// Keeps order. Chapters without a language are kept whatever the languages: nothing says
/// they're in another one. One per number takes a chapter's copies as one: read or saved when any
/// of them is, and shown as the one read to its end, then one opened, a preferred group's, a saved
/// one, the group's with the most chapters, the newest. A copy that comes later never makes a
/// chapter unread.
List<T> pickChapters<T>(List<T> all, ChapterFilter f, Chapter Function(T) chapter,
    {required bool Function(T) isRead, bool Function(T)? isOpened, required bool Function(T) isSaved}) {
  if (!f.active) return all;
  bool wanted(Iterable<T> copies) =>
      switch (f.read) { 'unread' => !copies.any(isRead), 'read' => copies.any(isRead), _ => true } &&
      switch (f.saved) { 'saved' => copies.any(isSaved), 'missing' => !copies.any(isSaved), _ => true };
  final out = [for (final e in all) if (_shown(chapter(e), f)) e];
  if (!f.onePerNumber || !hasCopies(out, chapter)) return [for (final e in out) if (wanted([e])) e];

  final byNumber = <double, List<int>>{}, inGroup = <String, int>{};
  for (final (i, e) in out.indexed) {
    final c = chapter(e);
    inGroup.update(groupKey(c), (n) => n + 1, ifAbsent: () => 1);
    if (c.number case final n?) (byNumber[n] ??= []).add(i);
  }
  int first(bool a, bool b) => a == b ? 0 : a ? -1 : 1;
  int better(int i, int j) {
    final a = out[i], b = out[j], ca = chapter(a), cb = chapter(b), ga = groupKey(ca), gb = groupKey(cb);
    int r;
    // Of those on disk, the one on disk.
    if (f.saved == 'saved' && (r = first(isSaved(a), isSaved(b))) != 0) return r;
    if ((r = first(isRead(a), isRead(b))) != 0) return r;
    if (isOpened != null && (r = first(isOpened(a), isOpened(b))) != 0) return r;
    if ((r = first(f.preferred.contains(ga), f.preferred.contains(gb))) != 0) return r;
    if ((r = first(isSaved(a), isSaved(b))) != 0) return r;
    if ((r = inGroup[gb]!.compareTo(inGroup[ga]!)) != 0) return r;
    if ((ca.posted, cb.posted) case (final ta?, final tb?) when (r = tb.compareTo(ta)) != 0) return r;
    return j - i;
  }

  final keep = <int>{
    for (final copies in byNumber.values)
      if (wanted(copies.map((i) => out[i]))) copies.length == 1 ? copies.single : copies.reduce((a, b) => better(b, a) < 0 ? b : a),
  };
  return [
    for (final (i, e) in out.indexed)
      if (chapter(e).number == null ? wanted([e]) : keep.contains(i)) e,
  ];
}

/// Whether [all] has several chapters of one number.
bool hasCopies<T>(List<T> all, Chapter Function(T) chapter) => !_eachNumberOnce(all, chapter);

/// The chapters of [all] that [pickChapters] takes for one, by number: only those with several copies.
Map<double, List<Chapter>> copiesByNumber(List<Chapter> all, ChapterFilter f) {
  final out = <double, List<Chapter>>{};
  if (!f.onePerNumber) return out;
  for (final c in all) {
    if (c.number case final n? when _shown(c, f)) (out[n] ??= []).add(c);
  }
  return out..removeWhere((_, l) => l.length < 2);
}

// Sites list chapters in order, and numbers that only go one way can't repeat: no set needed.
bool _eachNumberOnce<T>(List<T> l, Chapter Function(T) chapter) {
  double? last;
  var way = 0;
  for (final e in l) {
    final n = chapter(e).number;
    if (n == null) continue;
    if (last != null) {
      final d = n.compareTo(last);
      if (d == 0) return false;
      if (way == 0) {
        way = d;
      } else if (d != way) {
        final seen = <double>{};
        return l.every((e) => switch (chapter(e).number) { null => true, final n => seen.add(n) });
      }
    }
    last = n;
  }
  return true;
}

bool _shown(Chapter c, ChapterFilter f) =>
    (f.languages.isEmpty || c.language.isEmpty || f.languages.contains(c.language)) && (f.hiddenGroups.isEmpty || !f.hiddenGroups.contains(groupKey(c)));

/// [numbers] once each, lowest first. Sites list chapters in order, one way or the other, which
/// needs no set and no sorting.
List<double> numbersInOrder(Iterable<double> numbers) {
  final l = numbers.toList();
  bool goes(int way) {
    for (var i = 1; i < l.length; i++) {
      if (l[i].compareTo(l[i - 1]) != way) return false;
    }
    return true;
  }

  return goes(1) ? l : goes(-1) ? l.reversed.toList() : (l.toSet().toList()..sort());
}

/// The first of the numbers at the end of [numbers] that a site got wrong: "6235" after 1 to 640.
/// One is wrong when it jumps further than there are chapters before it and hardly any follow (a
/// new season that starts at 101 soon has more). Null when none is.
double? strayFrom(Iterable<double> numbers) {
  final l = numbersInOrder(numbers);
  double? stray;
  for (var i = l.length - 1; i > 0 && (l.length - i) * 50 <= i; i--) {
    if (l[i] - l[i - 1] > i) stray = l[i];
  }
  return stray;
}

/// Whole chapter numbers absent between the first and last, as ranges: 1, 2, 5, 5.5, 9 →
/// (3, 4), (6, 8). Half chapters fill nothing and need nothing, and neither do wrong numbers
/// ([strayFrom]).
List<(int, int)> chapterGaps(Iterable<double?> numbers) {
  final all = [for (final n in numbers) if (n != null && n >= 0 && n.isFinite) n], stray = strayFrom(all) ?? double.infinity;
  final whole = [for (final n in numbersInOrder(all)) if (n < stray) n.floor()];
  return [
    for (var i = 1; i < whole.length; i++)
      if (whole[i] - whole[i - 1] > 1) (whole[i - 1] + 1, whole[i] - 1)
  ];
}

/// "Missing chapters 3, 7–9".
String missingLabel(List<(int, int)> gaps) {
  final n = gaps.fold(0, (sum, g) => sum + g.$2 - g.$1 + 1);
  return '${n == 1 ? tr('Missing chapter') : tr('Missing chapters')} ${gapsLabel(gaps)}';
}

/// "3, 7–9 and 4 more".
String gapsLabel(List<(int, int)> gaps, {int shown = 6}) {
  String one((int, int) g) => g.$1 == g.$2 ? '${g.$1}' : '${g.$1}–${g.$2}';
  final head = gaps.take(shown).map(one).join(', ');
  return gaps.length > shown ? tr('{list} and {n} more', {'list': head, 'n': gaps.length - shown}) : head;
}
