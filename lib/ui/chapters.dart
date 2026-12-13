import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/chapter_filter.dart';
import '../core/downloads.dart';
import '../core/library.dart';
import '../core/models.dart';
import '../core/telemetry.dart';
import '../core/l10n.dart';
import '../sources/source.dart';
import 'chapter_filter_sheet.dart';
import 'desktop.dart';
import 'detail_screen.dart';
import 'reader_screen.dart' show ReaderProblem, readerOpening;
import 'gallery_card.dart';
import 'shelf_ui.dart';
import 'tokens.dart';
import 'widgets.dart';

/// Saved, or from its source.
class ChapterEntry {
  final Chapter chapter;
  final Gallery gallery; // series fields, the chapter's pages
  final LibraryItem? item; // saved copy
  const ChapterEntry(this.chapter, this.gallery, this.item);

  bool get readable => item != null || app.sources.containsKey(gallery.source);
}

/// Series seen this session, so the reader knows what comes next.
final _seen = <String, Gallery>{};

void rememberSeries(Gallery series) {
  if (series.isSeries && series.chapters.isNotEmpty) _seen[series.seriesKey] = series;
  app.shelf.refresh(series);
}

/// The series item itself, or the one holding that chapter.
LibraryItem? savedSeries(String key) {
  final it = app.library.byKey[key];
  if (it != null && it.isSeries) return it;
  return app.library.seriesHolding(key);
}

// Per series and per list, not only the last one: the library behind a series page asks about
// every title on screen, so a single slot was always someone else's when the page opened.
final _chapters = Expando<({List<Chapter> chapters, int count, Library library, int generation, List<ChapterEntry> list})>();

/// Reading order: what the source lists (or listed when saved), then saved ones it doesn't list.
/// Cached until the series or library changes: a series page asks several times per frame, and
/// long series have thousands.
List<ChapterEntry> chaptersOf(Gallery series) {
  final last = _chapters[series], lib = app.library;
  if (last != null &&
      identical(last.chapters, series.chapters) &&
      last.count == series.chapters.length &&
      identical(last.library, lib) &&
      last.generation == lib.generation) {
    return last.list;
  }
  final list = Telemetry.time('chapters.all', () => List<ChapterEntry>.unmodifiable(_chaptersOf(series)), () => {'n': series.chapters.length});
  _chapters[series] = (chapters: series.chapters, count: series.chapters.length, library: lib, generation: lib.generation, list: list);
  return list;
}

final _shown = Expando<({int settings, Object? read, List<ChapterEntry> list})>();

/// How often a series' shown chapters and its reading progress were worked out.
@visibleForTesting
int shownWorkedOut = 0, progressWorkedOut = 0;

/// [chaptersOf] through the chapter filter. The page, downloads and reading all use this.
List<ChapterEntry> shownChapters(Gallery series) {
  final all = chaptersOf(series), s = app.settings, f = s.chapterFilterFor(series.key), last = _shown[all];
  // Only the read filter looks at the reading, and only at this series'.
  final read = f.read == 'all' ? null : app.history.versionOf(series.seriesKey);
  if (last != null && last.settings == s.generation && last.read == read) return last.list;
  shownWorkedOut++;
  final list = Telemetry.time('chapters.shown', () => pickChapters(all, f, (e) => e.chapter, isRead: finished, isSaved: (e) => e.item != null), () => {'n': all.length});
  final shown = identical(list, all) ? all : List<ChapterEntry>.unmodifiable(list);
  _shown[all] = (settings: s.generation, read: read, list: shown);
  return shown;
}

List<ChapterEntry> _chaptersOf(Gallery series) {
  final saved = savedSeries(series.key);
  final known = series.chapters.isNotEmpty ? series.chapters : saved?.gallery.chapters ?? const <Chapter>[];
  final out = <ChapterEntry>[];
  final seen = <String>{};
  for (final c in known) {
    final g = series.chapterOf(c);
    if (seen.add(g.key)) out.add(ChapterEntry(c, app.library.byKey[g.key]?.gallery ?? g, app.library.byKey[g.key]));
  }
  if (out.every((e) => e.chapter.number != null)) {
    final order = {for (final (i, e) in out.indexed) e.gallery.key: i};
    out.sort((a, b) {
      final n = a.chapter.number!.compareTo(b.chapter.number!);
      return n != 0 ? n : order[a.gallery.key]!.compareTo(order[b.gallery.key]!);
    });
  }
  // Saved chapters the source doesn't list (added by hand) go last.
  for (final it in saved?.chapters ?? const <LibraryItem>[]) {
    if (!seen.add(it.gallery.key)) continue;
    final g = it.gallery;
    out.add(ChapterEntry(
        g.chapter.isEmpty ? Chapter(id: it.path, title: g.title, pages: g.pages) : g.asChapter, g, it));
  }
  return out;
}

