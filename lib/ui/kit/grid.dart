part of 'kit.dart';

List<MenuAct> layoutActions() => [
      const MenuAct.divider(),
      for (final e in _layouts.entries)
        MenuAct(e.value.$1, () => app.settings.set('grid.layout', e.key), icon: e.value.$2, checked: app.settings.s('grid.layout') == e.key),
    ];

/// Cover layout for one list; empty follows `grid.layout`.
class GridLayout extends InheritedWidget {
  final String layout;
  const GridLayout({super.key, required this.layout, required super.child});

  static String of(BuildContext c) {
    final l = c.dependOnInheritedWidgetOfExactType<GridLayout>()?.layout ?? '';
    return _layouts.containsKey(l) ? l : app.settings.s('grid.layout');
  }

  /// [of], where only covers fit (a row that scrolls sideways): a detailed list has its titles
  /// under the covers there.
  static String covers(BuildContext c) => switch (of(c)) { 'list' => 'cover', final l => l };

  /// How tall a cover [width] wide is in [layout], with its title.
  static double heightOf(BuildContext c, String layout, double width) =>
      width / app.settings.d('grid.aspect') + (layout == 'cover' ? captionHeight(c) : 0);

  @override
  bool updateShouldNotify(GridLayout old) => old.layout != layout;
}

/// [child] under a fade that ends where this does. Each covers its own share of the pixels that end
/// goes through, so [child] would show past the fade there: it ends a pixel sooner.
class UnderFade extends StatelessWidget {
  const UnderFade({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Padding(padding: EdgeInsets.only(bottom: 1 / MediaQuery.devicePixelRatioOf(context)), child: ClipRect(child: child));
}

/// [cover] with its title over it, on a fade to black.
class TitledCover extends StatelessWidget {
  const TitledCover({super.key, required this.cover, required this.title});
  final Widget cover, title;

  @override
  Widget build(BuildContext context) => Stack(fit: StackFit.expand, children: [
        // What shows in the pixel [UnderFade] leaves.
        Positioned(left: 0, right: 0, bottom: 0, height: 2 / MediaQuery.devicePixelRatioOf(context), child: const ColoredBox(color: Colors.black)),
        UnderFade(child: cover),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            padding: const EdgeInsets.fromLTRB(8, 26, 8, 8),
            decoration: BoxDecoration(
                // Dark enough by the first line of a two-line title, on light covers too.
                gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0, .5, 1],
                    colors: [Colors.transparent, Colors.black.withValues(alpha: .7), Colors.black.withValues(alpha: .9)])),
            child: title,
          ),
        ),
      ]);
}

/// Covers in [columns], every edge on a whole pixel, or borders blur over two. Tiles in a row can
/// differ by a pixel so the row ends where the page does.
class CoverGridDelegate extends SliverGridDelegate {
  const CoverGridDelegate({required this.columns, required this.gap, required this.height, required this.pixelRatio, required this.count});
  CoverGridDelegate.of(BuildContext context, {required this.columns, required this.gap, required this.height, required this.count})
      : pixelRatio = MediaQuery.devicePixelRatioOf(context);
  final int columns;
  final double gap, height, pixelRatio;

  /// Flutter keeps a grid's old scroll extent when only off-screen children are added, so feeds
  /// thought they were always near the end.
  final int count;

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) {
    double snap(double x) => (x * pixelRatio).roundToDouble() / pixelRatio;
    final tall = snap(height), width = math.max(0.0, (constraints.crossAxisExtent - gap * (columns - 1)) / columns);
    return _PixelTiles(
      snap,
      crossAxisCount: columns,
      mainAxisStride: tall + snap(gap),
      crossAxisStride: width + gap,
      childMainAxisExtent: tall,
      childCrossAxisExtent: width,
      reverseCrossAxis: axisDirectionIsReversed(constraints.crossAxisDirection),
    );
  }

  @override
  bool shouldRelayout(CoverGridDelegate old) =>
      old.columns != columns || old.gap != gap || old.height != height || old.pixelRatio != pixelRatio || old.count != count;
}

