import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/chapter_filter.dart';
import '../core/downloads.dart';
import '../core/library.dart';
import '../core/models.dart';
import 'chapter_filter_sheet.dart';
import 'desktop.dart';
import 'detail_screen.dart';
import 'gallery_card.dart';
import 'widgets.dart';

/// One chapter of a series as Hon can open it: saved, or from its source.
class ChapterEntry {
  final Chapter chapter;
  final Gallery gallery; // the chapter's gallery (series fields, chapter's pages)
  final LibraryItem? item; // its saved copy
  const ChapterEntry(this.chapter, this.gallery, this.item);

  bool get readable => item != null || app.sources.containsKey(gallery.source);
}

/// Series seen this session with their chapter lists, so the reader knows what comes next.
final _seen = <String, Gallery>{};

void rememberSeries(Gallery series) {
  if (series.isSeries && series.chapters.isNotEmpty) _seen[series.seriesKey] = series;
}

/// The saved series [key] belongs to: the series item itself, or the one holding that chapter.
LibraryItem? savedSeries(String key) {
  final it = app.library.byKey[key];
  if (it != null && it.isSeries) return it;
  return app.library.items.where((s) => s.isSeries && s.chapters.any((c) => c.gallery.key == key)).firstOrNull;
}

({Gallery series, List<Chapter> chapters, int count, Library library, int generation, List<ChapterEntry> list})? _lastChapters;

/// Every chapter of [series] in reading order: the ones its source lists (or listed when it was
/// saved), and saved ones it doesn't list. A series page asks several times per frame, and a long
/// series has thousands, so the last answer is kept until the series or the library changes.
List<ChapterEntry> chaptersOf(Gallery series) {
  final last = _lastChapters, lib = app.library;
  if (last != null &&
      identical(last.series, series) &&
      identical(last.chapters, series.chapters) &&
      last.count == series.chapters.length &&
      identical(last.library, lib) &&
      last.generation == lib.generation) {
    return last.list;
  }
  final list = List<ChapterEntry>.unmodifiable(_chaptersOf(series));
  _lastChapters = (series: series, chapters: series.chapters, count: series.chapters.length, library: lib, generation: lib.generation, list: list);
  return list;
}

({List<ChapterEntry> from, int settings, int history, List<ChapterEntry> list})? _lastShown;

/// [chaptersOf] through the series' chapter filter: what its page lists, downloading it
/// fetches, and reading goes through.
List<ChapterEntry> shownChapters(Gallery series) {
  final all = chaptersOf(series), s = app.settings, h = app.history, last = _lastShown;
  if (last != null && identical(last.from, all) && last.settings == s.generation && last.history == h.generation) return last.list;
  final list = pickChapters(all, s.chapterFilterFor(series.key), (e) => e.chapter, isRead: finished, isSaved: (e) => e.item != null);
  _lastShown = (from: all, settings: s.generation, history: h.generation, list: identical(list, all) ? all : List.unmodifiable(list));
  return _lastShown!.list;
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
  // Saved chapters the source doesn't list (added by hand) come last.
  for (final it in saved?.chapters ?? const <LibraryItem>[]) {
    if (!seen.add(it.gallery.key)) continue;
    final g = it.gallery;
    out.add(ChapterEntry(
        g.chapter.isEmpty ? Chapter(id: it.path, title: g.title, pages: g.pages) : g.asChapter, g, it));
  }
  return out;
}

/// How many chapters of [series] are neither saved nor on their way: what downloading the
/// series again would fetch.
int missingChapters(Gallery series) {
  final list = shownChapters(series), dl = app.downloads, last = _lastMissing;
  if (last != null && identical(last.list, list) && identical(last.downloads, dl) && last.generation == dl.generation) return last.n;
  final busy = {
    for (final t in dl.tasks)
      if (t.status != DlStatus.failed && t.status != DlStatus.done) t.gallery.key,
  };
  final n = list.where((e) => e.item == null && !busy.contains(e.gallery.key)).length;
  _lastMissing = (list: list, downloads: dl, generation: dl.generation, n: n);
  return n;
}

