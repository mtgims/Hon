import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/chapter_filter.dart';
import '../core/downloads.dart';
import '../core/library.dart';
import '../core/local_pages.dart';
import '../core/models.dart';
import '../core/reading.dart' show ChapterPages, Neighbour;
import '../core/telemetry.dart';
import '../core/l10n.dart';
import 'chapter_filter_sheet.dart';
import 'kit/kit.dart';
import 'detail_screen.dart';
import 'reader_screen.dart' show ReaderProblem;
import 'gallery_card.dart';
import 'shelf_ui.dart';
import 'tokens.dart';
import 'widgets.dart';
import 'navigation.dart';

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

/// For the selection bar.
List<Widget> chapterActions(BuildContext context, Gallery series, Selection sel) {
  final picked = [for (final e in app.chapters.of(series)) if (sel.keys.contains(e.gallery.key)) e];
  final src = app.sources[series.source];
  final saved = [for (final e in picked) if (e.item != null) e.item!];
  final missing = [
    for (final e in picked)
      if (e.item == null && src != null && app.chapters.notQueued(e)) e.gallery,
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
  read ? app.history.markRead([for (final e in list) e.gallery]) : app.history.markUnread([for (final e in list) e.gallery]);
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
      await app.deleteFiles(it);
    } catch (e) {
      if (context.mounted) toast(context, tr('Could not delete: {error}', {'error': e}));
      return;
    }
  }
}

/// The saved copy if there is one, else from the source.
Future<void> openChapter(BuildContext context, Gallery series, ChapterEntry e, {Spot? at, bool replace = false}) =>
    openLoading(context, series.title, () => chapterReader(series, e, at: at), replace: replace);

/// The reader for one chapter, once its pages are known.
Future<Widget> chapterReader(Gallery series, ChapterEntry e, {Spot? at}) async {
  if (e.item != null) return readerFor(e.gallery, item: e.item, at: at);
  final src = app.sources[series.source];
  if (src == null) throw ReaderProblem(tr('Not saved, and {site} is not installed', {'site': series.source}));
  return readerFor(await src.chapter(series, e.chapter.id), at: at);
}

/// Opens the chapter where the series was left off.
Future<void> continueSeries(BuildContext context, Gallery series) {
  // Opened from a card or list: put the series page under the reader, so Back goes to its
  // chapters instead of where the card was.
  // The series' page's own context (its Read button) is that page too, not only what's under it.
  final page = context.widget is DetailScreen ? context.widget as DetailScreen : context.findAncestorWidgetOfExactType<DetailScreen>();
  if (page?.gallery.key != series.key && !nav.readerOpening.value) {
    openDetail(context, series, item: app.library.byKey[series.key]);
  }
  return openLoading(context, series.title, () => seriesReader(series));
}

/// The reader for the chapter where the series was left off.
Future<Widget> seriesReader(Gallery series) async {
  var s = await app.shelf.withStoredChapters(series);
  await app.history.loadSeries(s.seriesKey);
  final src = app.sources[s.source];
  if (s.chapters.isEmpty && app.chapters.savedSeries(s.key) == null && src != null) {
    s = await app.series.get(src, s);
  }
  final at = app.chapters.progress(s).at;
  if (at == null) throw ReaderProblem(tr('No chapter to read'));
  return chapterReader(s, at.entry, at: at.spot);
}


/// The series [chapter] is of, with its chapters: as last seen, the library's, or its site's. Null
/// when none of them has it.
Future<Gallery?> seriesOf(Gallery chapter) async {
  final saved = app.chapters.savedSeries(chapter.key);
  Gallery? series = app.series.known(chapter.seriesKey) ?? saved?.gallery;
  if (series == null || series.chapters.isEmpty) {
    if (app.shelf[chapter.seriesKey] case final e?) {
      final stored = await app.shelf.withStoredChapters(e.gallery);
      if (stored.chapters.isNotEmpty) series = stored;
    }
  }
  final src = app.sources[chapter.source];
  if (chapter.chapter.isNotEmpty && src != null && (series == null || series.chapters.isEmpty)) {
    try {
      series = await app.series.get(src, chapter.series);
    } on Exception {
      // Offline: only saved chapters.
    }
  }
  return series;
}

