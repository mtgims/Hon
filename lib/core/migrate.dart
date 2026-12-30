import 'chapter_filter.dart';
import 'history.dart';
import 'models.dart';
import 'reading_mode.dart';
import 'settings.dart';
import 'shelf.dart';
import 'versions.dart' show baseLanguage;

/// A library title and the copy that takes its place (its series page, with chapters).
/// [filesKept]: it has downloads, which stay on disk. [language]: what it's read in, a base code;
/// empty when unknown.
typedef Move = ({Gallery from, Gallery to, bool filesKept, String language});

/// The chapter filter [from] takes along to [to]: showing only [language] when [to] has chapters
/// in others too.
ChapterFilter filterAlong(Settings settings, Gallery from, Gallery to, String language) {
  final f = settings.chapterFilterFor(from.seriesKey);
  if (language.isEmpty || f.languages.isNotEmpty) return f;
  final all = {for (final c in to.chapters) if (c.language.isNotEmpty) c.language};
  final own = {for (final l in all) if (baseLanguage(l) == language) l};
  return own.isEmpty || own.length == all.length ? f : f.copyWith(languages: own);
}

/// Library titles moved to other sources, and how to take it back.
class Migration {
  Migration._(this.readings, this.arrived, this.undo);

  /// Per title, in order: the chapters whose progress came along, and read ones the new source
  /// has no number for.
  final List<CopiedReadings> readings;
  /// Old series key → new one, of titles whose copy wasn't in the library already.
  final Map<String, String> arrived;
  final Future<void> Function() undo;
}

/// Moves [titles]: same categories and date added, progress by chapter number, and the chapter
/// filter and what the reader remembers copied unless the new one has its own. The library, the settings and
/// the history each change once, however many titles there are.
Future<Migration> migrate(List<Move> titles, {required History history, required Shelf shelf, required Settings settings}) async {
  final s = settings;
  // Progress first: a stop in between leaves the old titles in place with all of theirs.
  final along = {for (final m in titles) m.from.seriesKey: filterAlong(s, m.from, m.to, m.language)};
  final readings = await history.copyReadings([for (final m in titles) (from: m.from, to: m.to, filter: along[m.from.seriesKey]!)]);
  final replaced = shelf.replace([for (final m in titles) (from: m.from.seriesKey, to: m.to, filesKept: m.filesKept)]);
  final filters = <String, ChapterFilter>{}, picked = {for (final c in SeriesChoice.values) c: <String, String>{}};
  for (final (:from, :to, old: _, there: _, wasLeftOut: _, toLeftOut: _) in replaced) {
    final filter = along[from]!;
    if ((s.hasChapterFilter(from) || filter.languages.length != s.chapterFilterFor(from).languages.length) && !s.hasChapterFilter(to)) filters.putIfAbsent(to, () => filter);
    for (final MapEntry(key: c, value: choices) in picked.entries) {
      if (s.seriesChoice(c, from) case final own? when s.seriesChoice(c, to) == null) choices.putIfAbsent(to, () => own);
    }
  }
  s.setChapterFilters(filters);
  picked.forEach(s.setSeriesChoices);

  return Migration._(readings, {for (final r in replaced) if (r.there == null) r.from: r.to}, () async {
    shelf.undoReplace(replaced);
    s.setChapterFilters({for (final k in filters.keys) k: null});
    picked.forEach((c, choices) => s.setSeriesChoices(c, {for (final k in choices.keys) k: null}));
    await history.takeBack(readings);
  });
}