final _gaps = Expando<({int settings, List<(int, int)> gaps})>();

/// Numbers missing from what the source lists, after the language and group filter (a chapter
/// not in your language is missing for you) but not read or saved, which hide on purpose.
List<(int, int)> chapterGapsOf(Gallery series) {
  final all = chaptersOf(series), s = app.settings, last = _gaps[all];
  if (last != null && last.settings == s.generation) return last.gaps;
  final f = s.chapterFilterFor(series.key).copyWith(read: 'all', saved: 'all');
  final gaps = chapterGaps(pickChapters(all, f, (e) => e.chapter, isRead: (_) => false, isSaved: (_) => false).map((e) => e.chapter.number));
  _gaps[all] = (settings: s.generation, gaps: gaps);
  return gaps;
}

final _gapRows = Expando<({List<(int, int)> gaps, List<(int, List<(int, int)>)> at})>();

/// Where [gaps] fall in [list] as shown: after which row, and which. Usually none or a few.
List<(int, List<(int, int)>)> _gapsBetween(List<ChapterEntry> list, List<(int, int)> gaps) {
  if (gaps.isEmpty) return const [];
  final last = _gapRows[list];
  if (last != null && identical(last.gaps, gaps)) return last.at;
  final at = <(int, List<(int, int)>)>[];
  for (var k = 0; k + 1 < list.length; k++) {
    final a = list[k].chapter.number, b = list[k + 1].chapter.number;
    if (a == null || b == null) continue;
    final lo = a < b ? a.floor() : b.floor(), hi = a < b ? b.floor() : a.floor();
    if (hi - lo < 2) continue;
    final here = [for (final g in gaps) if (g.$1 > lo && g.$2 < hi) g];
    if (here.isNotEmpty) at.add((k, a < b ? here : here.reversed.toList()));
  }
  _gapRows[list] = (gaps: gaps, at: at);
  return at;
}

String _missingLabel(List<(int, int)> gaps) {
  final n = gaps.fold(0, (sum, g) => sum + g.$2 - g.$1 + 1);
  return '${n == 1 ? 'Missing chapter' : tr('Missing chapters')} ${gapsLabel(gaps)}';
}

/// Neither saved nor queued: what downloading the series again would fetch.
int missingChapters(Gallery series) {
  final list = shownChapters(series), dl = app.downloads, last = _missing[list];
  if (last != null && identical(last.downloads, dl) && last.generation == dl.generation) return last.n;
  final busy = {
    for (final t in dl.tasks)
      if (t.status != DlStatus.failed && t.status != DlStatus.done) t.gallery.key,
  };
  final n = list.where((e) => e.item == null && !busy.contains(e.gallery.key)).length;
  _missing[list] = (downloads: dl, generation: dl.generation, n: n);
  return n;
}

final _missing = Expando<({Downloads downloads, int generation, int n})>();

/// [continueAt] for the whole series, and whether anything was opened. Cached until chapters,
/// history or sources change, since the series page asks on every rebuild.
({({ChapterEntry entry, int page})? at, bool started}) seriesProgress(Gallery series) {
  final list = shownChapters(series), h = app.history, read = h.versionOf(series.seriesKey), src = app.sources[series.source], last = _progress[list];
  if (last != null && identical(last.history, h) && last.read == read && identical(last.source, src)) {
    return last.progress;
  }
  progressWorkedOut++;
  final progress = Telemetry.time('chapters.progress', () => (at: continueAt(list), started: list.any((e) => h.entries.containsKey(e.gallery.key))), () => {'n': list.length});
  _progress[list] = (history: h, read: read, source: src, progress: progress);
  return progress;
}

final _progress = Expando<({History history, Object read, Object? source, ({({ChapterEntry entry, int page})? at, bool started}) progress})>();

bool _notQueued(ChapterEntry e) {
  final t = app.downloads.taskFor(e.gallery);
  return t == null || t.status == DlStatus.failed || t.status == DlStatus.done;
}

/// Read to the last page, or marked read.
bool finished(ChapterEntry e) => app.history.finished(e.gallery);

