import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/chapter_filter.dart';
import '../core/library.dart';
import '../core/models.dart';
import '../core/reading_on.dart';
import '../core/telemetry.dart';
import '../core/l10n.dart';
import 'chapter_filter_sheet.dart';
import 'chapter_browse.dart';
import 'chapter_row.dart';
import 'kit/kit.dart';
import 'detail_screen.dart';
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

/// For the selection bar.
List<Widget> chapterActions(BuildContext context, Gallery series, Selection sel) {
  final picked = [for (final e in app.chapters.of(series)) if (sel.keys.contains(e.gallery.key)) e];
  final src = app.sources[series.source];
  final saved = [for (final e in picked) if (e.item case final it? when !it.linked) it];
  final missing = [
    for (final e in picked)
      if (e.item == null && src != null && app.chapters.notQueued(e)) e.gallery,
  ];
  return [
    BarAction(Icons.done_all, tr('Mark as read'), () => markChapters(context, series, picked, read: true, sel: sel)),
    BarAction(Icons.remove_done, tr('Mark as unread'), () => markChapters(context, series, picked, read: false, sel: sel)),
    if (missing.isNotEmpty)
      BarAction(Icons.download, tr('Download'), () {
        missing.forEach(app.downloads.add);
        downloadedToLibrary(context, missing, plural(missing.length, '1 chapter queued', '{n} chapters queued'));
        sel.clear();
      }),
    if (saved.isNotEmpty) BarAction(Icons.delete_outline, tr('Delete from disk'), () => deleteChapters(context, saved, sel: sel)),
  ];
}

void markChapters(BuildContext context, Gallery series, List<ChapterEntry> list, {required bool read, Selection? sel}) {
  if (read && !app.settings.b('priv.history')) {
    return toast(context, tr('History is off in Settings › Privacy, so Hon keeps nothing as read'));
  }
  read ? app.history.markRead([for (final e in list) e.gallery]) : app.chapters.markUnread(series, list);
  sel?.clear();
}

Future<void> deleteChapters(BuildContext context, List<LibraryItem> items, {Selection? sel}) async {
  final n = items.length;
  if (!await confirm(context, plural(n, 'Delete 1 chapter from disk?', 'Delete {n} chapters from disk?'), tr('Reading positions stay.'),
      ok: tr('Delete'), danger: true)) {
    return;
  }
  sel?.clear();
  if (context.mounted) deleteNow(context, items);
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
  await app.openSeries(s.seriesKey);
  final src = app.sources[s.source];
  if (s.chapters.isEmpty && app.chapters.savedSeries(s.key) == null && src != null) {
    s = await app.series.get(src, s);
  }
  final at = app.chapters.progress(s).at;
  if (at == null) throw ReaderProblem(tr('No chapter to read'));
  return chapterReader(s, at.entry, at: at.spot);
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
          final newest = app.settings.s('detail.chapterOrder') == 'newest', scale = app.settings.b('chapters.browse') ? chapterScale(list, newestFirst: newest) : null;
          final plain = PlainRows.of(context) && list.isNotEmpty ? _plainHeight(context) : null;
          final look = ChapterLook(context, height: plain);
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
                          child: Text(missingLabel(gaps),
                              style: RowText.help(context), maxLines: 2, overflow: TextOverflow.ellipsis)),
                    ]),
                  ),
                ]);
              }
              if (i == rows + 1) return const SizedBox(height: 24);
              final first = i == 1, last = i == rows;
              final entry = list.isEmpty ? null : switch (rowAt(i - 1)) { final int k => list[k], _ => null };
              return BrowsedRow(
                passing: entry == null || first || last ? null : () => PassingChapter(series, entry, look: look, now: now),
                whole: (context) => SectionRow(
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
                      : entry != null
                      ? ChapterRow(series, entry, sel, list, look: look, now: now, onRead: onRead)
                      : _GapRow(rowAt(i - 1) as List<(int, int)>),
                ),
              );
          }
          final body = SliverMainAxisGroup(slivers: [
            SliverToBoxAdapter(child: item(context, 0)),
            BrowseRows(
              scale: sel?.active ?? false ? null : scale,
              newestFirst: newest,
              stopped: switch (_stoppedAt(series, list)) { final i? => newest ? list.length - 1 - i : i, null => null },
              rowHeight: plain,
              rowOf: (k) => _rowOf(k, between),
              chapterAt: (row) => row - between.where((g) => _rowOf(g.$1, between) + 1 < row).length,
              count: rows,
              builder: (context, i) => item(context, i + 1),
            ),
            SliverToBoxAdapter(child: item(context, rows + 1)),
          ]);
          // Also while selecting, or the rows would move.
          return SliverPadding(padding: EdgeInsetsDirectional.only(end: scale == null ? 0 : ChapterBrowse.gutterOf(context)), sliver: body);
  }
}

double _plainLeast(BuildContext context) => isDesktop(context) ? 40 : 48;

/// How tall a chapter's row is in [PlainRows].
double _plainHeight(BuildContext context) => math.max(_plainLeast(context), measureText(context, 'Ag', Theme.of(context).textTheme.bodyLarge).height + 12);

/// How far down a [ChapterList] in [PlainRows] [e]'s row is.
double chapterOffset(BuildContext context, Gallery series, ChapterEntry e) {
  final list = _inOrder(series), at = list.indexWhere((x) => x.gallery.key == e.gallery.key);
  final gaps = app.settings.b('chapters.gaps') ? app.chapters.gaps(series) : const <(int, int)>[];
  return _plainLeast(context) + _rowOf(at, _gapsBetween(list, gaps)) * _plainHeight(context);
}

/// The row of [list]'s chapter [k], with a row for each of the gaps [between] them.
int _rowOf(int k, List<(int, List<(int, int)>)> between) => k + between.where((g) => g.$1 < k).length;

int? _stoppedAt(Gallery series, List<ChapterEntry> list) {
  final (:at, :started) = app.chapters.progress(series);
  if (at == null || !started) return null;
  final i = list.indexWhere((e) => e.gallery.key == at.entry.gallery.key);
  return i < 0 ? null : i;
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
          Expanded(child: Text(missingLabel(gaps), maxLines: PlainRows.of(context) ? 1 : null, overflow: PlainRows.of(context) ? TextOverflow.ellipsis : null, style: RowText.help(context))),
        ]),
      );
}
