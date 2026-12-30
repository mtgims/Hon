import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/l10n.dart';
import '../core/library.dart' show LibraryItem;
import '../core/models.dart';
import '../core/shelf.dart' show LibraryTitle;
import 'beside.dart';
import 'gallery_card.dart';
import 'kit/kit.dart';
import 'picked_series.dart';
import 'tokens.dart';
import 'widgets.dart';

/// "Today", "Yesterday", the weekday this past week, else the date.
String dayLabel(BuildContext context, DateTime d) {
  final today = DateUtils.dateOnly(DateTime.now()), days = today.difference(d).inDays;
  final l = MaterialLocalizations.of(context);
  if (days == 0) return tr('Today');
  if (days == 1) return tr('Yesterday');
  if (days > 1 && days < 7) return l.formatFullDate(d).split(',').first;
  return d.year == today.year ? l.formatMediumDate(d) : l.formatFullDate(d).split(', ').skip(1).join(', ');
}

/// [items], newest first, with the day each is of ahead of its first.
List<Object> byDay<T extends Object>(Iterable<T> items, DateTime Function(T) at) {
  final out = <Object>[];
  DateTime? day;
  for (final x in items) {
    final d = DateUtils.dateOnly(at(x));
    if (d != day) out.add(day = d);
    out.add(x);
  }
  return out;
}

/// A list's first line, how things stand, with [more] after it.
class StatusLine extends StatelessWidget {
  const StatusLine(this.text, {super.key, this.more, this.style});
  final String? text;
  final Widget? more;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: Gaps.min, children: [
        if (text case final t?) Text(t, style: style?.copyWith(color: Palette(context).muted)),
        ?more,
      ]);
}

class DayHeading extends StatelessWidget {
  const DayHeading(this.day, {super.key, this.top = 16});
  final DateTime day;
  final double top;
  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.fromLTRB(8, top, 8, 6),
        child: Text(dayLabel(context, day),
            style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700, color: Palette(context).muted)),
      );
}

/// What a [DayTable] lists: something that happened to a title.
class DayRow {
  const DayRow({required this.key, required this.gallery, required this.at, required this.cells, required this.onOpen, required this.onMenu, required this.main, required this.buttons, this.chapter});

  /// Its own, as a title can have several.
  final String key;
  final Gallery gallery;
  final DateTime at;

  /// One for each column, given the title's cover and name.
  final List<Widget?> Function(BuildContext context, Widget cover, String name) cells;

  /// A double click, or Enter.
  final VoidCallback onOpen;
  final void Function(BuildContext context, Offset? at) onMenu;

  /// In the panel beside the list, whose chapters start at [chapter].
  final Widget Function(BuildContext context) main;
  final List<(String, VoidCallback?)> Function(BuildContext context) buttons;
  final Chapter? chapter;

  LibraryItem? get item => app.library.byKey[gallery.key];
}

/// Updates or History on a desktop window with room for it: a table of [rows] by day, and the
/// title of the one picked beside it. [page] is given the table, or null where there's no room.
class DayBeside extends StatelessWidget {
  const DayBeside({super.key, required this.where, required this.pick, required this.selection, required this.rows, required this.columns, required this.actions, this.status, this.statusMore, this.more, required this.page});

  /// Which filter setting applies, as for [Settings.verdict].
  final String where;
  final Pick pick;
  final Selection selection;
  final List<DayRow> rows;
  final List<ListColumn> columns;

  /// For the rows selected.
  final List<Widget> Function(BuildContext context, List<DayRow> picked) actions;
  final String? status;

  /// Beside [status].
  final Widget? statusMore;

  /// After the last row, which reads more of them.
  final Widget? more;
  final Widget Function(BuildContext context, Widget? table) page;

  @override
  Widget build(BuildContext context) => WidthBuilder(
        builder: (context, width) => Watch(
          on: [for (final k in const ['days.panel', 'ui.layout', 'grid.']) app.settings.part(k)],
          builder: (context, _) {
            if (!isDesktop(context)) return Builder(builder: (context) => page(context, null));
            final on = rows.isNotEmpty && Beside.fits(width) && app.settings.b('days.panel');
            return Beside(
              on: on,
              follow: pick,
              shown: _shown,
              child: Builder(builder: (context) => page(context, on ? _table(context, width - Beside.panelOf(width) - 48) : null)),
            );
          },
        ),
      );

  Picked? _shown(BuildContext context) {
    final r = pick.of(rows, (r) => r.key);
    if (r == null) return null;
    final g = r.gallery, item = r.item;
    return Picked(
      key: g.key,
      cover: (width) => GalleryCover(g, item: item, width: width),
      panel: CoverAccent(
        g,
        key: ValueKey(g.key),
        item: item,
        child: PickedSeries(
          g,
          key: ValueKey(r.key),
          item: item,
          where: where,
          pick: pick,
          chapter: r.chapter,
          main: r.main,
          buttons: r.buttons,
          summary: () => switch (app.shelf[g.seriesKey]) {
            null when item == null => null,
            final entry => app.summaries.of(LibraryTitle(g.seriesKey, entry: entry, item: item)),
          },
        ),
      ),
    );
  }

  Widget _table(BuildContext context, double width) {
    final table = ListColumns(columns, width), height = ListColumns.height(context);
    selection.order = [for (final r in rows) r.key];
    final all = byDay(rows, (r) => r.at);
    Widget row(BuildContext context, DayRow r) => SizedBox(
          key: ValueKey(r.key),
          height: height,
          child: GalleryCard(
            r.gallery,
            where: where,
            item: r.item,
            selection: selection,
            pick: pick,
            pickAs: (r.key, r),
            onOpen: r.onOpen,
            onMenu: (at) => r.onMenu(context, at),
            row: (context, cover, name) => table.row(r.cells(context, cover, name)),
          ),
        );

    return SelectionScope(
      selection: selection,
      actions: (context) => actions(context, [for (final r in rows) if (selection.keys.contains(r.key)) r]),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (status != null || statusMore != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(32, 10, 32, 2),
            child: StatusLine(status, more: statusMore, style: Theme.of(context).textTheme.bodyMedium),
          ),
        table.head(context),
        Expanded(
          child: Builder(builder: (context) => ListView.builder(
            padding: withBarRoom(context, const EdgeInsets.fromLTRB(24, 0, 24, 16)),
            itemCount: all.length + (more == null ? 0 : 1),
            itemBuilder: (context, i) => switch (i < all.length ? all[i] : null) {
              final DateTime d => DayHeading(d, top: i == 0 ? 6 : 16),
              final DayRow r => row(context, r),
              _ => more,
            },
          )),
        ),
      ]),
    );
  }
}
