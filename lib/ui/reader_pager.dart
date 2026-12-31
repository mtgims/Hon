part of 'reader_screen.dart';

/// Pages that turn: left to right, right to left or down, a spread at a time. A chapter's last page
/// turns into the next one's first, which says its name for a moment.
mixin _PagerView on _ReaderBase {
  PageController? pager;

  /// The zoom view of the page on screen.
  final pageZoom = ZoomTarget();

  int? _turnTo;

  /// The slot a step back goes to, which opens at its page's end.
  int? _backTo;
  double _slideFrom = 0, _slideBy = 0;

  /// Page turns slide by jumps, frame by frame: the page view's own slide ignores taps until it
  /// ends, so quick taps on the edge were lost, and a finger touching it stopped it halfway. A tap
  /// meanwhile carries the slide on to the next page.
  late final _slide = AnimationController(vsync: this, duration: Motion.medium)..addListener(_slid);

  /// The chapter just turned to says so: its name, and its page's colours behind it.
  late final _cue = AnimationController(vsync: this, duration: Delays.chapterName, animationBehavior: AnimationBehavior.preserve, value: 1);
  late final _cueShown = _cue.drive(_Held());
  (ReadChapter, int)? _cueFor;
  List<(int, int)> _cueMissing = const [];
  ReadChapter? _cueLast;

  void cueChapter() {
    final (last, now) = (_cueLast, (chapter, page));
    _cueLast = chapter;
    if (webtoon || reading.gap != null || last == null) {
      _cue.value = 1;
    } else if (!identical(last, chapter)) {
      _cueFor = now;
      _cueMissing = reading.chapters.indexOf(last) < reading.chapters.indexOf(chapter) ? chapter.missing : last.missing;
      _cue.forward(from: 0);
    } else if (_cueFor != now && _cue.value < _Held.out) {
      _cue.forward(from: Motion.on ? _Held.out : 1);
    }
    // Ready before the chapter's end is reached.
    final k = reading.chapters.indexOf(chapter) + 1;
    if (!glowing || page < count - 3 || k >= reading.chapters.length) return;
    webtoon ? glows.between(chapter, reading.chapters[k]) : glows.behind(reading.chapters[k], 0);
  }

  /// The empty room at each side of the page shown.
  double get _beside {
    final fit = this.fit;
    if (reading.slots[reading.at] case PageSlot(:final chapter, :final pages)) {
      final groups = chapter.session.groupsOf(pages, joinStrips: app.settings.b('reader.joinStrips'));
      if (!pages.every(chapter.session.heights.containsKey)) return 0;
      if (fit != 'contain' && groups.length == 1) return (viewW - chapter.session.fitSize(groups.single, fit, Size(viewW, viewH)).width) / 2;
      final each = viewW / groups.length;
      final wide = [for (final g in groups) math.min(each, chapter.session.fitSize(g, 'height', Size(viewW, viewH)).width)].fold(0.0, math.max);
      return (viewW - wide * groups.length) / 2;
    }
    return 0;
  }

  Widget _cueView() {
    final (c, _) = _cueFor!;
    return FadeTransition(opacity: _cueShown, child: _shaded(ChapterCue(c, beside: zoomed ? 0 : _beside, missing: _cueMissing, background: background)));
  }

  void disposePager() {
    pager?.dispose();
    _cue.dispose();
    _slide.dispose();
  }

  void forgetPager() {
    pager?.dispose();
    pager = null;
    pageZoom.forget();
  }

  /// The pages on screen.
  Iterable<(ReadChapter, int)> pagerShown() sync* {
    if (reading.slots[reading.at] case PageSlot(:final chapter, :final pages)) {
      for (final i in pages) {
        yield (chapter, i);
      }
    }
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

  void pagerStep(int d, {bool held = false}) {
    // A tap while the last turn still slides counts from where it was going.
    final sliding = _slide.isAnimating && _turnTo != null;
    if (held && (sliding || (pageZoom.page?.moving ?? false))) return;
    if (!sliding && app.settings.b('reader.wholePage') && (pageZoom.page?.advance(d) ?? false)) return;
    if (held && reading.leaves(reading.at, d)) return;
    final i = (sliding ? _turnTo! : reading.at) + d;
    if (i < 0 || i >= reading.slots.length) {
      if (d > 0) {
        _stopAuto();
        _setMenu(true);
      }
      return;
    }
    _backTo = d < 0 ? i : null;
    _slideTo(i);
  }

  /// A finger at the edge of a page bigger than the screen takes over the page view's own swipe,
  /// which is off there.
  Drag? _pullPage(double by, DragStartDetails start, VoidCallback onCancel) {
    final p = pager, d = (by < 0) == (mode == 'rtl') ? -1 : 1, to = reading.at + d;
    if (p == null || !p.hasClients || fingers.length != 1 || to < 0 || to >= reading.slots.length) return null;
    setState(() => _backTo = d < 0 ? to : null);
    return p.position.drag(start, onCancel);
  }

  /// Where the pages of [groups] are drawn on the screen, side by side; null until measured.
  Rect? _pictureOf(ReadChapter c, List<List<int>> groups) {
    if (!groups.every((g) => g.every(c.session.heights.containsKey))) return null;
    final each = Size(viewW / groups.length, viewH);
    final sizes = [for (final g in groups) applyBoxFit(BoxFit.contain, c.session.fitSize(g, 'width', each), each).destination];
    final high = sizes.fold(0.0, (h, s) => math.max(h, s.height)), top = (viewH - high) / 2;
    return groups.length == 1
        ? Rect.fromLTWH((viewW - sizes[0].width) / 2, top, sizes[0].width, high)
        : Rect.fromLTRB(viewW / 2 - sizes[0].width, top, viewW / 2 + sizes[1].width, top + high);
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

  Widget _spread(ReadChapter c, List<int> s, {bool active = false, bool fromEnd = false}) {
    final fit = this.fit, full = active && sharp;
    final groups = c.session.groupsOf(s, joinStrips: app.settings.b('reader.joinStrips'));
    final order = mode == 'rtl' ? groups.reversed.toList() : groups;
    Size? content;
    Rect? picture;
    final Widget page;
    if (fit != 'contain' && groups.length == 1) {
      final g = groups.single;
      final size = content = c.session.fitSize(g, fit, Size(viewW, viewH));
      picture = Alignment.center.inscribe(size, Offset.zero & Size(math.max(size.width, viewW), math.max(size.height, viewH)));
      // One gesture system: the zoom view itself moves along a tall or wide page.
      page = SizedBox(
        width: math.max(size.width, viewW),
        height: math.max(size.height, viewH),
        child: Center(child: SizedBox.fromSize(size: size, child: g.length > 1 ? _stacked(c, g, full: full) : _img(c, g[0], BoxFit.contain, full: full))),
      );
    } else {
      picture = _pictureOf(c, order);
      // Two pages meet in the middle, as a drawing over both needs.
      Alignment side(List<int> g) =>
          order.length == 1 ? Alignment.center : g == order.first ? Alignment.centerRight : Alignment.centerLeft;
      page = Row(children: [
        for (final g in order)
          Expanded(
            child: g.length == 1
                ? SizedBox.expand(child: _img(c, g[0], BoxFit.contain, full: full, alignment: side(g)))
                : Align(alignment: side(g), child: _stacked(c, g, full: full)),
          ),
      ]);
    }
    return PageZoom(
      active: active ? pageZoom : null,
      level: app.settings.d('reader.doubleTapZoom'),
      wheel: ctrl || app.settings.s('reader.wheel') == 'zoom',
      onZoom: (z, moving) => _zoomedTo(z, moving: moving),
      onTap: (d, zoom) => _tap(d, zoom: zoom),
      view: Size(viewW, viewH),
      rtl: mode == 'rtl',
      vertical: mode == 'vertical',
      fromEnd: fromEnd,
      opensAt: app.settings.b('reader.keepZoom') ? pageZoom.scale : 1,
      pull: zoomed || _overflows ? _pullPage : null,
      picture: picture,
      content: content == null ? null : Size(math.max(content.width, viewW), math.max(content.height, viewH)),
      child: page,
    );
  }

  bool get _overflows =>
      reading.gap == null &&
      chapter.session.overflows(fit: fit, mode: mode, view: Size(viewW, viewH), joinStrips: app.settings.b('reader.joinStrips'));

  @override
  bool _two(Size view) => switch (app.settings.pagesFor(widget.gallery)) {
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
        PageSlot(:final chapter, :final pages) => _spread(chapter, pages, active: i == at, fromEnd: i == _backTo && app.settings.b('reader.wholePage')),
        final GapSlot g => GestureDetector(behavior: HitTestBehavior.opaque, excludeFromSemantics: true, onTapUp: _tap, child: _gapView(g)),
      },
    );
    // A swipe takes over from a tap's slide.
    return NotificationListener<ScrollStartNotification>(
      onNotification: (n) {
        if (n.dragDetails != null) {
          _slide.stop();
          _readOn();
        }
        return false;
      },
      child: Stack(fit: StackFit.expand, children: [
        if (_cueFor case (final c, final i) when glowing)
          RepaintBoundary(child: CustomPaint(painter: GlowBehind(() => glows.behind(c, i), _cueShown, glows, readerColors(s)))),
        pv,
        if (_cueFor != null && !bars) IgnorePointer(child: _cueView()),
      ]),
    );
  }
}

/// In quickly, held, and out: how strong a chapter's cue is over its time. Without animations it's
/// there and then gone.
class _Held extends Animatable<double> {
  static const out = .78;

  @override
  double transform(double t) {
    if (!Motion.on) return t < out ? 1 : 0;
    return t < .08 ? Curves.easeOut.transform(t / .08) : t < out ? 1 : 1 - Curves.easeInOut.transform((t - out) / (1 - out));
  }
}
