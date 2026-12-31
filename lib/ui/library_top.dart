import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/blacklist.dart';
import '../core/l10n.dart';
import '../core/shelf.dart';
import 'beside.dart';
import 'chapters.dart';
import 'cover_behind.dart';
import 'gallery_card.dart';
import 'kit/kit.dart';
import 'picked_series.dart';
import 'tokens.dart';
import 'widgets.dart';

part 'library_panel.dart';

/// Sideways swipe progress between categories, in list widths; the names follow it.
class CategorySwipe extends ValueNotifier<double> {
  CategorySwipe() : super(0);
  double width = 1;

  /// The category sliding in when it isn't the one beside: its name was tapped.
  int? far;
}

/// The library's categories as its page's title: the shown one stands out, a tap goes to another.
class CategoryLine extends StatefulWidget {
  const CategoryLine({super.key, required this.tabs, required this.current, required this.swipe, required this.label, required this.onPick, required this.onMenu, required this.onAdd});
  final List<ShelfCategory> tabs;
  final ShelfCategory current;
  final CategorySwipe swipe;
  final String Function(ShelfCategory) label;
  final void Function(ShelfCategory) onPick;
  final void Function(BuildContext anchor, ShelfCategory c, Offset? at) onMenu;
  final VoidCallback onAdd;
  @override
  State<CategoryLine> createState() => _CategoryLineState();
}