class _PixelTiles extends SliverGridRegularTileLayout {
  const _PixelTiles(this.snap,
      {required super.crossAxisCount,
      required super.mainAxisStride,
      required super.crossAxisStride,
      required super.childMainAxisExtent,
      required super.childCrossAxisExtent,
      required super.reverseCrossAxis});
  final double Function(double) snap;

  @override
  SliverGridGeometry getGeometryForChildIndex(int index) {
    final g = super.getGeometryForChildIndex(index), start = snap(g.crossAxisOffset);
    return SliverGridGeometry(
        scrollOffset: g.scrollOffset,
        crossAxisOffset: start,
        mainAxisExtent: g.mainAxisExtent,
        crossAxisExtent: snap(g.crossAxisOffset + g.crossAxisExtent) - start);
  }
}

const phoneCover = 130.0;

/// How wide covers are, about: the user's size, or one that suits the screen: three across on a
/// phone, four and more on what's wider.
double coverWidth(BuildContext c) =>
    app.settings.isDefault('grid.width') ? (coversPerRow(c) ? phoneCover : 185) : app.settings.d('grid.width');

/// Whether the size of covers is picked as how many go in a row, as on a phone, where a width in
/// between changes nothing.
bool coversPerRow(BuildContext c) => !isDesktop(c) && !isTablet(c);

/// [coverWidth] as how many covers go in a row of the phone held upright.
class CoversPerRow extends StatelessWidget {
  const CoversPerRow({super.key});

  static const choices = [2, 3, 4];

  @override
  Widget build(BuildContext context) =>
      Watch(on: [for (final k in const ['grid.width', 'grid.gap', 'ui.layout']) app.settings.part(k)], builder: (context, _) => _build(context));

  Widget _build(BuildContext context) {
    final gap = app.settings.d('grid.gap'), room = MediaQuery.sizeOf(context).shortestSide - 2 * gap.clamp(2.0, 32.0) + gap;
    int across(double w) => (room / (w + gap)).round().clamp(choices.first, choices.last);
    return AppSegments(
      segments: [for (final n in choices) (n, '$n')],
      selected: across(coverWidth(context)),
      onChanged: (n) => app.settings.set('grid.width', n == across(phoneCover) ? null : (room / n - gap).clamp(90.0, 420.0)),
    );
  }
}

/// What a slider shows for [o]: its value, or the one Hon picks while the user left it alone.
double sliderValue(BuildContext c, Opt o) => (o.key == 'grid.width' ? coverWidth(c) : app.settings.d(o.key)).clamp(o.min, o.max).toDouble();

/// The room of a title under its cover.
double captionHeight(BuildContext c) => app.settings.i('grid.titleLines') * MediaQuery.textScalerOf(c).scale(12) / 12 * 16.5 + 14;

/// Layout picker and cover size slider. With [onLayout] the picker only sets [layout] for
/// this list.
class GridTools extends StatelessWidget {
  final String layout;
  final void Function(String)? onLayout;
  const GridTools({super.key, this.layout = '', this.onLayout});

  List<MenuAct> _own() => [
        MenuAct(tr('Same as everywhere ({layout})', {'layout': _layouts[app.settings.s('grid.layout')]!.$1.toLowerCase()}), () => onLayout!(''),
            icon: Icons.settings_outlined, checked: layout.isEmpty),
        const MenuAct.divider(),
        for (final e in _layouts.entries) MenuAct(e.value.$1, () => onLayout!(e.key), icon: e.value.$2, checked: layout == e.key),
      ];

  @override
  Widget build(BuildContext context) {
    final s = app.settings;
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) => Row(mainAxisSize: MainAxisSize.min, children: [
        MenuButton(_layouts[_layouts.containsKey(layout) ? layout : s.s('grid.layout')]!.$2, tr('Layout'),
            () => onLayout == null ? layoutActions().sublist(1) : _own()),
        if (isDesktop(context) && !_Narrow.of(context))
          Tooltip(
            message: tr('Cover size (Ctrl + wheel)'),
            child: SizedBox(
                width: 120,
                child: Slider(value: coverWidth(context).clamp(90, 420), min: 90, max: 420, onChanged: (v) => s.set('grid.width', v))),
          ),
      ]),
    );
  }
}

