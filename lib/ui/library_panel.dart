part of 'library_top.dart';

/// The picked title of the library, for [Beside].
Picked? pickedInLibrary(Pick pick, List<LibraryRow> rows, List<LibraryRow> reading) {
  final row = pick.of(rows, (r) => r.title.gallery.key, first: reading.firstOrNull);
  if (row == null) return null;
  final t = row.title;
  return Picked(
    key: t.key,
    cover: (width) => GalleryCover(t.gallery, item: t.item, width: width),
    panel: _CoverAccent(key: ValueKey(t.key), row, child: _PickedTitle(row, pick: pick)),
  );
}

/// The picked title: its cover, a button to read on, and its chapters, or its tags without any.
class _PickedTitle extends StatefulWidget {
  const _PickedTitle(this.row, {required this.pick});
  final LibraryRow row;
  final Pick pick;
  @override
  State<_PickedTitle> createState() => _PickedTitleState();
}

class _PickedTitleState extends State<_PickedTitle> {
  /// With its chapters, once they're here from hon.db.
  Gallery? _series;
  Object? _from;
  ScrollController? _scroll;

  LibraryTitle get t => widget.row.title;
  Gallery get g => t.gallery;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(_PickedTitle old) {
    super.didUpdateWidget(old);
    unawaited(_load());
  }

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final from = (t.item, app.shelf.chaptersVersion(t.key));
    if (!g.isSeries || from == _from) return;
    _from = from;
    var s = t.item?.gallery ?? g;
    try {
      s = await app.shelf.withStoredChapters(s);
      await app.history.loadSeries(t.key);
    } on StateError {
      // hon.db can't be read, which the save banner says.
    }
    if (mounted && _from == from) setState(() => _series = s);
  }

  void _open() => openDetail(context, g, item: t.item);

  @override
  Widget build(BuildContext context) {
    final s = _series;
    final verdict = app.settings.verdict(g, 'library').action, blurred = verdict == BlAction.blur && !widget.pick.revealed.contains(g.key);
    final by = g.tagsIn('artist').isNotEmpty ? g.tagsIn('artist') : g.tagsIn('author');
    final sum = widget.row.summary, src = app.sources[g.source];
    final head = PickedHead(
      cover: GalleryCover(g, item: t.item, width: PickedHead.coverWidth),
      name: displayTitle(g),
      blurred: blurred,
      by: by,
      facts: [
        if (g.isSeries && (sum?.total ?? 0) > 0) plural(sum!.total, '1 chapter', '{n} chapters') else if (!g.isSeries && g.pages > 0) plural(g.pages, '1 page', '{n} pages'),
        if (sum != null) howFar(g, sum),
      ],
      onCover: blurred ? () => widget.pick.reveal(g.key) : _open,
      onMenu: (at) => showGalleryMenu(context, g, at: at, item: t.item),
      main: ListenableBuilder(
        listenable: Listenable.merge([app.history, app.library, app.settings]),
        builder: (context, _) => PickedHead.button(Icons.play_arrow_rounded, _readOn(s), canRead(g, t.item) ? () => unawaited(openReader(context, g, item: t.item)) : null),
      ),
      buttons: [
        if (src != null && (t.item == null || g.isSeries)) (tr('Download'), () => queueDownloads(context, [g])),
        if (app.shelf.contains(g)) (tr('Categories'), () => changeCategories(context, [g])),
        (tr('Details'), _open),
      ],
    );
    return PickedBody(
      head: head,
      list: ValueKey(s != null),
      controller: s == null ? null : (height) => _scroll ??= ScrollController(initialScrollOffset: _start(context, s, height)),
      rest: [
        if (!g.isSeries)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
            sliver: SliverToBoxAdapter(
              child: blurred
                  ? null
                  : Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
                      for (final x in g.tags)
                        if (x.ns != 'language') TagChip(x, g.source),
                    ]),
            ),
          )
        else if (s != null)
          SliverPadding(padding: const EdgeInsets.fromLTRB(12, 4, 8, 0), sliver: ChapterList(s)),
      ],
    );
  }

  String _readOn(Gallery? s) {
    if (g.isSeries) return s == null ? tr(app.history.lastReadIn(t.key) == null ? 'Read' : 'Continue') : readLabel(s);
    final at = app.history.of(t.item?.gallery ?? g)?.page ?? 0;
    return at == 0 ? tr('Read') : tr('Continue, page {page}', {'page': at + 1});
  }

  /// Down to the chapter it goes on in, a third of the way into the list's [height].
  double _start(BuildContext context, Gallery s, double height) => switch (app.chapters.progress(s)) {
        (at: (:final entry, spot: _), started: true) => math.max(0, chapterOffset(context, s, entry) - height / 3),
        _ => 0,
      };
}