/// The chapter after ([direction] 1) or before (-1) [chapter] among those shown, to read on into.
Future<Neighbour?> neighbourChapter(Gallery chapter, int direction) async {
  final series = await seriesOf(chapter);
  if (series == null) return null;
  // Position among all chapters: the current one may be filtered out by now.
  final list = app.chapters.of(series), shown = {for (final e in app.chapters.shown(series)) e.gallery.key};
  final i = list.indexWhere((e) => e.gallery.key == chapter.key);
  if (i < 0) return null;
  final run = direction > 0 ? list.skip(i + 1) : list.take(i).toList().reversed;
  final next = run.where((e) => app.chapters.readable(e) && shown.contains(e.gallery.key)).firstOrNull;
  if (next == null) return null;
  return (label: next.chapter.label, load: () => chapterPages(series, next));
}

/// A chapter's pages: its saved copy's, or else its source's.
Future<ChapterPages> chapterPages(Gallery series, ChapterEntry e) async {
  if (e.item case final item?) {
    final List<LocalPage> pages;
    try {
      pages = await app.library.pages(item);
    } catch (err) {
      throw ReaderProblem(tr('Could not open: {error}', {'error': err}));
    }
    if (pages.isEmpty) throw ReaderProblem(tr('No images found in this gallery'));
    return (gallery: e.gallery, pages: pages);
  }
  final src = app.sources[series.source];
  if (src == null) throw ReaderProblem(tr('Not saved, and {site} is not installed', {'site': series.source}));
  return (gallery: await src.chapter(series, e.chapter.id), pages: null);
}

List<ChapterEntry>? _ordered, _orderedFrom;
List<String>? _orderKeys;
bool? _newest;

/// [ChapterLists.of] in display order plus the keys selection uses, reused while valid.
List<ChapterEntry> _inOrder(Gallery series) {
  final list = app.chapters.shown(series), newest = app.settings.s('detail.chapterOrder') == 'newest';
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

  /// The key of the one being read beside the list; null in a list by itself.
  final String? now;

  /// Reads a chapter, in place of opening the reader.
  final void Function(ChapterEntry e, Spot? at)? onRead;
  const ChapterList(this.series, {super.key, this.selection, this.now, this.onRead});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.library, app.history, app.settings, ?selection]),
        builder: (context, _) => Telemetry.time('chapters.build', () => _build(context), () => {'n': series.chapters.length}),
      );

  Widget _build(BuildContext context) {
          final list = _inOrder(series), total = app.chapters.of(series).length;
          final f = app.settings.chapterFilterFor(series.key);
          // One copy of each chapter is on by default: it only counts once it hides some.
          final filtering = f.copyWith(onePerNumber: false).active || list.length < total;
          final p = Palette(context), text = Theme.of(context).textTheme, sel = selection;
          final gaps = total > 0 && app.settings.b('chapters.gaps') ? app.chapters.gaps(series) : const <(int, int)>[];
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
          Widget item(BuildContext context, int i) {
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
                        padding: PlainRows.of(context) ? const EdgeInsets.only(left: 4) : const EdgeInsets.fromLTRB(16, 8, 8, 8),
                        child: Row(children: [
                          Expanded(child: Text(tr('No chapters match the filter'), style: TextStyle(color: p.muted))),
                          TextButton(onPressed: () => showAllChapters(series), child: Text(tr('Show all'))),
                        ]))
                    : list.isEmpty
                    ? Padding(padding: PlainRows.of(context) ? const EdgeInsets.symmetric(horizontal: 4, vertical: 8) : const EdgeInsets.all(16), child: Text(tr('No chapters yet'), style: TextStyle(color: p.muted)))
                    : switch (rowAt(i - 1)) {
                        final int k => _ChapterRow(series, list[k], sel, list, now: now, onRead: onRead),
                        final g => _GapRow(g as List<(int, int)>),
                      },
              );
          }
          if (!PlainRows.of(context)) return SliverList.builder(itemCount: rows + 2, itemBuilder: item);
          return SliverMainAxisGroup(slivers: [
            SliverToBoxAdapter(child: item(context, 0)),
            if (list.isEmpty)
              SliverToBoxAdapter(child: item(context, 1))
            // All as tall, so opening far down the list builds only what's there.
            else SliverFixedExtentList.builder(itemExtent: _plainHeight(context), itemCount: rows, itemBuilder: (context, i) => item(context, i + 1)),
            SliverToBoxAdapter(child: item(context, rows + 1)),
          ]);
  }
}