class _CategoryLineState extends State<CategoryLine> {
  final _keys = <String, GlobalKey>{};
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _reveal(jump: true);
  }

  @override
  void didUpdateWidget(CategoryLine old) {
    super.didUpdateWidget(old);
    if (old.current.id != widget.current.id) _reveal();
  }

  void _reveal({bool jump = false}) => WidgetsBinding.instance.addPostFrameCallback((_) {
        final c = mounted ? _keys[widget.current.id]?.currentContext : null;
        if (c != null) Scrollable.ensureVisible(c, alignment: .5, duration: jump ? Duration.zero : Motion.of(Motion.medium), curve: Curves.easeOut);
      });

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), desk = isDesktop(context);
    final style = (desk ? Theme.of(context).textTheme.titleLarge : Theme.of(context).textTheme.headlineSmall)
        ?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -.3);
    final at = widget.tabs.indexOf(widget.current);
    final line = SingleChildScrollView(
      controller: _scroll,
      scrollDirection: Axis.horizontal,
      child: Row(children: [
        for (final (i, t) in widget.tabs.indexed)
          Builder(
            key: _keys[t.id] ??= GlobalKey(),
            builder: (c) => Semantics(
              button: true,
              selected: i == at,
              child: InkWell(
                borderRadius: BorderRadius.circular(Radii.sm),
                onTap: () => widget.onPick(t),
                onLongPress: () {
                  haptic();
                  widget.onMenu(c, t, null);
                },
                onSecondaryTapUp: (d) => widget.onMenu(c, t, d.globalPosition),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Pane.headingInset),
                    child: Align(
                      widthFactor: 1,
                      child: ValueListenableBuilder<double>(
                        valueListenable: widget.swipe,
                        builder: (_, o, _) {
                          final near = i == at ? 1 - o.abs() : i == (widget.swipe.far ?? at + o.sign.toInt()) ? o.abs() : 0.0;
                          return Text(widget.label(t), maxLines: 1, style: style?.copyWith(color: Color.lerp(p.s.outline, p.s.onSurface, near)));
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        IconButton(tooltip: tr('New category'), icon: const Icon(Icons.add), color: p.muted, onPressed: widget.onAdd),
      ]),
    );
    // Names go on past the edge they fade at.
    return ListenableBuilder(
      listenable: _scroll,
      child: line,
      builder: (context, child) => ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (r) {
          final edge = math.min(.5, 24 / math.max(1, r.width)), more = _scroll.hasClients && _scroll.offset > 1;
          return LinearGradient(
              begin: AlignmentDirectional.centerStart,
              end: AlignmentDirectional.centerEnd,
              stops: [0, edge, 1 - edge, 1],
              colors: [more ? Colors.transparent : Colors.black, Colors.black, Colors.black, Colors.transparent]).createShader(r, textDirection: Directionality.of(context));
        },
        child: child,
      ),
    );
  }
}

/// How big the covers of the books being read are drawn.
typedef _Look = ({double width, double height, double gap, bool wide});

/// Where the list stands with the large covers whole, and with only their slim line left.
typedef _Ends = ({double whole, double line});

/// The books being read over a category's [grid]: large covers to swipe through, and the one in
/// the middle's name with a button to read on. Scrolled up, that cover shrinks with the page into
/// a slim line that stays; a desktop has only that line. They slide away under the bar while [hidden], and back. [room] is the
/// size of the page's list, [scroll] its position.
class LibraryTop extends StatefulWidget {
  const LibraryTop({super.key, required this.category, required this.books, required this.room, required this.grid, this.scroll, this.behind, this.hidden = false});
  final String category;
  final List<LibraryRow> books;
  final Size room;
  final Widget Function(List<Widget> top, Widget? end, ScrollPhysics? physics) grid;
  final ScrollController? scroll;
  final CoversBehind? behind;
  final bool hidden;
  @override
  State<LibraryTop> createState() => _LibraryTopState();
}

class _LibraryTopState extends State<LibraryTop> with SingleTickerProviderStateMixin {
  PageController? _pages;
  final _at = ValueNotifier(0);
  double _share = 0;
  bool _round = false;

  /// Blurred by the user's filters, and tapped to be shown.
  final _revealed = <String>{};

  /// Still the last ones while they slide away.
  late List<LibraryRow> _books = widget.books;

  bool get _wanted => widget.books.isNotEmpty && !widget.hidden && app.settings.s('lib.reading') != 'off';
  late final _slide = AnimationController(vsync: this, value: _wanted ? 1 : 0)
    ..addListener(_keepPlace)
    ..addStatusListener(_gone);
  late final _shown = CurvedAnimation(parent: _slide, curve: Curves.easeInOutCubic);
  double _was = 1;
  final _header = GlobalKey();

  // Turning a round of pages either way never ends in practice.
  static const _rounds = 1000;
  int get _count => _books.length;

  LibraryRow _book(int page) => _books[page % _count];

  @override
  void initState() {
    super.initState();
    _was = _shown.value;
    _at.addListener(_tell);
  }

  @override
  void didUpdateWidget(LibraryTop old) {
    super.didUpdateWidget(old);
    final to = _wanted ? 1.0 : 0.0, moved = old.category != widget.category;
    if (moved || !Motion.on) {
      _was = to;
      _slide.value = to;
    } else if (_slide.isAnimating ? (_slide.status == AnimationStatus.forward) != (to == 1) : _slide.value != to) {
      _slide.duration = Motion.of(Motion.slow);
      to == 1 ? _slide.forward() : _slide.reverse();
    }
    if (identical(old.books, widget.books) || widget.books.isEmpty) return;
    final last = _books;
    _books = widget.books;
    if (moved || last.isEmpty) return _drop(0);
    final before = [for (final b in last) b.title.key], now = [for (final b in _books) b.title.key];
    if (before.length == now.length && before.indexed.every((e) => now[e.$1] == e.$2)) return;
    // One just read comes first and is shown; else the one in the middle stays there.
    final same = before.first == now.first ? now.indexOf(before[_at.value % before.length]) : 0;
    _drop(math.max(0, same));
  }

  /// Away, they're not built: they come back on the same book.
  void _gone(AnimationStatus s) {
    if (s == AnimationStatus.dismissed && _pages != null) setState(() => _drop(_at.value % _count));
  }

  /// The covers scrolled past give or take their room without moving what's on screen.
  void _keepPlace() {
    final was = _was, now = _was = _shown.value, scroll = widget.scroll;
    final sliver = _header.currentContext?.findRenderObject();
    if (sliver is RenderSliver) _above = sliver.constraints.precedingScrollExtent;
    if (was == now || scroll == null || !scroll.hasClients) return;
    final before = _above, past = scroll.position.pixels - before;
    if (past <= 0) return;
    scroll.position.correctPixels(before + (past <= _full * was ? past * now / was : past - _full * (was - now)));
  }

  /// What's above them in the list, and all their room.
  double _above = 0, _full = 0;

  /// How much shorter the slim line is than all their room.
  double _shrinks = 0;

  /// The last touch of the page was a finger's, not a mouse wheel's: that one stops where it's left.
  bool _byFinger = false;

  late final _physics = _WholeOrLine(() => _byFinger && app.settings.b('lib.settle') ? _ends() : null);

  /// Null without the large covers, and while they slide away or back.
  _Ends? _ends() {
    if (_shrinks <= 0 || _shown.value != 1) return null;
    final sliver = _header.currentContext?.findRenderObject();
    if (sliver is! RenderSliver) return null;
    final above = sliver.constraints.precedingScrollExtent;
    return (whole: above, line: above + _shrinks);
  }

  /// Starts the pages again with book [at] in the middle.
  void _drop(int at) {
    final old = _pages;
    _pages = null;
    if (old != null) WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    _start = at;
  }

  int _start = 0;

  PageController _controller(double slot) {
    final round = _count > 2, share = (slot / widget.room.width).clamp(.05, 1.0);
    if (_pages != null && (share != _share || round != _round)) _drop(_at.value % _count);
    if (_pages case final c?) return c;
    _share = share;
    _round = round;
    final first = _start + (round ? _rounds * _count : 0);
    _at.value = first;
    return _pages = PageController(initialPage: first, viewportFraction: share);
  }

  /// Of the list the covers are in: the page's controller has two while one takes the other's place.
  ScrollPosition? _list;
  double? get _pixels => switch (_list) { final at? when mounted && at.hasPixels => at.pixels, _ => null };

  /// What of the large covers is left, 1 with them whole.
  double get left {
    final px = _pixels;
    if (_shrinks <= 0 || px == null) return 0;
    return (1 - (px - _above) / _shrinks).clamp(0.0, 1.0) * _shown.value;
  }

  /// How far up the page has taken what's behind the covers.
  double get _up {
    final px = _pixels;
    if (px == null) return 0;
    return px.clamp(0.0, _above + _shrinks) + _full * (1 - _shown.value);
  }

  double _coversEnd = 0;

  /// After the frame, as the page may be building.
  void _tell() {
    final behind = widget.behind;
    if (behind == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final sliver = _header.currentContext?.findRenderObject();
      if (sliver is RenderSliver) _above = sliver.constraints.precedingScrollExtent;
      final on = _count > 0 && _coversEnd > 0 && app.settings.b('lib.behind');
      behind._set(this, on ? _book(_at.value) : null, widget.room.height, _above + _coversEnd);
    });
  }

  @override
  void dispose() {
    if (widget.behind case final b?) WidgetsBinding.instance.addPostFrameCallback((_) => b._set(this, null, 0, 0));
    _shown.dispose();
    _slide.dispose();
    _pages?.dispose();
    _at.dispose();
    super.dispose();
  }

  void _go(int page) => Motion.page(_pages!, page, d: Motion.slow);

  _Look? _look(BuildContext context) {
    if (app.settings.s('lib.reading') != 'covers' || isDesktop(context)) return null;
    final room = widget.room, wide = isTablet(context);
    final aspect = app.settings.d('grid.aspect');
    // Room for its name under it and the start of the grid.
    final height = math.min(room.width * (wide ? .6 : .74) / aspect, (room.height - BarRoom.of(context)) * .7);
    if (height < 280) return null;
    return (width: height * aspect, height: height, gap: wide ? 26.0 : 14.0, wide: wide);
  }

  // Always one sliver, so the grid under it isn't made again when the covers come or go.
  @override
  Widget build(BuildContext context) {
    if (_count == 0) _coversEnd = 0;
    _tell();
    return Listener(
        onPointerDown: (_) => _byFinger = true,
        onPointerSignal: (_) => _byFinger = false,
        child: widget.grid([_count == 0 ? const SliverToBoxAdapter() : _top(context)], _ShrinkRoom(_ends), _physics),
      );
  }

  Widget _top(BuildContext context) {
    final look = _look(context);
    // One is a slim line without the covers.
    final pages = look == null ? null : _controller(look.width * .95 + look.gap);
    if (pages == null) _at.value = 0;
    final width = widget.room.width, wide = look?.wide ?? false, edge = isDesktop(context) ? 24.0 : 16.0, side = wide ? 32.0 : 24.0;
    final text = Theme.of(context).textTheme, big = _bigStyle(context, wide: wide);
    final ratio = (text.titleSmall?.fontSize ?? 14) / (big?.fontSize ?? 24);
    final spot = text.bodyMedium, spotRatio = (text.bodySmall?.fontSize ?? 12) / (spot?.fontSize ?? 14);
    final titleHeight = measureText(context, 'Ag', big).height, spotHeight = measureText(context, 'Ag', spot).height;
    final slim = math.max(62.0, titleHeight * ratio + 2 + spotHeight * spotRatio + 16);
    final names = math.max(slim, math.max(48.0, titleHeight + 2 + spotHeight) + 40);
    final button = wide ? measureText(context, tr('Continue'), text.labelLarge).width + 80 : 60.0;
    // Room for the words under the cover and in the line: they're cut once, where they fit in both.
    final cover = look?.height ?? 0, beside = width - 2 * edge - _Shape.thumb.width - 12 - 8 - button;
    final under = look == null ? double.infinity : width - 2 * side - (wide ? 28 : 12) - button;
    final shape = _Shape(
      width: width,
      cover: cover,
      names: names,
      slim: slim,
      edge: edge,
      side: side,
      wide: wide,
      ratio: ratio,
      spotRatio: spotRatio,
      titleHeight: titleHeight,
      spotHeight: spotHeight,
      title: math.max(0, math.min(under, beside / ratio)),
      spot: math.max(0, math.min(under, beside / spotRatio)),
      pixels: MediaQuery.devicePixelRatioOf(context),
    );
    _full = shape.full;
    _shrinks = shape.full - shape.slim;
    _coversEnd = look == null ? 0 : _Shape.above + cover;

    Widget now(Widget Function(BuildContext context, LibraryRow row) build) => ValueListenableBuilder<int>(
        valueListenable: _at, builder: (_, i, _) => CoverAccent(_book(i).title.gallery, item: _book(i).title.item, child: Builder(builder: (c) => build(c, _book(i)))));
    // Swiped halfway, the words fade out and the next one's in.
    Widget words(Widget Function(BuildContext context, LibraryRow row) build) => IgnorePointer(
          child: pages == null
              ? now(build)
              : AnimatedBuilder(
                  animation: pages,
                  builder: (_, child) => Opacity(opacity: (1 - 2 * _away(pages, _at.value).abs()).clamp(0.0, 1.0), child: child),
                  child: now(build)),
        );
    final titled = _Drawn(), placed = _Drawn();
    // Made here, not per scrolled frame: scrolling only moves and scales them.
    final parts = [
      for (final w in [
        ExcludeSemantics(
          child: now((c, r) {
            final p = Palette(c);
            return Material(
              color: p.s.surfaceContainerLow,
              shape: Border(bottom: BorderSide(color: p.border)),
              child: InkWell(canRequestFocus: false, onTap: () => openDetail(context, r.title.gallery, item: r.title.item)),
            );
          }),
        ),
        look == null ? const SizedBox() : app.settings.b('lib.behind') ? const SizedBox() : now((_, _) => const _Glow()),
        look == null
            ? const SizedBox()
            : _Covers(
                key: ObjectKey(pages), pages: pages!, count: _count, round: _round, look: look, book: _book, revealed: _revealed, onPage: (i) => _at.value = i, go: _go, onReveal: _reveal),
        IgnorePointer(
          child: ExcludeSemantics(
            child: now((_, r) {
              final cover = GalleryCover(r.title.gallery, key: ValueKey(r.title.key), item: r.title.item, width: _Shape.thumb.width);
              return ClipRRect(borderRadius: BorderRadius.circular(Radii.xs), child: _hidden(r) ? blurredCover(cover) : cover);
            }),
          ),
        ),
        _Line(titled, child: words((_, r) => Text(_hidden(r) ? tr('Blurred by your filters') : displayTitle(r.title.gallery), maxLines: 1, overflow: TextOverflow.ellipsis, style: big))),
        _Line(placed, child: words((c, r) => _Spot(r, style: spot?.copyWith(color: Palette(c).muted)))),
        now((c, r) {
          void read() => unawaited(openReader(context, r.title.gallery, item: r.title.item));
          return wide
              ? FilledButton.icon(icon: const Icon(Icons.play_arrow_rounded), label: Text(tr('Continue')), onPressed: read)
              : IconButton.filled(
                  tooltip: tr('Continue'), style: IconButton.styleFrom(fixedSize: const Size(60, 48)), icon: const Icon(Icons.play_arrow_rounded, size: 28), onPressed: read);
        }),
      ])
        w is _Line ? w : RepaintBoundary(child: w),
    ];
    return AnimatedBuilder(
      animation: _shown,
      builder: (context, _) {
        _list = Scrollable.maybeOf(context)?.position;
        return _shown.value == 0
            ? const SliverToBoxAdapter()
            : SliverPersistentHeader(key: _header, pinned: true, delegate: _TopDelegate(shape, _shown.value, parts, titled, placed));
      },
    );
  }

  bool _hidden(LibraryRow r) => !_revealed.contains(r.title.key) && app.settings.verdict(r.title.gallery, 'library').action == BlAction.blur;

  void _reveal(LibraryRow r) => setState(() => _revealed.add(r.title.key));
}

/// On phones no larger than leaves room for as much of a long title as the line has.
TextStyle? _bigStyle(BuildContext context, {required bool wide}) => Theme.of(context)
    .textTheme
    .headlineSmall
    ?.copyWith(fontSize: wide ? null : TextSizes.bigCoverTitle, fontWeight: FontWeight.w800, letterSpacing: -.3, height: 1.15);

class _Covers extends StatelessWidget {
  const _Covers(
      {super.key, required this.pages, required this.count, required this.round, required this.look, required this.book, required this.revealed, required this.onPage, required this.go, required this.onReveal});
  final PageController pages;
  final int count;
  final bool round;
  final _Look look;
  final LibraryRow Function(int page) book;
  final Set<String> revealed;
  final void Function(int page) onPage, go;
  final void Function(LibraryRow) onReveal;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: SizedBox(
          height: look.height,
          // The page's bars follow its own list only.
          child: NotificationListener<ScrollNotification>(
            onNotification: (_) => true,
            child: PageView.builder(
              controller: pages,
              clipBehavior: Clip.none,
              physics: count == 1 ? const NeverScrollableScrollPhysics() : null,
              itemCount: round ? null : count,
              onPageChanged: onPage,
              itemBuilder: (context, i) => _BigCover(book(i), page: i, pages: pages, look: look, revealed: revealed, go: go, onReveal: onReveal),
            ),
          ),
        ),
      );
}

