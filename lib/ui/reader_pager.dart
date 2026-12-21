part of 'reader_screen.dart';

/// Pages that turn: left to right, right to left or down, a spread at a time, with a gap
/// between chapters.
mixin _PagerView on _ReaderBase {
  PageController? pager;

  /// The zoom view of the page on screen, for the zoom keys.
  final pageZoom = ZoomTarget();

  int? _turnTo;
  double _slideFrom = 0, _slideBy = 0;

  /// Page turns slide by jumps, frame by frame: the page view's own slide ignores taps until it
  /// ends, so quick taps on the edge were lost, and a finger touching it stopped it halfway. A tap
  /// meanwhile carries the slide on to the next page.
  late final _slide = AnimationController(vsync: this, duration: Motion.medium)..addListener(_slid);

  void disposePager() {
    pager?.dispose();
    _slide.dispose();
  }

  void forgetPager() {
    pager?.dispose();
    pager = null;
  }

  /// To the slot being read.
  void pagerToReading() {
    final p = pager;
    if (p != null && p.hasClients && (p.page ?? -1).round() != reading.at) p.jumpToPage(reading.at);
  }

  /// [slots] came in front: the same page stays on screen.
  void pagerPrepended(int slots) {
    final p = pager;
    if (p != null && p.hasClients) p.jumpToPage((p.page ?? 0).round() + slots);
  }

  void pagerStep(int d) {
    // A tap while the last turn still slides counts from where it was going.
    final i = (_slide.isAnimating && _turnTo != null ? _turnTo! : reading.at) + d;
    if (i < 0 || i >= reading.slots.length) {
      if (d > 0) {
        auto?.cancel();
        auto = null;
        _setMenu(true);
      }
      return;
    }
    _slideTo(i);
  }

  void _slideTo(int i) {
    final p = pager;
    if (p == null || !p.hasClients) return;
    _turnTo = i;
    if (!Motion.on) {
      _slide.stop();
      return p.jumpToPage(i);
    }
    final at = p.position.pixels;
    _slideFrom = at;
    _slideBy = i * p.position.viewportDimension - at;
    _slide.forward(from: 0);
  }

  void _slid() {
    final p = pager;
    if (p == null || !p.hasClients) return _slide.stop();
    p.position.jumpTo(_slideFrom + _slideBy * Curves.easeOut.transform(_slide.value));
  }

  /// A page and its strips, one under the other, as one picture.
  Widget _stacked(ReadChapter c, List<int> g, {bool full = false}) {
    final ratios = [for (final i in g) c.session.heights[i] ?? .1];
    return AspectRatio(
      aspectRatio: 1 / ratios.fold(0.0, (a, b) => a + b),
      child: Column(children: [
        for (final (k, i) in g.indexed) Expanded(flex: math.max(1, (ratios[k] * 10000).round()), child: _img(c, i, BoxFit.fill, full: full)),
      ]),
    );
  }

  Widget _spread(ReadChapter c, List<int> s, {bool active = false}) {
    final fit = app.settings.s('reader.fit'), full = active && zoomed;
    final groups = c.session.groupsOf(s, joinStrips: app.settings.b('reader.joinStrips'));
    final order = mode == 'rtl' ? groups.reversed.toList() : groups;
    Size? content;
    final Widget page;
    if (fit != 'contain' && groups.length == 1) {
      final g = groups.single;
      final size = content = c.session.fitSize(g, fit, Size(viewW, viewH));
      // One gesture system: the zoom view itself moves along a tall or wide page.
      page = SizedBox(
        width: math.max(size.width, viewW),
        height: math.max(size.height, viewH),
        child: Center(child: SizedBox.fromSize(size: size, child: g.length > 1 ? _stacked(c, g, full: full) : _img(c, g[0], BoxFit.contain, full: full))),
      );
    } else {
      page = Row(children: [
        for (final g in order)
          Expanded(
            child: Align(
              alignment: order.length == 1
                  ? Alignment.center
                  : g == order.first ? Alignment.centerRight : Alignment.centerLeft,
              child: g.length == 1 ? SizedBox.expand(child: _img(c, g[0], BoxFit.contain, full: full)) : _stacked(c, g, full: full),
            ),
          ),
      ]);
    }
    return PageZoom(
      active: active ? pageZoom : null,
      level: app.settings.d('reader.doubleTapZoom'),
      wheel: ctrl || app.settings.s('reader.wheel') == 'zoom',
      onZoom: (z) => zoomed == z ? null : setState(() => zoomed = z),
      onTap: _tap,
      // Mouse clicks act at once. Double-click only zooms where a click toggles the bars, so fast
      // page turns never zoom.
      fast: isDesktop(context) || app.settings.b('reader.fastTaps') ? (g) => _actionAt(_onScreen(g)) == 'menu' : null,
      wait: !isDesktop(context),
      content: content == null ? null : Size(math.max(content.width, viewW), math.max(content.height, viewH)),
      child: page,
    );
  }

  bool get _overflows =>
      reading.gap == null &&
      chapter.session.overflows(fit: app.settings.s('reader.fit'), mode: mode, view: Size(viewW, viewH), joinStrips: app.settings.b('reader.joinStrips'));

  @override
  bool _two(Size view) => switch (app.settings.s('reader.double')) {
        'always' => true,
        'landscape' => view.width > view.height,
        'tablet' => view.width > view.height && isTablet(context),
        _ => false,
      };

  Widget pagerView({required bool two, required bool coverAlone, required bool joinStrips}) {
    final s = app.settings;
    if (reading.arrange(paged: true, two: two, coverAlone: coverAlone, joinStrips: joinStrips)) {
      // Same page view: a new one would jump, mid-swipe too. Moved only if strips joined before
      // this page changed where it is.
      if (pager != null) WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? pagerToReading() : null);
    }
    final slots = reading.slots, at = reading.at;
    pager ??= PageController(initialPage: at);
    final pv = PageView.builder(
      key: ValueKey(mode),
      controller: pager,
      scrollDirection: mode == 'vertical' ? Axis.vertical : Axis.horizontal,
      reverse: mode == 'rtl',
      physics: zoomed || ctrl || fingers.length > 1 || _overflows || (mode == 'vertical' && s.s('reader.wheel') == 'page' && isDesktop(context))
          ? const NeverScrollableScrollPhysics()
          : null,
      itemCount: slots.length,
      onPageChanged: reading.show,
      itemBuilder: (_, i) => switch (slots[i]) {
        PageSlot(:final chapter, :final pages) => _spread(chapter, pages, active: i == at),
        final GapSlot g => GestureDetector(behavior: HitTestBehavior.opaque, excludeFromSemantics: true, onTapUp: _tap, child: _gapView(g)),
      },
    );
    // A swipe takes over from a tap's slide.
    return NotificationListener<ScrollStartNotification>(
      onNotification: (n) {
        if (n.dragDetails != null) _slide.stop();
        return false;
      },
      child: pv,
    );
  }
}
