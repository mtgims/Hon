part of 'library_top.dart';

/// The title a wide desktop's library shows beside its list. Cards tell it what's clicked and
/// follow it for their outline, like a [Selection].
class LibraryPick extends ChangeNotifier {
  String? _wanted, _key;
  String? get key => _key;

  /// Blurred by the user's filters, and clicked to be shown.
  final revealed = <String>{};

  Timer? _once;
  String? _last;
  bool _closed = false;

  void show(String key) {
    _wanted = key;
    if (key == _key) return;
    _key = key;
    notifyListeners();
  }

  void reveal(String key) {
    if (revealed.add(key)) notifyListeners();
  }

  /// Shows [key]; true for the second click of a double one.
  bool click(String key) {
    final twice = _last == key && (_once?.isActive ?? false);
    _once?.cancel();
    _last = key;
    _once = twice ? null : Timer(kDoubleTapTimeout, () {});
    show(key);
    return twice;
  }

  /// Which of [rows] is shown: the one picked while it's there, else the one read last, else the
  /// first. Called while building, so the cards hear of a change after the frame.
  LibraryRow? of(List<LibraryRow> rows, List<LibraryRow> reading) {
    final at = (_wanted == null ? null : rows.where((r) => r.title.gallery.key == _wanted).firstOrNull) ?? reading.firstOrNull ?? rows.firstOrNull;
    final now = at?.title.gallery.key;
    if (now != _key) {
      _key = now;
      WidgetsBinding.instance.addPostFrameCallback((_) => _closed ? null : notifyListeners());
    }
    return at;
  }

  @override
  void dispose() {
    _closed = true;
    _once?.cancel();
    super.dispose();
  }
}

/// A desktop library's page with the picked title beside it, both over that title's cover, blurred.
class LibraryBeside extends StatelessWidget {
  const LibraryBeside({super.key, required this.pick, required this.rows, required this.reading, required this.child});
  final LibraryPick pick;
  final List<LibraryRow> rows, reading;
  final Widget child;

  static bool fits(double width) => width >= 960;

  /// The title's own width, of a page [width] wide.
  static double panelOf(double width) => (width * .32).clamp(330.0, 400.0);

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, box) => ListenableBuilder(
          listenable: pick,
          child: child,
          builder: (context, child) {
            final p = Palette(context), row = pick.of(rows, reading), width = panelOf(box.maxWidth);
            return ColoredBox(
              color: p.page,
              child: Stack(children: [
                if (row != null)
                  Positioned(left: 0, right: 0, top: 0, height: math.min(box.maxHeight, 520), child: _PickBackdrop(row, width: box.maxWidth)),
                Row(children: [
                  Expanded(child: child!),
                  if (row != null)
                    Container(
                      width: width,
                      decoration: BoxDecoration(color: p.card.withValues(alpha: .45), border: BorderDirectional(start: BorderSide(color: p.border))),
                      child: SafeArea(
                        left: false, right: false, bottom: false, child: _CoverAccent(key: ValueKey(row.title.key), row, child: _PickedTitle(row, pick: pick))),
                    ),
                ]),
              ]),
            );
          },
        ),
      );
}