/// How far [page] is from the middle, in pages.
double _away(PageController pages, int page) => (pages.hasClients && pages.position.haveDimensions ? pages.page! : pages.initialPage) - page.toDouble();

class _BigCover extends StatelessWidget {
  const _BigCover(this.row, {required this.page, required this.pages, required this.look, required this.revealed, required this.go, required this.onReveal});
  final LibraryRow row;
  final int page;
  final PageController pages;
  final _Look look;
  final Set<String> revealed;
  final void Function(int) go;
  final void Function(LibraryRow) onReveal;

  @override
  Widget build(BuildContext context) {
    final t = row.title, g = t.gallery, s = app.settings;
    final action = revealed.contains(t.key) ? null : s.verdict(g, 'library').action;
    final blurred = action == BlAction.blur;
    Widget cover = GalleryCover(g, item: t.item, width: look.width, large: !blurred);
    if (blurred) cover = blurredCover(cover);
    if (action == BlAction.dim) cover = Opacity(opacity: s.d('bl.dim'), child: cover);
    void menu([Offset? at]) => showGalleryMenu(context, g, at: at, item: t.item, extra: [
          MenuAct(tr('Not reading now'), () {
            app.readingNow.leave(t.key);
            toast(context, tr('Back when you read it again'), undo: () => app.readingNow.putBack(t.key));
          }, icon: Icons.bookmark_remove_outlined),
        ]);
    final radius = BorderRadius.circular(Radii.md);
    final card = RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(borderRadius: radius, boxShadow: const [BoxShadow(color: Color.fromARGB(120, 0, 0, 0), blurRadius: 28, offset: Offset(0, 10))]),
        child: ClipRRect(borderRadius: radius, child: cover),
      ),
    );
    return OverflowBox(
      minWidth: look.width,
      maxWidth: look.width,
      child: AnimatedBuilder(
        animation: pages,
        child: card,
        builder: (context, card) {
          final from = _away(pages, page), away = from.abs().clamp(0.0, 1.0), middle = away < .5;
          return _Aside(
            from: from,
            scale: 1 - .1 * away,
            // The covers beside it are reached by turning the pages.
            child: ExcludeSemantics(excluding: !middle, child: Stack(fit: StackFit.expand, children: [
              card!,
              if (away > 0) IgnorePointer(child: DecoratedBox(decoration: BoxDecoration(color: Colors.black.withValues(alpha: .5 * away), borderRadius: radius))),
              Semantics(
                button: true,
                label: blurred ? tr('Blurred by your filters') : displayTitle(g),
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    borderRadius: radius,
                    onTap: () => !middle
                        ? go(page)
                        : blurred
                            ? onReveal(row)
                            : openDetail(context, g, item: t.item),
                    onLongPress: isDesktop(context)
                        ? null
                        : () {
                            haptic();
                            menu();
                          },
                    onSecondaryTapUp: (d) => menu(d.globalPosition),
                  ),
                ),
              ),
            ])),
          );
        },
      ),
    );
  }
}