/// How tall a chapter's row is in [PlainRows].
double _plainHeight(BuildContext context) => math.max(40, measureText(context, 'Ag', Theme.of(context).textTheme.bodyLarge).height + 12);

/// How far down a [ChapterList] in [PlainRows] [e]'s row is.
double chapterOffset(BuildContext context, Gallery series, ChapterEntry e) {
  final list = _inOrder(series), at = list.indexWhere((x) => x.gallery.key == e.gallery.key);
  final gaps = app.settings.b('chapters.gaps') ? app.chapters.gaps(series) : const <(int, int)>[];
  final before = _gapsBetween(list, gaps).where((g) => g.$1 < at).length;
  return 40 + (at + before) * _plainHeight(context);
}

class UnreadDot extends StatelessWidget {
  const UnreadDot({super.key});
  @override
  Widget build(BuildContext context) => Semantics(
        label: tr('Unread'),
        child: Container(width: 6, height: 6, decoration: BoxDecoration(color: Palette(context).s.primary, shape: BoxShape.circle)),
      );
}

/// "Chapter 212, page 12 of 19"; [chapter] is empty for a single book, [pages] 0 when not known.
String spotLabel(String chapter, int page, int pages) {
  if (chapter.isEmpty) return pages > 0 ? tr('Page {page} of {pages}', {'page': page + 1, 'pages': pages}) : tr('Page {page}', {'page': page + 1});
  if (page == 0) return chapter;
  return pages > 0
      ? tr('{chapter}, page {page} of {pages}', {'chapter': chapter, 'page': page + 1, 'pages': pages})
      : tr('{chapter}, page {page}', {'chapter': chapter, 'page': page + 1});
}

/// "Continue: Chapter 4".
String readLabel(Gallery series) {
  final (:at, :started) = app.chapters.progress(series);
  return at == null ? tr('Read') : '${started ? tr('Continue') : tr('Read')}: ${at.entry.chapter.label}';
}

/// Listens to downloads itself, so a finished page only rebuilds rows on screen.
class _ChapterRow extends StatelessWidget {
  final Gallery series;
  final ChapterEntry e;
  final Selection? sel;
  final List<ChapterEntry> shown; // as shown, for "Mark the ones above as read"
  final String? now;
  final void Function(ChapterEntry e, Spot? at)? onRead;
  const _ChapterRow(this.series, this.e, this.sel, this.shown, {this.now, this.onRead});

  void _read(BuildContext context, Spot? at) => onRead != null ? onRead!(e, at) : unawaited(openChapter(context, series, e, at: at));

