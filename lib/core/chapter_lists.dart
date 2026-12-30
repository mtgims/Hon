import 'package:flutter/foundation.dart';

import '../sources/source.dart';
import 'chapter_filter.dart';
import 'downloads.dart';
import 'history.dart';
import 'library.dart';
import 'models.dart';
import 'settings.dart';
import 'telemetry.dart';

/// Saved, or from its source.
class ChapterEntry {
  final Chapter chapter;
  final Gallery gallery; // series fields, the chapter's pages
  final LibraryItem? item; // saved copy
  const ChapterEntry(this.chapter, this.gallery, this.item);
}

typedef SeriesProgress = ({({ChapterEntry entry, Spot spot})? at, bool started});

/// A series' chapters as the series page, downloads and reading see them: in reading order,
/// through the chapter filter, with what's saved, missing and read. Each is kept until what it
/// comes from changes, since a series page asks several times per frame and long series have
/// thousands of chapters.
class ChapterLists {
  final Library library;
  final History history;
  final Settings settings;
  final Downloads downloads;
  final Map<String, Source> sources;
  ChapterLists(this.library, this.history, this.settings, this.downloads, this.sources);

  /// How often a series' shown chapters and its reading progress were worked out.
  @visibleForTesting
  int shownWorkedOut = 0, progressWorkedOut = 0;

  /// Saved, or its source is installed.
  bool readable(ChapterEntry e) => e.item != null || sources.containsKey(e.gallery.source);

  /// Read to the last page, or marked read.
  bool finished(ChapterEntry e) => history.finished(e.gallery);

  /// The series item itself, or the one holding that chapter.
  LibraryItem? savedSeries(String key) {
    final it = library.byKey[key];
    if (it != null && it.isSeries) return it;
    return library.seriesHolding(key);
  }

  // Per series and per list, not only the last one: the library behind a series page asks about
  // every title on screen, so a single slot was always someone else's when the page opened.
  final _all = Expando<({List<Chapter> chapters, int count, Object saved, List<ChapterEntry> list})>();

  /// Reading order: what the source lists (or listed when saved), with saved ones it doesn't list
  /// at their numbers.
  List<ChapterEntry> of(Gallery series) {
    final last = _all[series];
    if (last != null &&
        identical(last.chapters, series.chapters) &&
        last.count == series.chapters.length &&
        last.saved == library.versionOf(series.seriesKey)) {
      return last.list;
    }
    final list = Telemetry.time('chapters.all', () => List<ChapterEntry>.unmodifiable(_inOrder(series)), () => {'n': series.chapters.length});
    _all[series] = (chapters: series.chapters, count: series.chapters.length, saved: library.versionOf(series.seriesKey), list: list);
    return list;
  }

  List<ChapterEntry> _inOrder(Gallery series) {
    final saved = savedSeries(series.key);
    final known = series.chapters.isNotEmpty ? series.chapters : saved?.gallery.chapters ?? const <Chapter>[];
    final out = <ChapterEntry>[];
    final seen = <String>{};
    for (final c in known) {
      final g = series.chapterOf(c);
      if (seen.add(g.key)) out.add(ChapterEntry(c, library.byKey[g.key]?.gallery ?? g, library.byKey[g.key]));
    }
    if (out.every((e) => e.chapter.number != null)) {
      final order = {for (final (i, e) in out.indexed) e.gallery.key: i};
      out.sort((a, b) {
        final n = a.chapter.number!.compareTo(b.chapter.number!);
        return n != 0 ? n : order[a.gallery.key]!.compareTo(order[b.gallery.key]!);
      });
    }
    // Those the source doesn't list: it dropped them, or they were added by hand.
    final others = [
      for (final it in saved?.chapters ?? const <LibraryItem>[])
        if (seen.add(it.gallery.key))
          if (it.gallery case final g)
            ChapterEntry(g.chapter.isEmpty ? Chapter(id: it.path, title: g.title, pages: g.pages) : g.asChapter, g, it),
    ];
    return withOthers(out, others, (e) => e.chapter.number);
  }

  final _shown = Expando<({Object settings, Object? read, List<ChapterEntry> list})>();
  final _copies = Expando<bool>();

  /// [of] through the chapter filter. The page, downloads and reading all use this.
  List<ChapterEntry> shown(Gallery series) {
    final all = of(series), f = settings.chapterFilterFor(series.key), last = _shown[all];
    // Only the read filter and the choice between copies look at the reading, and only at this series'.
    final byReading = f.read != 'all' || f.onePerNumber && (_copies[all] ??= hasCopies(all, (e) => e.chapter));
    final read = byReading ? history.standingOf(series.seriesKey) : null;
    if (last != null && last.settings == settings.versionOf(Settings.chapterPart) && last.read == read) return last.list;
    shownWorkedOut++;
    final list = Telemetry.time('chapters.shown', () => pickChapters(all, f, (e) => e.chapter, isRead: finished, isOpened: (e) => history.of(e.gallery) != null, isSaved: (e) => e.item != null), () => {'n': all.length});
    final shown = identical(list, all) ? all : List<ChapterEntry>.unmodifiable(list);
    _shown[all] = (settings: settings.versionOf(Settings.chapterPart), read: read, list: shown);
    return shown;
  }

  /// Of [listed] and its [others], the one read, opened or saved, as [shown] chooses; [listed] when
  /// none is.
  Chapter copyInUse(Gallery series, Chapter listed, List<Chapter> others) {
    bool read(Chapter c) => history.finished(series.chapterOf(c));
    bool opened(Chapter c) => history.of(series.chapterOf(c)) != null;
    bool saved(Chapter c) => library.byKey.containsKey(series.chapterOf(c).key);
    final all = others.isEmpty ? const <Chapter>[] : [listed, ...others];
    if (!all.any((c) => opened(c) || saved(c))) return listed;
    final f = settings.chapterFilterFor(series.key).copyWith(read: 'all', saved: 'all');
    return pickChapters(all, f, (c) => c, isRead: read, isOpened: opened, isSaved: saved).firstOrNull ?? listed;
  }