/// What [LibraryTop] tells the page it's on, which draws the middle cover behind its bar too.
class CoversBehind extends ChangeNotifier {
  LibraryRow? _row;

  /// The list's height, and how far down it the covers go.
  double _room = 0, _bottom = 0;
  _LibraryTopState? _from;
  bool _gone = false;

  /// How far the list scrolls before the covers are gone.
  double get until => _row == null ? 0 : _from!._ends()?.line ?? 0;

  @override
  void dispose() {
    _gone = true;
    super.dispose();
  }

  void _set(_LibraryTopState from, LibraryRow? row, double room, double bottom) {
    if (_gone || row == null && _from != from) return;
    if (row?.title == _row?.title && room == _room && bottom == _bottom && _from == from) return;
    _from = from;
    _row = row;
    if (row != null) {
      _room = room;
      _bottom = bottom;
    }
    notifyListeners();
  }
}

/// The middle cover, blurred, behind the covers and the bar over them. It goes up with them.
class CoverBehind extends StatefulWidget {
  const CoverBehind(this.covers, {super.key, required this.scroll});
  final CoversBehind covers;
  final ScrollController scroll;
  @override
  State<CoverBehind> createState() => _CoverBehindState();
}

class _CoverBehindState extends State<CoverBehind> {
  /// Still the last one while it fades.
  LibraryRow? _row;

