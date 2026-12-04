import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/downloads.dart';
import '../core/library.dart';
import '../core/models.dart';
import 'desktop.dart';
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

/// Every chapter of [series] in reading order: the ones its source lists (or listed when it was
/// saved), and saved ones it doesn't list.
List<ChapterEntry> chaptersOf(Gallery series) {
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
int missingChapters(Gallery series) => chaptersOf(series).where((e) {
      if (e.item != null) return false;
      final t = app.downloads.taskFor(e.gallery);
      return t == null || t.status == DlStatus.failed || t.status == DlStatus.done;
    }).length;

/// Whether [e] was read to its last page.
bool finished(ChapterEntry e) {
  final h = app.history.entries[e.gallery.key];
  final pages = h?.gallery.pages ?? e.gallery.pages;
  return h != null && pages > 0 && h.page >= pages - 1;
}

/// Where to pick a series up: the chapter read last, or the one after it once that one is
/// finished, else the first. Null when nothing can be opened.
({ChapterEntry entry, int page})? continueAt(List<ChapterEntry> list) {
  final readable = [for (final e in list) if (e.readable) e];
  if (readable.isEmpty) return null;
  ChapterEntry? last;
  for (final e in readable) {
    final h = app.history.entries[e.gallery.key];
    if (h != null && (last == null || h.at.isAfter(app.history.entries[last.gallery.key]!.at))) last = e;
  }
  if (last == null) return (entry: readable.first, page: 0);
  if (!finished(last)) return (entry: last, page: app.history.entries[last.gallery.key]!.page);
  final i = readable.indexOf(last);
  return i + 1 < readable.length ? (entry: readable[i + 1], page: 0) : (entry: last, page: 0);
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
  final at = continueAt(chaptersOf(s));
  if (!context.mounted) return;
  if (at == null) return toast(context, 'No chapter to read');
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
  final list = chaptersOf(series);
  final i = list.indexWhere((e) => e.gallery.key == chapter.key);
  final next = i < 0 ? null : list.skip(i + 1).where((e) => e.readable).firstOrNull;
  if (next == null) return null;
  final s = series;
  return (label: next.chapter.label, open: (BuildContext c) => openChapter(c, s, next, page: 0, replace: true));
}

/// A series' chapters on its page: read state, saved state, and a download per chapter.
/// A series' chapters as a sliver: only the rows on screen are built, so a series with
/// hundreds of chapters scrolls as lightly as a short one. Looks like a [Section].
class ChapterList extends StatelessWidget {
  final Gallery series;
  const ChapterList(this.series, {super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.library, app.history, app.settings]),
        builder: (context, _) {
          var list = chaptersOf(series);
          if (app.settings.s('detail.chapterOrder') == 'newest') list = list.reversed.toList();
          final p = Palette(context), text = Theme.of(context).textTheme;
          final rows = list.isEmpty ? 1 : list.length;
          return SliverList.builder(
            itemCount: rows + 2,
            itemBuilder: (context, i) {
              if (i == 0) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                  child: Text(list.isEmpty ? 'Chapters' : 'Chapters (${list.length})', style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                );
              }
              if (i == rows + 1) return const SizedBox(height: 24);
              final first = i == 1, last = i == rows;
              return _CardRow(
                first: first,
                last: last,
                child: list.isEmpty
                    ? Padding(padding: const EdgeInsets.all(16), child: Text('No chapters yet', style: TextStyle(color: p.muted)))
                    : _ChapterRow(series, list[i - 1]),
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
  const _ChapterRow(this.series, this.e);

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
            if (h != null && !done && pages > 0) 'Page ${h.page + 1} of $pages' else if (pages > 0) '$pages pages',
            if (e.item != null) 'Saved',
          ];
          Widget trailing;
          if (e.item != null) {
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
            onTap: e.readable ? () => openChapter(context, series, e, page: done ? 0 : h?.page) : null,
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
          );
        },
      );
}