  void _tap(BuildContext context, {required bool done, Spot? spot}) {
    final sel = this.sel, k = HardwareKeyboard.instance;
    if (sel != null && k.isShiftPressed) return sel.extendTo(e.gallery.key);
    if (sel != null && (sel.active || k.isControlPressed || k.isMetaPressed)) return sel.toggle(e.gallery.key);
    if (app.chapters.readable(e)) _read(context, done ? chapterStart : spot);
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
      if (app.chapters.readable(e)) MenuAct(tr('Read'), () => _read(context, chapterStart), icon: Icons.menu_book, quick: true),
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
        listenable: Listenable.merge([app.downloads, app.downloads.part(e.gallery.key)]),
        builder: (context, _) {
          final src = app.sources[series.source];
          final p = Palette(context), text = Theme.of(context).textTheme;
          final h = app.history.of(e.gallery);
          final done = app.chapters.finished(e);
          final pages = e.gallery.pages > 0 ? e.gallery.pages : e.chapter.pages;
          final task = app.downloads.taskFor(e.gallery);
          final busy = task != null && task.status != DlStatus.failed && task.status != DlStatus.done;
          final reached = h != null && !done && pages > 0 ? tr('Page {page} of {pages}', {'page': h.page + 1, 'pages': pages}) : null;
          final facts = PlainRows.shortOf(context) ? [if (reached == null && pages > 0) plural(pages, '1 page', '{n} pages')] : [
            if (e.chapter.posted != null && e.chapter.posted!.year > 2000) e.chapter.posted!.toIso8601String().substring(0, 10),
            if (e.chapter.groups.isNotEmpty) e.chapter.groups.join(', '),
            if (e.chapter.language.isNotEmpty) e.chapter.language.toUpperCase(),
            if (reached == null && pages > 0) plural(pages, '1 page', '{n} pages'),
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
                    child: Spinner(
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
          final plain = PlainRows.of(context), here = now == e.gallery.key, started = now == null ? h != null && !done : here;
          final under = reached != null || facts.isNotEmpty
              ? Text.rich(
                  TextSpan(children: [
                    if (reached != null) TextSpan(text: reached, style: TextStyle(color: p.s.primary)),
                    if (reached != null && facts.isNotEmpty) const TextSpan(text: '  ·  '),
                    TextSpan(text: facts.join('  ·  ')),
                  ]),
                  maxLines: plain ? 1 : null,
                  overflow: plain ? TextOverflow.ellipsis : null,
                  style: text.bodySmall?.copyWith(color: done && !plain ? p.done : p.muted))
              : null;
          final radius = plain ? BorderRadius.circular(Radii.sm) : null;
          final name = Text(e.chapter.label,
              maxLines: plain ? 1 : 2,
              overflow: TextOverflow.ellipsis,
              style: text.bodyLarge?.copyWith(
                  color: done ? (plain ? p.muted : p.done) : app.chapters.readable(e) ? null : p.muted, fontWeight: started ? FontWeight.w600 : null));
          return InkWell(
            borderRadius: radius,
            onTap: app.chapters.readable(e) || sel != null ? () => _tap(context, done: done, spot: h?.spot) : null,
            onLongPress: () => _longPress(context, done: done),
            onSecondaryTapUp: (d) => _menu(context, d.globalPosition, done: done),
            child: Ink(
             decoration: BoxDecoration(
                 borderRadius: radius,
                 color: picked || here
                     ? p.s.primaryContainer.withValues(alpha: .45)
                     // The one being read, as rows on the page have no lines to find it by.
                     : plain && started
                         ? p.s.onSurface.withValues(alpha: .07)
                         : null),
             child: ConstrainedBox(constraints: BoxConstraints(minHeight: plain ? _plainHeight(context) : 0), child: Padding(
              padding: plain ? const EdgeInsets.fromLTRB(4, 0, 4, 0) : const EdgeInsets.fromLTRB(0, 6, 4, 6),
              child: Row(children: [
                SizedBox(
                  width: 16,
                  child: done
                      ? null
                      : Center(
                          child: const UnreadDot(),
                        ),
                ),
                if (plain) ...[
                  Expanded(flex: 3, child: name),
                  if (under != null) ...[
                    const SizedBox(width: 16),
                    // In a narrow column it's a few words, which the name makes room for.
                    if (PlainRows.shortOf(context)) under else Expanded(flex: 2, child: Align(alignment: AlignmentDirectional.centerEnd, child: under)),
                  ],
                  const SizedBox(width: 8),
                ] else
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [name, ?under])),
                trailing,
              ]),
             )),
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
        padding: PlainRows.of(context) ? const EdgeInsets.symmetric(horizontal: 16) : const EdgeInsets.fromLTRB(16, 10, 16, 10),
        child: Row(children: [
          Icon(Icons.warning_amber_rounded, size: 18, color: StatusColors.warn(context)),
          const SizedBox(width: 10),
          Expanded(child: Text(_missingLabel(gaps), maxLines: PlainRows.of(context) ? 1 : null, overflow: PlainRows.of(context) ? TextOverflow.ellipsis : null, style: RowText.help(context))),
        ]),
      );
}
