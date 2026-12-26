part of 'library_top.dart';

/// The picked title of the library, for [Beside].
Picked? pickedInLibrary(Pick pick, List<LibraryRow> rows, List<LibraryRow> reading) {
  final row = pick.of(rows, (r) => r.title.gallery.key, first: reading.firstOrNull);
  if (row == null) return null;
  final t = row.title;
  return Picked(
    key: t.key,
    cover: (width) => GalleryCover(t.gallery, item: t.item, width: width),
    panel: CoverAccent(key: ValueKey(t.key), t.gallery, item: t.item, child: PickedSeries(t.gallery, item: t.item, where: 'library', pick: pick, summary: () => row.summary)),
  );
}

/// A desktop library as a list, with as many columns as [width] has room for.
class LibraryColumns {
  LibraryColumns(this.width) : _columns = ListColumns(_all, width);
  final double width;
  final ListColumns _columns;

  static List<ListColumn> get _all => [
        const ListColumn('', width: ListColumns.thumb),
        ListColumn(tr('Title'), sort: 'title', up: true),
        ListColumn(tr('Artist'), width: 130, from: 640, sort: 'artist', up: true),
        ListColumn(tr('Progress'), width: 72, from: 520),
        ListColumn(tr('Unread'), width: 100, sort: 'unread'),
        ListColumn(tr('Last read'), width: 108, from: 700, sort: 'read'),
      ];

  Widget head(BuildContext context, {required String sort, required void Function(String) onSort}) => _columns.head(context, sort: sort, onSort: onSort);

  Widget row(BuildContext context, LibraryRow r, Widget cover, String name) {
    final p = Palette(context), g = r.title.gallery, sum = r.summary, at = app.history.lastReadIn(r.title.key);
    final style = Theme.of(context).textTheme.bodyMedium, muted = style?.copyWith(color: p.muted);
    final by = g.tagsIn('artist').isNotEmpty ? g.tagsIn('artist') : g.tagsIn('author');
    return _columns.row([
      ListColumns.cover(cover, height: math.min(ListColumns.thumb / app.settings.d('grid.aspect'), ListColumns.height(context) - 4)),
      ListColumns.cell(name, style),
      ListColumns.cell(by.join(', '), muted),
      ClipRRect(borderRadius: BorderRadius.circular(Radii.xs), child: ProgressBar(value: sum?.part ?? 0, height: 4)),
      ListColumns.cell(sum == null ? '' : howFar(g, sum), muted),
      ListColumns.cell(at == null ? '' : timeAgo(at), muted),
    ]);
  }
}
