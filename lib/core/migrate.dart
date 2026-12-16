import 'chapter_filter.dart';
import 'history.dart';
import 'models.dart';
import 'reading_mode.dart';
import 'settings.dart';
import 'shelf.dart';
import 'versions.dart';

/// A library title moved to another source, and how to take it back.
class Migration {
  final Gallery from, to;

  /// Chapters whose progress came along, and read ones the new source has no number for.
  final int moved, unmatched;
  final void Function() undo;
  const Migration(this.from, this.to, {required this.moved, required this.unmatched, required this.undo});
}

/// [from] (in the library) becomes [to] (its series page, with chapters): same categories and date
/// added, progress moved by chapter number, the chapter filter and reading mode copied unless [to]
/// has its own. [from]'s downloads stay on disk.
Migration migrate(Gallery from, Gallery to, {required History history, required Shelf shelf, required Settings settings, bool filesKept = false}) {
  final s = settings;
  final oldFilter = s.chapterFilterFor(from.seriesKey);

  // Progress, by number for series.
  final moved = <HistoryEntry>[];
  var unmatched = 0;
  if (from.isSeries) {
    final numbers = {for (final c in from.chapters) c.id: c.number};
    final shown = readable(to, oldFilter);
    final byNumber = <double, Chapter>{};
    for (final c in [...shown, ...to.chapters]) {
      if (c.number != null) byNumber.putIfAbsent(c.number!, () => c);
    }
    for (final e in [...history.entries.values]) {
      final g = e.gallery;
      if (g.seriesKey != from.seriesKey || g.chapter.isEmpty) continue;
      final n = g.chapterNumber ?? numbers[g.chapter];
      final c = n == null ? null : byNumber[n];
      if (c == null) {
        unmatched++;
        continue;
      }
      final done = history.finishedKey(g.key, g.pages) && !e.read;
      moved.add(HistoryEntry(to.chapterOf(c), e.page, e.at, marked: done || e.marked, hidden: e.hidden, read: e.read));
    }
  } else if (history.entries[from.key] case final e?) {
    moved.add(HistoryEntry(to, e.page, e.at, marked: e.marked || !e.read && history.finishedKey(from.key, from.pages), hidden: e.hidden, read: e.read));
  }
  final historyBefore = history.put(moved);

  final filterCopied = s.hasChapterFilter(from.seriesKey) && !s.hasChapterFilter(to.seriesKey);
  if (filterCopied) s.setChapterFilter(to.seriesKey, oldFilter);
  final mode = s.seriesMode(from.seriesKey), modeBefore = s.seriesMode(to.seriesKey);
  final modeCopied = mode != null && modeBefore == null;
  if (modeCopied) s.setSeriesMode(to.seriesKey, mode);

  final shelfBefore = shelf.replace(from.seriesKey, to, filesKept: filesKept);

  return Migration(from, to, moved: moved.length, unmatched: unmatched, undo: () {
    shelf.undoReplace(from.seriesKey, to.seriesKey, shelfBefore);
    history.putBack(historyBefore);
    if (filterCopied) s.setChapterFilter(to.seriesKey, null);
    if (modeCopied) s.setSeriesMode(to.seriesKey, null);
  });
}