void zoomGrid(BuildContext c, int d) => app.settings.set('grid.width', (coverWidth(c) + d * 20).clamp(90.0, 420.0));


/// Ctrl/Shift multi-selection over an ordered list of keys.
class Selection extends ChangeNotifier {
  final keys = <String>{};
  List<String> order = [];
  String? _anchor;

  /// What's listed now. Called while building, so what's gone from it leaves the selection after
  /// the frame.
  ///
  /// [moved]: what one no longer listed goes by now.
  void list(List<String> now, {String? Function(String gone)? moved}) {
    order = now;
    if (keys.isEmpty) return;
    final here = now.toSet();
    for (final k in moved == null ? const <String>[] : [...keys.difference(here)]) {
      if (moved!(k) case final to? when here.contains(to)) {
        keys
          ..remove(k)
          ..add(to);
        if (_anchor == k) _anchor = to;
      }
    }
    if (here.containsAll(keys)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_closed) return;
      keys.retainWhere(order.toSet().contains);
      notifyListeners();
    });
  }

  bool _closed = false;
  @override
  void dispose() {
    _closed = true;
    super.dispose();
  }

  bool get active => keys.isNotEmpty;

  /// Selects [k], the one highlighted before the first Ctrl or Shift click, along with what that
  /// click is about to.
  void startFrom(String k) {
    if (active || !order.contains(k)) return;
    keys.add(k);
    _anchor = k;
  }

  /// A click on [k] with the mouse, [shown] being the row highlighted: whether it was for the
  /// selection, by the keys held or by there being one already.
  bool click(String k, {String? shown}) {
    final h = HardwareKeyboard.instance, held = h.isShiftPressed || h.isControlPressed || h.isMetaPressed;
    if (!held && !active) return false;
    if (held && shown != null && shown != k) startFrom(shown);
    h.isShiftPressed ? extendTo(k) : toggle(k);
    return true;
  }

  void toggle(String k) {
    keys.remove(k) || keys.add(k);
    _anchor = k;
    notifyListeners();
  }

  void extendTo(String k) {
    final a = order.indexOf(_anchor ?? k), b = order.indexOf(k);
    if (a < 0 || b < 0) return toggle(k);
    keys.addAll(order.sublist(math.min(a, b), math.max(a, b) + 1));
    notifyListeners();
  }

  void all() {
    keys
      ..clear()
      ..addAll(order);
    notifyListeners();
  }

  void clear() {
    if (keys.isEmpty) return;
    keys.clear();
    _anchor = null;
    notifyListeners();
  }
}

/// Shows [bar] while anything is selected; handles Ctrl+A and Escape.
class SelectionScope extends StatefulWidget {
  final Selection selection;
  final List<Widget> Function(BuildContext) actions;
  final Widget child;
  const SelectionScope({super.key, required this.selection, required this.actions, required this.child});
  @override
  State<SelectionScope> createState() => _SelectionScopeState();
}