class _PickBackdrop extends StatelessWidget {
  const _PickBackdrop(this.row, {required this.width});
  final LibraryRow row;
  final double width;

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), t = row.title;
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: ClipRect(
          child: Stack(fit: StackFit.expand, children: [
            AnimatedSwitcher(
              duration: Motion.of(Motion.slow),
              layoutBuilder: (now, before) => Stack(fit: StackFit.expand, children: [...before, ?now]),
              child: Transform.scale(
                key: ValueKey(t.key),
                scale: 1.25,
                child: ImageFiltered(
                  imageFilter: ImageFilter.blur(sigmaX: 36, sigmaY: 36, tileMode: TileMode.decal),
                  child: GalleryCover(t.gallery, item: t.item, width: width),
                ),
              ),
            ),
            ColoredBox(color: p.page.withValues(alpha: .66)),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [.3, .8, 1],
                    colors: [p.page.withValues(alpha: 0), p.page.withValues(alpha: .82), p.page]),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// The picked title: its cover, a button to read on, and its chapters, or its tags without any.
class _PickedTitle extends StatefulWidget {
  const _PickedTitle(this.row, {required this.pick});
  final LibraryRow row;
  final LibraryPick pick;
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
    final p = Palette(context), text = Theme.of(context).textTheme, s = _series;
    final verdict = app.settings.verdict(g, 'library').action, blurred = verdict == BlAction.blur && !widget.pick.revealed.contains(g.key);
    final by = g.tagsIn('artist').isNotEmpty ? g.tagsIn('artist') : g.tagsIn('author');
    final sum = widget.row.summary, src = app.sources[g.source];
    final facts = [
      if (g.isSeries && (sum?.total ?? 0) > 0) plural(sum!.total, '1 chapter', '{n} chapters') else if (!g.isSeries && g.pages > 0) plural(g.pages, '1 page', '{n} pages'),
      if (sum != null) howFar(g, sum),
    ];
    Widget cover = GalleryCover(g, item: t.item, width: 128);
    if (blurred) cover = blurredCover(cover);
    final name = blurred ? tr('Blurred by your filters') : displayTitle(g);
    Widget button(String label, VoidCallback run) => Expanded(
          child: FilledButton(
            style: FilledButton.styleFrom(
                minimumSize: const Size(0, 36), padding: const EdgeInsets.symmetric(horizontal: 8), backgroundColor: p.s.onSurface.withValues(alpha: .1), foregroundColor: p.s.onSurface),
            onPressed: run,
            child: SlotLabel(label, maxLines: 1),
          ),
        );
    final buttons = [
      if (src != null && (t.item == null || g.isSeries)) button(tr('Download'), () => queueDownloads(context, [g])),
      if (app.shelf.contains(g)) button(tr('Categories'), () => changeCategories(context, [g])),
      button(tr('Details'), _open),
    ];
    final head = Padding(
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 128,
            height: 128 / app.settings.d('grid.aspect'),
            decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(Radii.sm),
                boxShadow: const [BoxShadow(color: Color.fromARGB(110, 0, 0, 0), blurRadius: 22, offset: Offset(0, 8))]),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(Radii.sm),
              child: Stack(fit: StackFit.expand, children: [
                cover,
                Semantics(
                  button: true,
                  label: name,
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      onTap: blurred ? () => widget.pick.reveal(g.key) : _open,
                      onSecondaryTapUp: (d) => showGalleryMenu(context, g, at: d.globalPosition, item: t.item),
                    ),
                  ),
                ),
              ]),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name, maxLines: 4, overflow: TextOverflow.ellipsis, style: text.titleLarge?.copyWith(fontWeight: FontWeight.w700, height: 1.2)),
              if (by.isNotEmpty && !blurred)
                Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(by.join(', '), maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium?.copyWith(color: p.s.primary))),
              const SizedBox(height: 8),
              for (final f in facts)
                if (f.isNotEmpty) Text(f, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium?.copyWith(color: p.muted)),
            ]),
          ),
        ]),
        const SizedBox(height: 18),
        ListenableBuilder(
          listenable: Listenable.merge([app.history, app.library, app.settings]),
          builder: (context, _) => FilledButton.icon(
            style: FilledButton.styleFrom(minimumSize: const Size(0, 42)),
            icon: const Icon(Icons.play_arrow_rounded, size: 22),
            label: Text(_readOn(s), maxLines: 1, overflow: TextOverflow.ellipsis),
            onPressed: canRead(g, t.item) ? () => unawaited(openReader(context, g, item: t.item)) : null,
          ),
        ),
        const SizedBox(height: Gaps.min),
        Row(children: [
          for (final (i, b) in buttons.indexed) ...[if (i > 0) const SizedBox(width: Gaps.min), b],
        ]),
      ]),
    );
    return LayoutBuilder(builder: (context, box) {
      // In a low window it all scrolls as one.
      final low = box.maxHeight < 600;
      final rest = !g.isSeries
          ? SliverPadding(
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
          : s == null
              ? const SliverToBoxAdapter()
              : SliverPadding(padding: const EdgeInsets.fromLTRB(12, 4, 8, 0), sliver: ChapterList(s));
      if (low) {
        return PlainRows(short: true, child: CustomScrollView(primary: false, slivers: [SliverToBoxAdapter(child: head), rest]));
      }
      if (s != null) _scroll ??= ScrollController(initialScrollOffset: _start(context, s, box.maxHeight - 330));
      return Column(children: [
        head,
        Expanded(child: PlainRows(short: true, child: TopFade(child: CustomScrollView(key: ValueKey(s != null), controller: _scroll, primary: false, slivers: [rest])))),
      ]);
    });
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