  /// Marks chapters of [series] unread, with the other copies of each: one read would keep it read.
  void markUnread(Gallery series, Iterable<ChapterEntry> chapters) {
    final copies = copiesByNumber([for (final e in of(series)) e.chapter], settings.chapterFilterFor(series.key));
    history.markUnread([
      for (final e in chapters) ...[
        e.gallery,
        for (final c in copies[e.chapter.number] ?? const <Chapter>[]) series.chapterOf(c),
      ],
    ]);
  }

  final _gaps = Expando<({Object settings, List<(int, int)> gaps})>();

  /// Numbers missing from what the source lists, after the language and group filter (a chapter
  /// not in your language is missing for you) but not read or saved, which hide on purpose.
  List<(int, int)> gaps(Gallery series) {
    final all = of(series), last = _gaps[all];
    if (last != null && last.settings == settings.versionOf(Settings.chapterPart)) return last.gaps;
    final f = settings.chapterFilterFor(series.key).copyWith(read: 'all', saved: 'all');
    final gaps = chapterGaps(pickChapters(all, f, (e) => e.chapter, isRead: (_) => false, isSaved: (_) => false).map((e) => e.chapter.number));
    _gaps[all] = (settings: settings.versionOf(Settings.chapterPart), gaps: gaps);
    return gaps;
  }

  /// Of [gaps], those reading on from [a] into [b] passes over.
  List<(int, int)> gapsBetween(Gallery series, Chapter a, Chapter b) {
    final from = a.number, to = b.number;
    if (from == null || to == null || to <= from) return const [];
    return [for (final g in gaps(series)) if (g.$1 > from && g.$2 < to) g];
  }

  final _missing = Expando<({int generation, int n})>();

  /// Neither saved nor queued: what downloading the series again would fetch.
  int missing(Gallery series) {
    final list = shown(series), last = _missing[list];
    if (last != null && last.generation == downloads.generation) return last.n;
    final busy = {
      for (final t in downloads.tasks)
        if (t.status != DlStatus.failed && t.status != DlStatus.done) t.gallery.key,
    };
    final n = list.where((e) => e.item == null && !busy.contains(e.gallery.key)).length;
    _missing[list] = (generation: downloads.generation, n: n);
    return n;
  }

  /// Not queued, or its download ended.
  bool notQueued(ChapterEntry e) {
    final t = downloads.taskFor(e.gallery);
    return t == null || t.status == DlStatus.failed || t.status == DlStatus.done;
  }

  final _progress = Expando<({Object read, Object? source, SeriesProgress progress})>();

  /// [continueAt] for the whole series, and whether anything was opened. Kept until chapters,
  /// history or sources change, since the series page asks on every rebuild.
  SeriesProgress progress(Gallery series) {
    final list = shown(series), read = history.versionOf(series.seriesKey), src = sources[series.source], last = _progress[list];
    if (last != null && last.read == read && identical(last.source, src)) return last.progress;
    progressWorkedOut++;
    final progress = Telemetry.time('chapters.progress', () => (at: continueAt(list), started: list.any((e) => history.of(e.gallery) != null)), () => {'n': list.length});
    _progress[list] = (read: read, source: src, progress: progress);
    return progress;
  }

  final _finished = Expando<({Object read, int n})>();

  /// How many of the chapters shown are read to the end. Kept until they or history change.
  int finishedCount(Gallery series) {
    final list = shown(series), read = history.versionOf(series.seriesKey), last = _finished[list];
    if (last != null && last.read == read) return last.n;
    final n = list.where(finished).length;
    _finished[list] = (read: read, n: n);
    return n;
  }

  /// The chapter read last, or once that's finished the next unfinished one, else the first
  /// unfinished one. A look back at a chapter read before, with later ones read since, doesn't
  /// count, unless reading ran on into it from the one before. Null when nothing can be opened.
  ({ChapterEntry entry, Spot spot})? continueAt(List<ChapterEntry> list) {
    final readable = [for (final e in list) if (this.readable(e)) e];
    if (readable.isEmpty) return null;
    final read = [
      for (final (i, e) in readable.indexed)
        if (history.of(e.gallery) case final h? when !h.marked) (i, h),
    ]..sort((a, b) => b.$2.at.compareTo(a.$2.at));
    final furthest = read.fold(-1, (n, r) => r.$1 > n ? r.$1 : n);
    bool lookBack(int k) {
      final (i, h) = read[k];
      if (!h.read || i == furthest) return false;
      final ranOn = k + 1 < read.length && read[k + 1].$1 == i - 1 && history.atEnd(readable[i - 1].gallery);
      return !ranOn;
    }

    final left = [for (final e in readable) if (!finished(e)) e];
    var k = 0;
    // With every chapter read, opening one again is reading it again.
    while (left.isNotEmpty && k < read.length && lookBack(k)) {
      k++;
    }
    final (at, last) = read.isEmpty ? (-1, null) : read[k];
    if (last != null && !history.atEnd(readable[at].gallery)) return (entry: readable[at], spot: last.spot);
    final next = readable.skip(at + 1).where((e) => !finished(e)).firstOrNull ?? left.firstOrNull;
    if (next == null) return (entry: at < 0 ? readable.first : readable[at], spot: chapterStart);
    return (entry: next, spot: switch (history.of(next.gallery)) { final h? when !h.marked => h.spot, _ => chapterStart });
  }
}