/// The chapter read last, or once that's finished the next unfinished one, else the first
/// unfinished one. Null when nothing can be opened.
({ChapterEntry entry, int page})? continueAt(List<ChapterEntry> list) {
  final readable = [for (final e in list) if (e.readable) e];
  if (readable.isEmpty) return null;
  ChapterEntry? last;
  for (final e in readable) {
    final h = app.history.entries[e.gallery.key];
    if (h != null && !h.marked && (last == null || h.at.isAfter(app.history.entries[last.gallery.key]!.at))) last = e;
  }
  if (last != null && !finished(last)) return (entry: last, page: app.history.entries[last.gallery.key]!.page);
  final from = last == null ? 0 : readable.indexOf(last) + 1;
  final next = readable.skip(from).where((e) => !finished(e)).firstOrNull ?? readable.where((e) => !finished(e)).firstOrNull;
  return (entry: next ?? last ?? readable.first, page: 0);
}

/// For the selection bar.
List<Widget> chapterActions(BuildContext context, Gallery series, Selection sel) {
  final picked = [for (final e in chaptersOf(series)) if (sel.keys.contains(e.gallery.key)) e];
  final src = app.sources[series.source];
  final saved = [for (final e in picked) if (e.item != null) e.item!];
  final missing = [
    for (final e in picked)
      if (e.item == null && src != null && _notQueued(e)) e.gallery,
  ];
  return [
    BarAction(Icons.done_all, tr('Mark as read'), () => markChapters(context, picked, read: true, sel: sel)),
    BarAction(Icons.remove_done, tr('Mark as unread'), () => markChapters(context, picked, read: false, sel: sel)),
    if (missing.isNotEmpty)
      BarAction(Icons.download, tr('Download'), () {
        missing.forEach(app.downloads.add);
        downloadedToLibrary(context, missing, plural(missing.length, '1 chapter queued', '{n} chapters queued'));
        sel.clear();
      }),
    if (saved.isNotEmpty) BarAction(Icons.delete_outline, tr('Delete from disk'), () => deleteChapters(context, saved, sel: sel)),
  ];
}

void markChapters(BuildContext context, List<ChapterEntry> list, {required bool read, Selection? sel}) {
  if (read && !app.settings.b('priv.history')) {
    return toast(context, tr('History is off in Settings › Privacy, so Hon keeps nothing as read'));
  }
  read ? app.history.markRead([for (final e in list) e.gallery]) : app.history.markUnread([for (final e in list) e.gallery.key]);
  sel?.clear();
}

Future<void> deleteChapters(BuildContext context, List<LibraryItem> items, {Selection? sel}) async {
  final n = items.length;
  if (!await confirm(context, plural(n, 'Delete 1 chapter from disk?', 'Delete {n} chapters from disk?'), tr('Reading positions stay.'),
      ok: tr('Delete'), danger: true)) {
    return;
  }
  sel?.clear();
  for (final it in items) {
    try {
      await app.library.delete(it);
    } catch (e) {
      if (context.mounted) toast(context, tr('Could not delete: {error}', {'error': e}));
      return;
    }
  }
}

/// The saved copy if there is one, else from the source.
Future<void> openChapter(BuildContext context, Gallery series, ChapterEntry e, {int? page, bool replace = false}) =>
    openLoading(context, series.title, () => chapterReader(series, e, page: page), replace: replace);

/// The reader for one chapter, once its pages are known.
Future<Widget> chapterReader(Gallery series, ChapterEntry e, {int? page}) async {
  if (e.item != null) return readerFor(e.gallery, item: e.item, page: page);
  final src = app.sources[series.source];
  if (src == null) throw ReaderProblem(tr('Not saved, and {site} is not installed', {'site': series.source}));
  return readerFor(await src.chapter(series, e.chapter.id), page: page);
}

/// Opens the chapter where the series was left off.
Future<void> continueSeries(BuildContext context, Gallery series) {
  // Opened from a card or list: put the series page under the reader, so Back goes to its
  // chapters instead of where the card was.
  // The series' page's own context (its Read button) is that page too, not only what's under it.
  final page = context.widget is DetailScreen ? context.widget as DetailScreen : context.findAncestorWidgetOfExactType<DetailScreen>();
  if (page?.gallery.key != series.key && !readerOpening.value) {
    openDetail(context, series, item: app.library.byKey[series.key]);
  }
  return openLoading(context, series.title, () => seriesReader(series));
}