  /// Small, as the blur hides what more would add: it's drawn larger as a picture.
  static const _width = 120.0;

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: ExcludeSemantics(
          child: LayoutBuilder(
            builder: (context, box) => ListenableBuilder(
              listenable: widget.covers,
              builder: (context, _) {
                final c = widget.covers, row = _row = c._row ?? _row;
                if (row == null) return const SizedBox();
                final page = Theme.of(context).scaffoldBackgroundColor, t = row.title;
                final height = box.maxHeight - c._room + c._bottom;
                final top = c._from!, moves = Listenable.merge([widget.scroll, top._slide]);
                return CustomPaint(
                  foregroundPainter: _Veil(top, moves, page),
                  child: Flow(
                    delegate: _GoesUp(top, moves, height),
                    children: [
                      AnimatedOpacity(
                        opacity: c._row == null ? 0 : 1,
                        duration: Motion.of(Motion.slow),
                        child: CoverLayers(
                          of: t.key,
                          child: FittedBox(
                            fit: BoxFit.fill,
                            child: SizedBox(
                              width: _width,
                              height: _width * height / box.maxWidth,
                              child: KeptPicture(
                                child: ClipRect(
                                  child: Stack(fit: StackFit.expand, children: [
                                    // Short of the end, where the page's colour doesn't cover the last row whole.
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 1),
                                      child: ClipRect(
                                        child: Transform.scale(
                                          scale: 1.25,
                                          child: ImageFiltered(
                                            imageFilter: ImageFilter.blur(sigmaX: 7, sigmaY: 7, tileMode: TileMode.decal),
                                            child: GalleryCover(t.gallery, item: t.item, width: _width),
                                          ),
                                        ),
                                      ),
                                    ),
                                    DecoratedBox(
                                      decoration: BoxDecoration(
                                        gradient: LinearGradient(
                                            begin: Alignment.topCenter,
                                            end: Alignment.bottomCenter,
                                            stops: const [0, .6, 1],
                                            colors: [page.withValues(alpha: .6), page.withValues(alpha: .6), page]),
                                      ),
                                    ),
                                  ]),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      );
}

/// Up with the page, at its own size.
class _GoesUp extends FlowDelegate {
  _GoesUp(this.top, Listenable moves, this.height) : super(repaint: moves);
  final _LibraryTopState top;
  final double height;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) => BoxConstraints.tightFor(width: constraints.maxWidth, height: height);

  @override
  void paintChildren(FlowPaintingContext context) {
    if (top.left > 0) context.paintChild(0, transform: Matrix4.translationValues(0, -top._up, 0));
  }

  @override
  bool shouldRelayout(_GoesUp old) => old.height != height;

  @override
  bool shouldRepaint(_GoesUp old) => old.top != top;
}

/// The page's colour coming over it as the covers shrink: a see-through layer as large as the
/// picture would be slow to draw.
class _Veil extends CustomPainter {
  _Veil(this.top, Listenable moves, this.page) : super(repaint: moves);
  final _LibraryTopState top;
  final Color page;

  @override
  void paint(Canvas canvas, Size size) {
    final left = top.left;
    if (left > 0 && left < 1) canvas.drawRect(Offset.zero & size, Paint()..color = page.withValues(alpha: Curves.easeInOutSine.transform(1 - left)));
  }

  @override
  bool shouldRepaint(_Veil old) => old.top != top || old.page != page;
}

/// The middle cover's colour behind the covers.
class _Glow extends StatelessWidget {
  const _Glow();
  @override
  Widget build(BuildContext context) {
    final p = Palette(context);
    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: p.s.primary),
      duration: Motion.of(Motion.slow),
      builder: (_, c, _) => DecoratedBox(
        decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, stops: const [0, .55, 1], colors: [
          c!.withValues(alpha: 0),
          c.withValues(alpha: .26),
          c.withValues(alpha: 0),
        ])),
      ),
    );
  }
}

/// The covers beside the middle one leave by the sides as it shrinks.
class _Aside extends StatelessWidget {
  const _Aside({required this.from, required this.scale, required this.child});
  final double from, scale;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final a = context.dependOnInheritedWidgetOfExactType<_Leaving>()!;
    return Transform.translate(offset: Offset(-from * a.by, 0), child: Transform.scale(scale: scale, child: child));
  }
}

class _Leaving extends InheritedWidget {
  const _Leaving({required this.by, required super.child});
  final double by;
  @override
  bool updateShouldNotify(_Leaving old) => old.by != by;
}

/// How a line of words is drawn, set just before it's painted: [scale] of its size, placed on a whole
/// pixel [rest] short of where it goes.
class _Drawn {
  Offset rest = Offset.zero;
  double scale = 1;
  bool changing = false;
}

/// A line of words that changes size. Letters are drawn at whole pixels of height, so one scaled a
/// little at a time stays as tall while it gets narrower, then drops: while its size changes it's
/// scaled as a picture instead, always one taken on whole pixels, or its letters come out a row
/// taller or shorter from one frame to the next.
class _Line extends SingleChildRenderObjectWidget {
  const _Line(this.drawn, {required super.child});
  final _Drawn drawn;
  @override
  _RenderLine createRenderObject(BuildContext context) => _RenderLine(drawn);
  @override
  void updateRenderObject(BuildContext context, _RenderLine r) => r.drawn = drawn;
}

class _RenderLine extends RenderProxyBox {
  _RenderLine(this._drawn);
  _Drawn _drawn;
  set drawn(_Drawn v) {
    if (v == _drawn) return;
    _drawn = v;
    markNeedsPaint();
  }

  Matrix4 get _scale => Matrix4.translationValues(_drawn.rest.dx, _drawn.rest.dy, 0)..scaleByDouble(_drawn.scale, _drawn.scale, 1, 1);

  @override
  bool get alwaysNeedsCompositing => child != null;
  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) => transform.multiply(_scale);

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_drawn.changing) {
      layer = context.pushTransform(needsCompositing, offset, _scale, super.paint, oldLayer: layer is TransformLayer ? layer as TransformLayer : null);
      return;
    }
    final about = Matrix4.translationValues(offset.dx, offset.dy, 0)
      ..multiply(_scale)
      ..translateByDouble(-offset.dx, -offset.dy, 0, 1);
    final picture = layer is ImageFilterLayer ? layer! as ImageFilterLayer : ImageFilterLayer();
    picture.imageFilter = ImageFilter.matrix(about.storage, filterQuality: FilterQuality.medium);
    layer = picture;
    context.pushLayer(picture, super.paint, offset);
  }
}

/// What a list too short for the large covers to shrink all the way still needs to scroll, or it
/// would end with them halfway. Nothing on one that doesn't scroll.
class _ShrinkRoom extends LeafRenderObjectWidget {
  const _ShrinkRoom(this.ends);
  final _Ends? Function() ends;
  @override
  RenderObject createRenderObject(BuildContext context) => _RenderShrinkRoom(ends);
  // The covers' size may be another one with the list as long as before.
  @override
  void updateRenderObject(BuildContext context, _RenderShrinkRoom r) => r
    ..ends = ends
    ..markNeedsLayout();
}

class _RenderShrinkRoom extends RenderSliver {
  _RenderShrinkRoom(this.ends);
  _Ends? Function() ends;