({List<ChapterEntry> list, Downloads downloads, int generation, int n})? _lastMissing;

/// [continueAt] for a whole series, and whether any of its chapters was opened. Kept until the
/// chapters, the history or the installed sources change: a series page asks on every rebuild.
({({ChapterEntry entry, int page})? at, bool started}) seriesProgress(Gallery series) {
  final list = shownChapters(series), h = app.history, src = app.sources[series.source], last = _lastProgress;
  if (last != null && identical(last.list, list) && identical(last.history, h) && last.generation == h.generation && identical(last.source, src)) {
    return last.progress;
  }
  final progress = (at: continueAt(list), started: list.any((e) => h.entries.containsKey(e.gallery.key)));
  _lastProgress = (list: list, history: h, generation: h.generation, source: src, progress: progress);
  return progress;
}

({List<ChapterEntry> list, History history, int generation, Object? source, ({({ChapterEntry entry, int page})? at, bool started}) progress})? _lastProgress;

bool _notQueued(ChapterEntry e) {
  final t = app.downloads.taskFor(e.gallery);
  return t == null || t.status == DlStatus.failed || t.status == DlStatus.done;
}

/// Whether [e] was read to its last page, or marked read.
bool finished(ChapterEntry e) => app.history.finished(e.gallery);

/// Where to pick a series up: the chapter read last, or once that one is finished, the next
/// one not finished (marked read counts), else the first one not finished. Null when nothing
/// can be opened.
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

/// What can be done with the chapters picked in [sel], for its selection bar.
List<Widget> chapterActions(BuildContext context, Gallery series, Selection sel) {
  final picked = [for (final e in chaptersOf(series)) if (sel.keys.contains(e.gallery.key)) e];
  final src = app.sources[series.source];
  final saved = [for (final e in picked) if (e.item != null) e.item!];
  final missing = [
    for (final e in picked)
      if (e.item == null && src != null && _notQueued(e)) e.gallery,
  ];
  return [
    BarAction(Icons.done_all, 'Mark as read', () => markChapters(context, picked, read: true, sel: sel)),
    BarAction(Icons.remove_done, 'Mark as unread', () => markChapters(context, picked, read: false, sel: sel)),
    if (missing.isNotEmpty)
      BarAction(Icons.download, 'Download', () {
        missing.forEach(app.downloads.add);
        toast(context, missing.length == 1 ? '1 chapter queued' : '${missing.length} chapters queued');
        sel.clear();
      }),
    if (saved.isNotEmpty) BarAction(Icons.delete_outline, 'Delete from disk', () => deleteChapters(context, saved, sel: sel)),
  ];
}

void markChapters(BuildContext context, List<ChapterEntry> list, {required bool read, Selection? sel}) {
  if (read && !app.settings.b('priv.history')) {
    return toast(context, 'History is off in Settings › Privacy, so Hon keeps nothing as read');
  }
  read ? app.history.markRead([for (final e in list) e.gallery]) : app.history.markUnread([for (final e in list) e.gallery.key]);
  sel?.clear();
}

Future<void> deleteChapters(BuildContext context, List<LibraryItem> items, {Selection? sel}) async {
  final n = items.length;
  if (!await confirm(context, n == 1 ? 'Delete 1 chapter from disk?' : 'Delete $n chapters from disk?', 'Reading positions stay.',
      ok: 'Delete', danger: true)) {
    return;
  }
  sel?.clear();
  for (final it in items) {
    try {
      await app.library.delete(it);
    } catch (e) {
      if (context.mounted) toast(context, 'Could not delete: $e');
      return;
    }
  }
}

/// Opens [e]: its saved copy when there is one, else the chapter from its source.
Future<void> openChapter(BuildContext context, Gallery series, ChapterEntry e, {int? page, bool replace = false}) async {
  if (e.item != null) return openReader(context, e.gallery, item: e.item, page: page, replace: replace);
  final src = app.sources[series.source];
  if (src == null) return toast(context, 'Not saved, and ${series.source} is not installed');
  final Gallery g;
  try {
    g = await src.chapter(series, e.chapter.id);
  } catch (err) {
    if (context.mounted) toast(context, '$err');
    return;
  }
  if (context.mounted) await openReader(context, g, page: page, replace: replace);
}