/// The reader for the chapter where the series was left off.
Future<Widget> seriesReader(Gallery series) async {
  var s = series;
  final src = app.sources[s.source];
  if (s.chapters.isEmpty && savedSeries(s.key) == null && src != null) {
    s = await fetchSeries(src, s);
  }
  final at = seriesProgress(s).at;
  if (at == null) throw ReaderProblem(tr('No chapter to read'));
  return chapterReader(s, at.entry, page: at.page);
}

final _fetching = <String, Future<Gallery>>{};

/// A series' page from its site, remembered. Asked while the same is on its way (the series page
/// and its Read button), both get the one answer.
Future<Gallery> fetchSeries(Source src, Gallery g, {void Function(Gallery first)? onPart}) {
  if (onPart != null) (_parts[g.key] ??= []).add(onPart);
  return _fetching[g.key] ??= () async {
    try {
      final d = await src.detailInParts(g, (first) {
        for (final f in [...?_parts[g.key]]) {
          f(first);
        }
      });
      rememberSeries(d);
      return d;
    } finally {
      _fetching.remove(g.key);
      _parts.remove(g.key);
    }
  }();
}

final _parts = <String, List<void Function(Gallery)>>{};

typedef ChapterLink = ({String label, Future<void> Function(BuildContext) open});

/// For the reader's last page.
Future<ChapterLink?> nextChapter(Gallery chapter) async {
  final saved = savedSeries(chapter.key);
  Gallery? series = _seen[chapter.seriesKey] ?? saved?.gallery;
  final src = app.sources[chapter.source];
  if (chapter.chapter.isNotEmpty && src != null && (series == null || series.chapters.isEmpty)) {
    try {
      series = await src.detail(chapter.series);
      rememberSeries(series);
    } on Exception {
      // Offline: only saved chapters.
    }
  }
  if (series == null) return null;
  // Position among all chapters: the current one may be filtered out by now.
  final list = chaptersOf(series), shown = {for (final e in shownChapters(series)) e.gallery.key};
  final i = list.indexWhere((e) => e.gallery.key == chapter.key);
  final next = i < 0 ? null : list.skip(i + 1).where((e) => e.readable && shown.contains(e.gallery.key)).firstOrNull;
  if (next == null) return null;
  final s = series;
  return (label: next.chapter.label, open: (BuildContext c) => openChapter(c, s, next, page: 0, replace: true));
}

List<ChapterEntry>? _ordered, _orderedFrom;
List<String>? _orderKeys;
bool? _newest;

/// [chaptersOf] in display order plus the keys selection uses, reused while valid.
List<ChapterEntry> _inOrder(Gallery series) {
  final list = shownChapters(series), newest = app.settings.s('detail.chapterOrder') == 'newest';
  if (!identical(list, _orderedFrom) || newest != _newest) {
    _orderedFrom = list;
    _newest = newest;
    _ordered = newest ? List.unmodifiable(list.reversed) : list;
    _orderKeys = List.unmodifiable([for (final e in _ordered!) e.gallery.key]);
  }
  return _ordered!;
}