class _SelectionScopeState extends State<SelectionScope> {
  bool _on = false;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_key);
    nav.escapes.add(_escape);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_key);
    nav.escapes.remove(_escape);
    super.dispose();
  }

  bool _key(KeyEvent e) {
    if (e is! KeyDownEvent || !_here || typingInField || !rootIsCurrent) return false;
    if (app.settings.keysFor('app.selectAll').contains(chordOf(e))) {
      widget.selection.all();
      return true;
    }
    return false;
  }

  /// On the page shown.
  bool get _here => mounted && _on && (ModalRoute.of(context)?.isCurrent ?? true);

  bool _escape() {
    if (!_here || !widget.selection.active) return false;
    widget.selection.clear();
    return true;
  }

  @override
  Widget build(BuildContext context) {
    _on = TickerMode.valuesOf(context).enabled;
    final sel = widget.selection;
    return ListenableBuilder(
      listenable: sel,
      builder: (context, child) => isDesktop(context) ? _desktop(context, child!) : _touch(context, child!),
      child: widget.child,
    );
  }

  String get _count => tr('{n} selected', {'n': widget.selection.keys.length});

  Widget _touch(BuildContext context, Widget child) {
    final p = Palette(context), sel = widget.selection, fg = p.s.onPrimaryContainer;
    return PopScope(
      // Back leaves selection mode first.
      canPop: !sel.active,
      onPopInvokedWithResult: (didPop, _) => didPop ? null : sel.clear(),
      // Laid out bottom up so the bar is painted after the page: lists that draw past their
      // top (the library's, so its tabs stay put in a swipe) went over it.
      child: Column(verticalDirection: VerticalDirection.up, children: [
        Expanded(child: child),
        if (sel.active)
          Material(
            color: p.s.primaryContainer,
            child: IconTheme.merge(
              data: IconThemeData(color: fg),
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: Row(children: [
                  IconButton(tooltip: tr('Clear'), icon: const Icon(Icons.close, size: 23), onPressed: sel.clear),
                  Text(_count, style: TextStyle(fontWeight: FontWeight.w600, color: fg)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: SingleChildScrollView(scrollDirection: Axis.horizontal, reverse: true, child: Row(children: widget.actions(context))),
                  ),
                  IconButton(tooltip: tr('Select all'), icon: const Icon(Icons.select_all), onPressed: sel.all),
                ]),
              ),
            ),
          ),
      ]),
    );
  }

  static const _barHeight = 48.0, _barGap = 16.0;

  /// Over the foot of the page, so nothing under the mouse moves as a selection starts; the list
  /// gets room to scroll its last row clear of it.
  Widget _desktop(BuildContext context, Widget child) {
    final p = Palette(context), sel = widget.selection, under = context.dependOnInheritedWidgetOfExactType<BarRoom>();
    final room = under?.height ?? 0;
    Widget line() => Container(width: 1, height: 20, margin: const EdgeInsets.symmetric(horizontal: 8), color: p.border);
    return Stack(children: [
      Positioned.fill(
        child: BarRoom(height: room + (sel.active ? _barHeight + _barGap : 0), inset: under?.inset ?? 0, child: child),
      ),
      if (sel.active)
        Positioned(
          left: _barGap,
          right: _barGap,
          bottom: room + _barGap,
          height: _barHeight,
          child: Center(
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(Radii.md),
                boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: .3), blurRadius: 18, offset: const Offset(0, 4))],
              ),
              child: Material(
                color: p.s.surfaceContainerHigh,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md), side: BorderSide(color: p.border)),
                child: TextButtonTheme(
                  data: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: p.s.onSurface).merge(Theme.of(context).textButtonTheme.style)),
                  child: Padding(
                    padding: const EdgeInsets.only(left: 16, right: 6),
                    child: LayoutBuilder(builder: (context, box) {
                      final all = TextButton(onPressed: sel.all, child: Text(tr('Select all'))), narrow = box.maxWidth < 420;
                      return Row(mainAxisSize: MainAxisSize.min, children: [
                        Text(narrow ? '${sel.keys.length}' : _count, semanticsLabel: _count, style: const TextStyle(fontWeight: FontWeight.w600)),
                        line(),
                        Flexible(
                          child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal, child: Row(mainAxisSize: MainAxisSize.min, children: [...widget.actions(context), if (narrow) all])),
                        ),
                        if (!narrow) ...[line(), all],
                        IconButton(tooltip: tr('Clear (Esc)'), icon: const Icon(Icons.close, size: 18), onPressed: sel.clear),
                      ]);
                    }),
                  ),
                ),
              ),
            ),
          ),
        ),
    ]);
  }
}