/// Opens where the series was left off.
Future<void> continueSeries(BuildContext context, Gallery series) async {
  var s = series;
  final src = app.sources[s.source];
  if (s.chapters.isEmpty && savedSeries(s.key) == null && src != null) {
    try {
      s = await src.detail(s);
      rememberSeries(s);
    } catch (err) {
      if (context.mounted) toast(context, '$err');
      return;
    }
  }
  final at = seriesProgress(s).at;
  if (!context.mounted) return;
  if (at == null) return toast(context, 'No chapter to read');
  // Read from a card or a list: open the series' page under the reader, so Back leads to its
  // chapters rather than to where the card was.
  if (context.findAncestorWidgetOfExactType<DetailScreen>()?.gallery.key != s.key) {
    openDetail(context, series, item: app.library.byKey[series.key]);
  }
  await openChapter(context, s, at.entry, page: at.page);
}

typedef ChapterLink = ({String label, Future<void> Function(BuildContext) open});

/// The chapter after [chapter], for the reader's last page.
Future<ChapterLink?> nextChapter(Gallery chapter) async {
  final saved = savedSeries(chapter.key);
  Gallery? series = _seen[chapter.seriesKey] ?? saved?.gallery;
  final src = app.sources[chapter.source];
  if (chapter.chapter.isNotEmpty && src != null && (series == null || series.chapters.isEmpty)) {
    try {
      series = await src.detail(chapter.series);
      rememberSeries(series);
    } on Exception {
      // Offline: only saved chapters follow.
    }
  }
  if (series == null) return null;
  // From where the chapter is among all of them: the one being read may be filtered out by now.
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

/// [chaptersOf] in the order the page shows, and the keys a selection goes by, reused while they hold.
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

/// A series' chapters on its page: read state, saved state, and a download per chapter.
/// A series' chapters as a sliver: only the rows on screen are built, so a series with
/// hundreds of chapters scrolls as lightly as a short one. Looks like a [Section].
class ChapterList extends StatelessWidget {
  final Gallery series;
  final Selection? selection;
  const ChapterList(this.series, {super.key, this.selection});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.library, app.history, app.settings, ?selection]),
        builder: (context, _) {
          final list = _inOrder(series), total = chaptersOf(series).length;
          final filter = app.settings.chapterFilterFor(series.key);
          final p = Palette(context), text = Theme.of(context).textTheme, sel = selection;
          if (sel != null && !identical(sel.order, _orderKeys)) sel.order = _orderKeys!;
          final rows = list.isEmpty ? 1 : list.length;
          return SliverList.builder(
            itemCount: rows + 2,
            itemBuilder: (context, i) {
              if (i == 0) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(4, 0, 0, 8),
                  child: Row(children: [
                    Expanded(
                        child: Text(
                            total == 0 ? 'Chapters' : list.length == total ? 'Chapters ($total)' : 'Chapters (${list.length} of $total)',
                            style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
                    if (total > 0)
                      IconButton(
                        tooltip: filter.active ? 'Filter chapters (on)' : 'Filter chapters',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(filter.active ? Icons.filter_alt : Icons.filter_alt_outlined, size: 20, color: filter.active ? p.s.primary : p.muted),
                        onPressed: () => editChapterFilter(context, series),
                      ),
                    // Or Select in a chapter's menu (long-press, right-click).
                    if (sel != null && list.isNotEmpty && !sel.active)
                      TextButton(
                        style: TextButton.styleFrom(
                            minimumSize: Size.zero,
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                        onPressed: sel.all,
                        child: const Text('Select all'),
                      ),
                  ]),
                );
              }
              if (i == rows + 1) return const SizedBox(height: 24);
              final first = i == 1, last = i == rows;
              return _CardRow(
                first: first,
                last: last,
                child: list.isEmpty && total > 0
                    ? Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                        child: Row(children: [
                          Expanded(child: Text('No chapters match the filter', style: TextStyle(color: p.muted))),
                          TextButton(onPressed: () => showAllChapters(series), child: const Text('Show all')),
                        ]))
                    : list.isEmpty
                    ? Padding(padding: const EdgeInsets.all(16), child: Text('No chapters yet', style: TextStyle(color: p.muted)))
                    : _ChapterRow(series, list[i - 1], sel, list),
              );
            },
          );
        },
      );
}