/// A series' chapters as a sliver, so only rows on screen are built and hundreds of chapters
/// scroll like a few. Looks like a [Section].
class ChapterList extends StatelessWidget {
  final Gallery series;
  final Selection? selection;
  const ChapterList(this.series, {super.key, this.selection});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.library, app.history, app.settings, ?selection]),
        builder: (context, _) => Telemetry.time('chapters.build', () => _build(context), () => {'n': series.chapters.length}),
      );

  Widget _build(BuildContext context) {
          final list = _inOrder(series), total = chaptersOf(series).length;
          final f = app.settings.chapterFilterFor(series.key);
          // One copy of each chapter is on by default: it only counts once it hides some.
          final filtering = f.copyWith(onePerNumber: false).active || list.length < total;
          final p = Palette(context), text = Theme.of(context).textTheme, sel = selection;
          final gaps = total > 0 && app.settings.b('chapters.gaps') ? chapterGapsOf(series) : const <(int, int)>[];
          if (sel != null && !identical(sel.order, _orderKeys)) sel.order = _orderKeys!;
          final between = _gapsBetween(list, gaps);
          final rows = list.isEmpty ? 1 : list.length + between.length;
          // Row r → a chapter's index, or the gaps that follow chapter k.
          Object rowAt(int r) {
            var skipped = 0;
            for (final (k, g) in between) {
              final row = k + 1 + skipped;
              if (r == row) return g;
              if (r < row) break;
              skipped++;
            }
            return r - skipped;
          }
          return SliverList.builder(
            itemCount: rows + 2,
            itemBuilder: (context, i) {
              if (i == 0) {
                final head = Padding(
                  padding: EdgeInsets.fromLTRB(4, 0, 0, gaps.isEmpty ? 8 : 0),
                  child: Row(children: [
                    Expanded(
                        child: Text(
                            total == 0 ? tr('Chapters') : list.length == total ? tr('Chapters ({n})', {'n': total}) : tr('Chapters ({shown} of {n})', {'shown': list.length, 'n': total}),
                            style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
                    if (total > 0)
                      IconButton(
                        tooltip: filtering ? tr('Filter chapters (on)') : tr('Filter chapters'),
                        visualDensity: isDesktop(context) ? VisualDensity.compact : null,
                        icon: Icon(filtering ? Icons.filter_alt : Icons.filter_alt_outlined, size: 20, color: filtering ? p.s.primary : p.muted),
                        onPressed: () => editChapterFilter(context, series),
                      ),
                    // Or Select in a chapter's menu.
                    if (sel != null && list.isNotEmpty && !sel.active)
                      TextButton(
                        style: isDesktop(context)
                            ? TextButton.styleFrom(
                                minimumSize: Size.zero,
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap)
                            : TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 12)),
                        onPressed: sel.all,
                        child: Text(tr('Select all')),
                      ),
                  ]),
                );
                if (gaps.isEmpty) return head;
                return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  head,
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 0, 8),
                    child: Row(children: [
                      Icon(Icons.warning_amber_rounded, size: 16, color: StatusColors.warn(context)),
                      const SizedBox(width: 6),
                      Expanded(
                          child: Text(_missingLabel(gaps),
                              style: RowText.help(context), maxLines: 2, overflow: TextOverflow.ellipsis)),
                    ]),
                  ),
                ]);
              }
              if (i == rows + 1) return const SizedBox(height: 24);
              final first = i == 1, last = i == rows;
              return SectionRow(
                first: first,
                last: last,
                child: list.isEmpty && total > 0
                    ? Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                        child: Row(children: [
                          Expanded(child: Text(tr('No chapters match the filter'), style: TextStyle(color: p.muted))),
                          TextButton(onPressed: () => showAllChapters(series), child: Text(tr('Show all'))),
                        ]))
                    : list.isEmpty
                    ? Padding(padding: const EdgeInsets.all(16), child: Text(tr('No chapters yet'), style: TextStyle(color: p.muted)))
                    : switch (rowAt(i - 1)) {
                        final int k => _ChapterRow(series, list[k], sel, list),
                        final g => _GapRow(g as List<(int, int)>),
                      },
              );
            },
          );
  }
}

/// Listens to downloads itself, so a finished page only rebuilds rows on screen.
class _ChapterRow extends StatelessWidget {
  final Gallery series;
  final ChapterEntry e;
  final Selection? sel;
  final List<ChapterEntry> shown; // as shown, for "Mark the ones above as read"
  const _ChapterRow(this.series, this.e, this.sel, this.shown);

  void _tap(BuildContext context, {required bool done, int? page}) {
    final sel = this.sel, k = HardwareKeyboard.instance;
    if (sel != null && k.isShiftPressed) return sel.extendTo(e.gallery.key);
    if (sel != null && (sel.active || k.isControlPressed || k.isMetaPressed)) return sel.toggle(e.gallery.key);
    if (e.readable) openChapter(context, series, e, page: done ? 0 : page);
  }

  void _longPress(BuildContext context, {required bool done}) {
    final sel = this.sel;
    haptic();
    if (sel != null && sel.active) return sel.extendTo(e.gallery.key);
    if (sel != null && app.settings.s('detail.chapterLongPress') == 'select') return sel.toggle(e.gallery.key);
    _menu(context, null, done: done);
  }