  @override
  void performLayout() {
    final line = ends()?.line, over = constraints.precedingScrollExtent - constraints.viewportMainAxisExtent;
    final room = line == null || over <= precisionErrorTolerance ? 0.0 : math.max(0.0, line - over), painted = calculatePaintOffset(constraints, from: 0, to: room);
    geometry = SliverGeometry(scrollExtent: room, paintExtent: painted, maxPaintExtent: room);
  }
}

/// A scroll that would stop between the two [ends] goes to the nearer one instead.
class _WholeOrLine extends ScrollPhysics {
  const _WholeOrLine(this.ends, {super.parent});
  final _Ends? Function() ends;

  @override
  _WholeOrLine applyTo(ScrollPhysics? ancestor) => _WholeOrLine(ends, parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(ScrollMetrics position, double velocity) {
    final own = super.createBallisticSimulation(position, velocity), at = ends();
    if (at == null || position.outOfRange) return own;
    // Longer than any fling lasts.
    final stop = own?.x(60) ?? position.pixels, near = toleranceFor(position);
    if (stop <= at.whole + near.distance || stop >= at.line - near.distance) return own;
    final to = math.min(stop < (at.whole + at.line) / 2 ? at.whole : at.line, position.maxScrollExtent);
    return Motion.on ? ScrollSpringSimulation(spring, position.pixels, to, velocity, tolerance: near) : _AtOnce(to);
  }
}

class _AtOnce extends Simulation {
  _AtOnce(this.to);
  final double to;
  @override
  double x(double time) => to;
  @override
  double dx(double time) => 0;
  @override
  bool isDone(double time) => true;
}

/// The sizes everything at the top is laid out from, once.
class _Shape {
  const _Shape(
      {required this.width, required this.cover, required this.names, required this.slim, required this.edge, required this.side, required this.wide,
      required this.ratio, required this.spotRatio, required this.titleHeight, required this.spotHeight, required this.title, required this.spot, required this.pixels});

