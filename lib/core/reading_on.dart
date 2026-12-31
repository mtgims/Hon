import 'chapter_lists.dart';
import 'l10n.dart';
import 'library.dart';
import 'library_folder.dart' show FolderClosed, NotConnected;
import 'local_pages.dart';
import 'models.dart';
import 'reading.dart';
import 'series.dart';
import 'settings.dart';
import 'shelf.dart';
import 'work.dart';
import '../sources/source.dart';

/// A reader that couldn't open, in words for the reader's loading screen.
class ReaderProblem implements Exception {
  final String message;
  const ReaderProblem(this.message);
  @override
  String toString() => message;
}

/// What comes before and after a chapter, from the lists Hon has and, past the last one, its site.
class ReadingOn {
  ReadingOn(this.chapters, this.series, this.shelf, this.library, this.settings, this.sources);

  final ChapterLists chapters;
  final SeriesPages series;
  final Shelf shelf;
  final Library library;
  final Settings settings;
  final Map<String, Source> sources;

  /// The series [chapter] is of, with its chapters: as last seen, the library's, or its site's. Null
  /// when none of them has it.
  Future<Gallery?> seriesOf(Gallery chapter) async {
    await library.open(chapter.seriesKey);
    final saved = chapters.savedSeries(chapter.key);
    Gallery? found = series.known(chapter.seriesKey) ?? saved?.gallery;
    if (found == null || found.chapters.isEmpty) {
      if (shelf[chapter.seriesKey] case final e?) {
        final stored = await shelf.withStoredChapters(e.gallery);
        if (stored.chapters.isNotEmpty) found = stored;
      }
    }
    final src = sources[chapter.source];
    if (chapter.chapter.isNotEmpty && src != null && (found == null || found.chapters.isEmpty)) {
      try {
        found = await series.get(src, chapter.series);
      } on Exception {
        // Offline: only saved chapters.
      }
    }
    return found;
  }

  /// Where [chapter] is in [list]; by its number when the site gave it a new address meanwhile.
  static int _at(List<ChapterEntry> list, Gallery chapter) {
    final i = list.indexWhere((e) => e.gallery.key == chapter.key), n = chapter.chapterNumber;
    return i >= 0 || n == null ? i : list.lastIndexWhere((e) => e.chapter.number == n);
  }

  /// The chapters of [of] to read on into from [chapter], the nearest first.
  Iterable<ChapterEntry> _from(Gallery of, Gallery chapter, int direction) {
    // Position among all chapters: the current one may be filtered out by now.
    final list = chapters.of(of), shown = {for (final e in chapters.shown(of)) e.gallery.key};
    final i = _at(list, chapter);
    if (i < 0) return const [];
    final run = direction > 0 ? list.skip(i + 1) : list.take(i).toList().reversed;
    return run.where((e) => chapters.readable(e) && shown.contains(e.gallery.key));
  }

  /// All the chapters after [chapter] to read on into.
  Future<List<ChapterEntry>> after(Gallery chapter) async => switch (await seriesOf(chapter)) { final of? => [..._from(of, chapter, 1)], null => const [] };

  /// The chapter after ([direction] 1) or before (-1) [chapter] among those shown, to read on into.
  Future<Neighbour?> find(Gallery chapter, int direction) async {
    final of = await seriesOf(chapter);
    if (of == null) return null;
    final list = chapters.of(of), i = _at(list, chapter), next = _from(of, chapter, direction).firstOrNull;
    if (next == null) return null;
    final (from, to) = direction > 0 ? (list[i], next) : (next, list[i]);
    return Neighbour(
      label: next.chapter.label,
      load: () => pages(of, next),
      missing: settings.b('chapters.gaps') ? chapters.gapsBetween(of, from.chapter, to.chapter) : const [],
    );
  }

  static const _recently = Duration(minutes: 15), _patience = Duration(seconds: 30);

  /// After [chapter], the last one Hon knows of: its site is asked whether there's another by now.
  Future<Ending> ending(Gallery chapter, Stop stop) async {
    final of = await seriesOf(chapter), src = sources[chapter.source];
    if (of == null) return const Ending();
    var asked = false;
    if (src != null && settings.b('reader.askNext')) {
      try {
        await stop.within(series.newest(src, of, within: _recently, stop: stop), _patience);
        asked = true;
      } on Stopped {
        rethrow;
      } on Exception {
        return Ending(silent: src.name);
      }
    }
    if (await find(chapter, 1) case final next?) return Ending(next: next);
    final now = await seriesOf(chapter) ?? of, list = chapters.of(now), i = _at(list, chapter);
    if (i < 0) return const Ending();
    final n = list[i].chapter.number;
    final later = {for (final e in list.skip(i + 1)) if (e.chapter.number == null || e.chapter.number != n) e.chapter.number ?? e.chapter.id};
    return Ending(upToDate: asked && later.isEmpty, posted: list[i].chapter.posted, hidden: later.length);
  }

  /// The pages of a saved copy.
  Future<List<LocalPage>> saved(LibraryItem item) async {
    final List<LocalPage> pages;
    try {
      pages = await library.pages(item);
    } catch (e) {
      throw ReaderProblem(e is NotConnected || e is FolderClosed ? '$e' : tr('Could not open: {error}', {'error': e}));
    }
    if (pages.isEmpty) throw ReaderProblem(tr('No images found in this gallery'));
    return pages;
  }

  /// A chapter's pages: its saved copy's, or else its source's.
  Future<ChapterPages> pages(Gallery of, ChapterEntry e) async {
    if (e.item case final item?) return (gallery: e.gallery, pages: await saved(item));
    final src = sources[of.source];
    if (src == null) throw ReaderProblem(tr('Not saved, and {site} is not installed', {'site': of.source}));
    return (gallery: await src.chapter(of, e.chapter.id), pages: null);
  }
}