  void _menu(BuildContext context, Offset? at, {required bool done}) {
    final i = shown.indexOf(e);
    final earlier = i < 0
        ? const <ChapterEntry>[]
        : app.settings.s('detail.chapterOrder') == 'newest' ? shown.sublist(i + 1) : shown.sublist(0, i);
    showActions(context, at: at, [
      MenuAct.header(e.chapter.label),
      if (e.readable) MenuAct(tr('Read'), () => openChapter(context, series, e, page: 0), icon: Icons.menu_book, quick: true),
      if (sel != null) MenuAct(tr('Select'), () => sel!.toggle(e.gallery.key), icon: Icons.check_circle_outline, quick: true),
      done
          ? MenuAct(tr('Mark as unread'), () => markChapters(context, [e], read: false), icon: Icons.remove_done)
          : MenuAct(tr('Mark as read'), () => markChapters(context, [e], read: true), icon: Icons.done_all),
      if (earlier.isNotEmpty) MenuAct(tr('Mark earlier ones as read'), () => markChapters(context, earlier, read: true), icon: Icons.playlist_add_check),
      if (e.item != null) MenuAct(tr('Delete from disk…'), () => deleteItem(context, e.item!), icon: Icons.delete_outline, danger: true),
    ]);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app.downloads,
        builder: (context, _) {
          final src = app.sources[series.source];
          final p = Palette(context), text = Theme.of(context).textTheme;
          final h = app.history.entries[e.gallery.key];
          final done = finished(e);
          final pages = e.gallery.pages > 0 ? e.gallery.pages : e.chapter.pages;
          final task = app.downloads.taskFor(e.gallery);
          final busy = task != null && task.status != DlStatus.failed && task.status != DlStatus.done;
          final facts = [
            if (e.chapter.posted != null && e.chapter.posted!.year > 2000) e.chapter.posted!.toIso8601String().substring(0, 10),
            if (e.chapter.groups.isNotEmpty) e.chapter.groups.join(', '),
            if (e.chapter.language.isNotEmpty) e.chapter.language.toUpperCase(),
            if (h != null && !done && pages > 0) tr('Page {page} of {pages}', {'page': h.page + 1, 'pages': pages}) else if (pages > 0) plural(pages, '1 page', '{n} pages'),
            if (e.item != null) tr('Saved'),
          ];
          final picking = sel?.active ?? false, picked = sel?.keys.contains(e.gallery.key) ?? false;
          Widget trailing;
          if (picking) {
            // Same size as the buttons it replaces.
            trailing = SizedBox(
                width: 48,
                height: 48,
                child: Icon(picked ? Icons.check_circle : Icons.radio_button_unchecked, color: picked ? p.s.primary : p.muted));
          } else if (e.item != null) {
            trailing = RowIconButton(
                tooltip: tr('Saved'),
                icon: Icon(Icons.download_done, color: p.s.primary),
                onPressed: () => showActions(context, [
                      MenuAct.header(e.chapter.label),
                      MenuAct(tr('Delete from disk…'), () => deleteItem(context, e.item!), icon: Icons.delete_outline, danger: true),
                    ]));
          } else if (busy) {
            trailing = RowIconButton(
                tooltip: tr('Cancel download'),
                icon: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                        strokeWidth: 2.5,
                        value: task.done == 0 || task.gallery.pages == 0 ? null : task.done / task.gallery.pages)),
                onPressed: () => app.downloads.remove(task));
          } else if (src != null) {
            trailing = RowIconButton(
                tooltip: task?.status == DlStatus.failed ? tr('Retry download: {error}', {'error': task!.error}) : tr('Download'),
                icon: Icon(task?.status == DlStatus.failed ? Icons.replay : Icons.download_outlined),
                onPressed: () {
                  if (app.downloads.add(e.gallery)) downloadedToLibrary(context, [e.gallery], tr('Chapter queued'));
                });
          } else {
            trailing = const SizedBox(width: 48);
          }
          return InkWell(
            onTap: e.readable || sel != null ? () => _tap(context, done: done, page: h?.page) : null,
            onLongPress: () => _longPress(context, done: done),
            onSecondaryTapUp: (d) => _menu(context, d.globalPosition, done: done),
            child: Ink(
             color: picked ? p.s.primaryContainer.withValues(alpha: .45) : null,
             child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 4, 6),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(e.chapter.label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodyLarge?.copyWith(
                            color: done || !e.readable ? p.muted : null, fontWeight: h != null && !done ? FontWeight.w600 : null)),
                    if (facts.isNotEmpty)
                      Text(facts.join('  ·  '), style: text.bodySmall?.copyWith(color: p.muted)),
                  ]),
                ),
                trailing,
              ]),
             ),
            ),
          );
        },
      );
}

/// Where chapters are missing, between the ones around them.
class _GapRow extends StatelessWidget {
  final List<(int, int)> gaps;
  const _GapRow(this.gaps);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        child: Row(children: [
          Icon(Icons.warning_amber_rounded, size: 18, color: StatusColors.warn(context)),
          const SizedBox(width: 10),
          Expanded(child: Text(_missingLabel(gaps), style: RowText.help(context))),
        ]),
      );
}