/// One row of a [Section]-looking card that is built row by row.
class _CardRow extends StatelessWidget {
  final bool first, last;
  final Widget child;
  const _CardRow({required this.first, required this.last, required this.child});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context);
    const r = Radius.circular(10);
    final radius = BorderRadius.vertical(top: first ? r : Radius.zero, bottom: last ? r : Radius.zero);
    return ClipRect(
      child: Stack(children: [
        // The card's outline, cut to this row: middle rows only show its sides.
        Positioned(
          left: 0,
          right: 0,
          top: first ? 0 : -12,
          bottom: last ? 0 : -12,
          child: DecoratedBox(
              decoration: ShapeDecoration(color: p.card, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: p.side))),
        ),
        ClipRRect(
          borderRadius: radius,
          child: Material(
            type: MaterialType.transparency,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (!first) Divider(height: 1, thickness: 1, color: p.border.withValues(alpha: .6)),
              child,
            ]),
          ),
        ),
      ]),
    );
  }
}

/// A chapter: its own listener on downloads, so a page downloaded rebuilds only what is on
/// screen.
class _ChapterRow extends StatelessWidget {
  final Gallery series;
  final ChapterEntry e;
  final Selection? sel;
  final List<ChapterEntry> shown; // the list as shown, for "Mark the ones above as read"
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
      if (e.readable) MenuAct('Read', () => openChapter(context, series, e, page: 0), icon: Icons.menu_book, quick: true),
      if (sel != null) MenuAct('Select', () => sel!.toggle(e.gallery.key), icon: Icons.check_circle_outline, quick: true),
      done
          ? MenuAct('Mark as unread', () => markChapters(context, [e], read: false), icon: Icons.remove_done)
          : MenuAct('Mark as read', () => markChapters(context, [e], read: true), icon: Icons.done_all),
      if (earlier.isNotEmpty) MenuAct('Mark earlier ones as read', () => markChapters(context, earlier, read: true), icon: Icons.playlist_add_check),
      if (e.item != null) MenuAct('Delete from disk…', () => deleteItem(context, e.item!), icon: Icons.delete_outline, danger: true),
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
            if (h != null && !done && pages > 0) 'Page ${h.page + 1} of $pages' else if (pages > 0) '$pages pages',
            if (e.item != null) 'Saved',
          ];
          final picking = sel?.active ?? false, picked = sel?.keys.contains(e.gallery.key) ?? false;
          Widget trailing;
          if (picking) {
            // Same size as the buttons it stands in for.
            trailing = SizedBox(
                width: 48,
                height: 48,
                child: Icon(picked ? Icons.check_circle : Icons.radio_button_unchecked, color: picked ? p.s.primary : p.muted));
          } else if (e.item != null) {
            trailing = IconButton(
                tooltip: 'Saved',
                icon: Icon(Icons.download_done, color: p.s.primary),
                onPressed: () => showActions(context, [
                      MenuAct.header(e.chapter.label),
                      MenuAct('Delete from disk…', () => deleteItem(context, e.item!), icon: Icons.delete_outline, danger: true),
                    ]));
          } else if (busy) {
            trailing = IconButton(
                tooltip: 'Cancel download',
                icon: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                        strokeWidth: 2.5,
                        value: task.done == 0 || task.gallery.pages == 0 ? null : task.done / task.gallery.pages)),
                onPressed: () => app.downloads.remove(task));
          } else if (src != null) {
            trailing = IconButton(
                tooltip: task?.status == DlStatus.failed ? 'Retry download: ${task!.error}' : 'Download',
                icon: Icon(task?.status == DlStatus.failed ? Icons.replay : Icons.download_outlined),
                onPressed: () => app.downloads.add(e.gallery));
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