  /// [cover] is the large cover's height, 0 for the slim line only; [names] the room of the words
  /// under it and [slim] the line's. [title] and [spot] are how wide the two lines of words can be at
  /// their full size, [ratio] and [spotRatio] how small they get in the line.
  final double width, cover, names, slim, edge, side, ratio, spotRatio, titleHeight, spotHeight, title, spot, pixels;
  final bool wide;

  static const thumb = Size(32, 46);
  static const above = 6.0;

  /// How wide a cover [tall] tall is.
  static double wideAt(double tall) => thumb.width * tall / thumb.height;

  double get full => cover == 0 ? slim : above + cover + names;

  BoxConstraints of(int part) => switch (part) {
        0 => BoxConstraints.tightFor(width: width, height: slim),
        1 || 2 => BoxConstraints.tightFor(width: width, height: cover == 0 ? 0 : above + cover),
        3 => BoxConstraints.tight(thumb),
        4 => BoxConstraints(maxWidth: title),
        5 => BoxConstraints(maxWidth: spot),
        _ => BoxConstraints(maxWidth: width),
      };
}

class _TopDelegate extends SliverPersistentHeaderDelegate {
  const _TopDelegate(this.shape, this.shown, this.parts, this.titled, this.placed);
  final _Drawn titled, placed;
  final _Shape shape;
  final double shown;
  final List<Widget> parts;

  @override
  double get maxExtent => shape.full * shown;
  @override
  double get minExtent => shape.slim * shown;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final room = maxExtent - minExtent, m = _Morph(shape, room <= 0 ? 1 : (shrinkOffset / room).clamp(0.0, 1.0), shown, titled, placed);
    return _Leaving(by: m.aside, child: Flow.unwrapped(delegate: m, children: parts));
  }

  @override
  bool shouldRebuild(_TopDelegate old) => old.shape != shape || old.shown != shown || old.parts != parts;
}

/// Where each part is [t] of the way from the large covers to the slim line. The cover, its words
/// and the button set off together. The words ride up with the page, shrinking, and go right no
/// further than their place in the line. The cover shrinks at one speed, then slows down evenly to
/// its size there, narrow enough by the time the words come up beside it.
class _Morph extends FlowDelegate {
  _Morph(this.shape, this.t, this.shown, this.titled, this.placed);
  final _Drawn titled, placed;
  final _Shape shape;
  final double t, shown;

  late final double _height = _mix(shape.full, shape.slim, t);
  late final double _margin = (shape.slim - _Shape.thumb.height) / 2;

