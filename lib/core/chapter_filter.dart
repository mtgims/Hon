import 'models.dart';
import 'settings.dart';

/// Which of a series' chapters to show, download and read through. Set per series from its
/// chapter list; series without their own use the defaults in Settings › Gallery page.
class ChapterFilter {
  final Set<String> languages; // shown; empty = every language
  final Set<String> hiddenGroups; // Chapter.groups joined with ', '; '' = chapters with none
  final String read; // all, unread, read
  final String saved; // all, saved, missing
  final bool onePerNumber;
  final Set<String> preferred; // groups that win when several have the same chapter

  const ChapterFilter({
    this.languages = const {},
    this.hiddenGroups = const {},
    this.read = 'all',
    this.saved = 'all',
    this.onePerNumber = false,
    this.preferred = const {},
  });

  /// Whether it hides anything.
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

/// How a chapter's groups read in lists and in [ChapterFilter.hiddenGroups].
String groupKey(Chapter c) => c.groups.join(', ');

/// "en, es pt-br" → {en, es, pt-br}.
Set<String> parseLanguages(String s) => {for (final l in s.toLowerCase().split(RegExp(r'[\s,;]+'))) if (l.isNotEmpty) l};

extension ChapterFilters on Settings {
  /// What series without their own filter get.
  ChapterFilter get defaultChapterFilter =>
      ChapterFilter(languages: parseLanguages(s('chapters.languages')), onePerNumber: b('chapters.onePerNumber'));

  Map<String, dynamic> get _filters => raw('chapterFilters') is Map ? Map<String, dynamic>.from(raw('chapterFilters') as Map) : {};

  bool hasChapterFilter(String seriesKey) => _filters[seriesKey] is Map;

  ChapterFilter chapterFilterFor(String seriesKey) {
    final j = _filters[seriesKey];
    return j is Map ? ChapterFilter.fromJson(j) : defaultChapterFilter;
  }

  /// Null goes back to the defaults.
  void setChapterFilter(String seriesKey, ChapterFilter? f) {
    final all = _filters;
    if (f == null) {
      all.remove(seriesKey);
    } else {
      all[seriesKey] = f.toJson();
    }
    set('chapterFilters', all.isEmpty ? null : all);
  }
}

/// The items of [all] that [f] lets through, in their order. Chapters whose language the site
/// didn't give are kept whatever the languages: nothing says they're in another one.
///
/// One per number keeps, for each chapter number: a preferred group's, then a saved one, then
/// the group with most chapters left, then the newest.
List<T> pickChapters<T>(List<T> all, ChapterFilter f, Chapter Function(T) chapter,
    {required bool Function(T) isRead, required bool Function(T) isSaved}) {
  if (!f.active) return all;
  var out = [
    for (final e in all)
      if (_shown(chapter(e), f) &&
          switch (f.read) { 'unread' => !isRead(e), 'read' => isRead(e), _ => true } &&
          switch (f.saved) { 'saved' => isSaved(e), 'missing' => !isSaved(e), _ => true })
        e
  ];
  if (!f.onePerNumber) return out;
  final count = <String, int>{};
  for (final e in out) {
    count.update(groupKey(chapter(e)), (n) => n + 1, ifAbsent: () => 1);
  }
  final best = <double, int>{}; // number → index in out
  bool better(int a, int b) {
    final ca = chapter(out[a]), cb = chapter(out[b]);
    final pa = f.preferred.contains(groupKey(ca)), pb = f.preferred.contains(groupKey(cb));
    if (pa != pb) return pa;
    final sa = isSaved(out[a]), sb = isSaved(out[b]);
    if (sa != sb) return sa;
    final na = count[groupKey(ca)]!, nb = count[groupKey(cb)]!;
    if (na != nb) return na > nb;
    final ta = ca.posted, tb = cb.posted;
    if (ta != null && tb != null && ta != tb) return ta.isAfter(tb);
    return a > b;
  }

  for (var i = 0; i < out.length; i++) {
    final n = chapter(out[i]).number;
    if (n == null) continue;
    final at = best[n];
    if (at == null || better(i, at)) best[n] = i;
  }
  final keep = best.values.toSet();
  out = [for (var i = 0; i < out.length; i++) if (chapter(out[i]).number == null || keep.contains(i)) out[i]];
  return out;
}

bool _shown(Chapter c, ChapterFilter f) =>
    (f.languages.isEmpty || c.language.isEmpty || f.languages.contains(c.language)) && !f.hiddenGroups.contains(groupKey(c));