/// The columns of a desktop library as a list, as many as [width] has room for.
class LibraryColumns {
  LibraryColumns(this.width);
  final double width;

  bool get artist => width >= 640;
  bool get progress => width >= 520;
  bool get read => width >= 700;

  static const thumb = 28.0, _artist = 130.0, _progress = 72.0, _left = 100.0, _read = 108.0, _gap = 16.0;

  static double height(BuildContext context) => math.max(44, measureText(context, 'Ag', Theme.of(context).textTheme.bodyMedium).height + 16);

  Widget _cells({required Widget? thumb, required Widget title, required Widget artist, required Widget progress, required Widget left, required Widget read}) => Row(children: [
        const SizedBox(width: 8),
        SizedBox(width: LibraryColumns.thumb, child: thumb),
        const SizedBox(width: _gap),
        Expanded(child: title),
        if (this.artist) ...[const SizedBox(width: _gap), SizedBox(width: _artist, child: artist)],
        if (this.progress) ...[const SizedBox(width: _gap), SizedBox(width: _progress, child: progress)],
        const SizedBox(width: _gap),
        SizedBox(width: _left, child: left),
        if (this.read) ...[const SizedBox(width: _gap), SizedBox(width: _read, child: read)],
        const SizedBox(width: 8),
      ]);

  /// Their names; a click sorts by one.
  Widget head(BuildContext context, {required String sort, required void Function(String) onSort}) {
    final p = Palette(context), style = Theme.of(context).textTheme.labelLarge;
    Widget name(String label, [String? by]) {
      final on = by != null && sort == by;
      final row = Row(children: [
        Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: style?.copyWith(color: on ? p.s.onSurface : p.muted))),
        if (on) Icon(const {'title', 'artist'}.contains(by) ? Icons.arrow_drop_up : Icons.arrow_drop_down, size: 18),
      ]);
      if (by == null) return row;
      return Semantics(
        button: true,
        selected: on,
        child: InkWell(borderRadius: BorderRadius.circular(Radii.sm), onTap: () => onSort(by), child: SizedBox(height: 32, child: row)),
      );
    }

    return Material(
      type: MaterialType.transparency,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 6, 24, 0),
        child: _cells(
          thumb: null,
          title: name(tr('Title'), 'title'),
          artist: name(tr('Artist'), 'artist'),
          progress: name(tr('Progress')),
          left: name(tr('Unread'), 'unread'),
          read: name(tr('Last read'), 'read'),
        ),
      ),
    );
  }

  Widget row(BuildContext context, LibraryRow r, Widget cover, String name) {
    final p = Palette(context), g = r.title.gallery, sum = r.summary, at = app.history.lastReadIn(r.title.key);
    final style = Theme.of(context).textTheme.bodyMedium, muted = style?.copyWith(color: p.muted);
    Widget cell(String s, TextStyle? style) => Text(s, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
    final by = g.tagsIn('artist').isNotEmpty ? g.tagsIn('artist') : g.tagsIn('author');
    return _cells(
      thumb: Center(
        child: SizedBox(
          width: thumb,
          height: math.min(thumb / app.settings.d('grid.aspect'), height(context) - 4),
          child: ClipRRect(borderRadius: BorderRadius.circular(Radii.xs), child: cover),
        ),
      ),
      title: cell(name, style),
      artist: cell(by.join(', '), muted),
      progress: ClipRRect(borderRadius: BorderRadius.circular(Radii.xs), child: ProgressBar(value: sum?.part ?? 0, height: 4)),
      left: cell(sum == null ? '' : howFar(g, sum), muted),
      read: cell(at == null ? '' : timeAgo(at), muted),
    );
  }
}