  /// How much of the scroll is left when the words are about to come up beside the cover.
  late final double _level = _Shape.thumb.height - 2 + _margin;
  late final double _words = shape.cover == 0 ? 1 : math.sin(math.pi / 2 * _part(shape.full - _height, 0, shape.full - shape.slim - _level + 14));
  late final double _tall = _Shape.thumb.height + _more();
  late final double _scale = shape.cover == 0 ? 1 : _tall / shape.cover;

  /// How much taller than in the line the cover is.
  double _more() {
    final way = shape.full - shape.slim, more = shape.cover - _Shape.thumb.height, left = _height - shape.slim;
    if (shape.cover == 0 || way <= 0) return 0;
    // Hardly wider than in the line once the words are level with it.
    final slowing = math.max(11 / (_level * _level), more / (way * way));
    final speed = 2 * slowing * (way - math.sqrt(math.max(0, way * way - more / slowing))), from = speed / (2 * slowing);
    return left > from ? speed * (left - from / 2) : slowing * left * left;
  }

  /// How far the covers beside it have moved off, before they're scaled down with it.
  double get aside => shape.cover == 0 ? 0 : _part(t, 0, .5) * shape.width * 1.1 / _scale;

  static double _mix(double a, double b, double t) => a + (b - a) * t;
  static double _part(double t, double from, double to) => ((t - from) / (to - from)).clamp(0.0, 1.0);

  @override
  Size getSize(BoxConstraints constraints) => constraints.biggest;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) => shape.of(i);

  @override
  void paintChildren(FlowPaintingContext context) {
    final s = shape, lift = -_height * (1 - shown), left = _height - s.slim;
    void put(int i, double x, double y, {double scale = 1, double tall = 1, double opacity = 1}) {
      if (opacity <= 0) return;
      context.paintChild(i, transform: Matrix4.translationValues(x, y + lift, 0)..scaleByDouble(scale, scale * tall, 1, 1), opacity: opacity);
    }

    // As tall as the room left, so the whole of it opens the title.
    put(0, 0, 0, tall: _height / s.slim, opacity: s.cover == 0 ? 1 : 1 - _part(left, 0, 40));

    final thumb = _Shape.thumb, wide = _Shape.wideAt(_tall);
    final x = _mix(s.width / 2, s.edge + wide / 2, _words);
    final y = _mix(_margin, _Shape.above, Curves.easeInOutSine.transform(_part(left, 0, 160)));
    // Drawn at its own size near the end, or a large picture this small shimmers.
    final crisp = 1 - _part(_tall / thumb.height, 1.08, 1.4);
    if (s.cover > 0) {
      // Made lower, not faded: a see-through layer this large is slow to draw.
      if (t < 1) put(1, 0, 0, tall: 1 - t);
      if (crisp < 1) put(2, x - s.width / 2 * _scale, y - _Shape.above * _scale, scale: _scale);
    }
    put(3, x - wide / 2, y, scale: _tall / thumb.height, opacity: crisp);

    final button = context.getChildSize(6)!, width = math.max(context.getChildSize(4)!.width, context.getChildSize(5)!.width);
    final start = s.wide ? (s.width - width - 28 - button.width) / 2 : s.side;
    final size = _mix(1, s.ratio, _words), spotSize = _mix(1, s.spotRatio, _words);
    final middle = _height - _mix(s.names / 2, s.slim / 2, Curves.easeInOutSine.transform(t));
    titled
      ..scale = size
      ..changing = _words > 0 && _words < 1;
    placed
      ..scale = spotSize
      ..changing = titled.changing;
    // On whole pixels when drawn as letters, both by the same amount, or the two lines take turns moving.
    double whole(double v) => titled.changing ? v : (v * s.pixels).round() / s.pixels;
    void write(int i, _Drawn line, double x, double y) {
      final at = Offset((x * s.pixels + .001).floor() / s.pixels, (y * s.pixels + .001).floor() / s.pixels);
      line.rest = titled.changing ? Offset(x, y) - at : Offset.zero;
      put(i, at.dx, at.dy);
    }

    final lx = whole(_mix(start, s.edge + thumb.width + 12, _words)), ly = whole(middle - (s.titleHeight * size + 2 + s.spotHeight * spotSize) / 2);
    write(4, titled, lx, ly);
    write(5, placed, lx, ly + whole(s.titleHeight * size + 2));
    put(6, _mix(s.wide ? start + width + 28 : s.width - s.side - button.width, s.width - s.edge - button.width, _words), middle - button.height / 2);
  }

  @override
  bool shouldRelayout(_Morph old) => old.shape != shape;

  @override
  bool shouldRepaint(_Morph old) => old.shape != shape || old.t != t || old.shown != shown;
}

/// "Chapter 212, page 12 of 19", where [row]'s book goes on.
class _Spot extends StatelessWidget {
  const _Spot(this.row, {this.style});
  final LibraryRow row;
  final TextStyle? style;

  String _text() {
    final at = app.readingNow.goesOn(row.title);
    if (at == null) return '';
    return spotLabel(at.chapter, at.page, at.pages);
  }

  @override
  Widget build(BuildContext context) => Watch(
        on: [app.readingNow.part(row.title.key), app.history.part(row.title.key), app.settings],
        builder: (_, _) => Text(_text(), maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
      );
}
