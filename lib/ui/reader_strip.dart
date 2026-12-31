part of 'reader_screen.dart';

/// Starts at the place being read. Android's page transition shows a picture of the reader's
/// first frame until it ends, so moving there a frame later would show as a jump.
class _StripScroll extends ScrollController {
  _StripScroll(this.place) : super(keepScrollOffset: false);
  final double Function() place;

  @override
  double get initialScrollOffset => place();
}

/// Continuous mode: the chapters as one strip that scrolls, zoomed with two fingers.
mixin _StripView on _ReaderBase {
  late final scroll = _StripScroll(() => _toRead.clamp(0, _stripEnd));

  /// The strip's zoom and how far it is moved sideways when zoomed in.
  double wz = 1, wx = 0;
  Timer? _rest;
  late final _glide = Glide(this, onEnd: () {
    _to = null;
    if (mounted) _zoomedTo(zoomed);
  });
  double? _to; // the zoom a double-tap or a key is on its way to

  /// The strip is on its way to where reading is: where it passes isn't being read.
  bool _placing = false;

  /// The strip was put [Reading.within] a page and not scrolled since: it stays on that spot as
  /// the pages load and get their real heights.
  bool _held = false;

  StripLayout get _strip => (viewWidth: viewW, maxWidth: app.settings.d('reader.maxWidth'), wideFull: app.settings.b('reader.wideFull'), gap: app.settings.d('reader.gap'), zoom: wz);

  /// Room for a gap between chapters: enough to read, short of a screen.
  double get _gapHeight => math.max(220.0, viewH * .45);

  /// A page's width on the strip, before zooming.
  double stripWidth(ReadChapter c, int i) => c.session.widthOn(i, _strip);

  double stripExtent(int slot) => reading.extentOf(slot, _strip, _gapHeight);

  void disposeStrip() {
    _glide.dispose();
    _rest?.cancel();
    scroll.dispose();
  }

  /// The light between chapters, behind the pages.
  void _paintGlows(Canvas canvas, Size size) {
    if (!scroll.hasClients) return;
    final h = _gapHeight, colors = readerColors(app.settings);
    for (final (k, c) in reading.chapters.indexed.skip(1)) {
      final top = reading.offsetOf(reading.slotOf(c, 0) - 1, _strip, h) - scroll.offset;
      if (top + 1.5 * h < 0 || top - h / 2 > size.height) continue;
      final g = glows.between(reading.chapters[k - 1], c);
      if (g == null) continue;
      drawGlow(canvas, g.images[0], Rect.fromLTWH(0, top - h / 2, size.width, h * 2), g.fade.value, colors);
      // Each page's edge, running out over most of the way to the other.
      final tall = h * .8, last = reading.chapters[k - 1].session;
      Rect edge(ReaderSession s, int page, double top) {
        final wide = s.widthOn(page, _strip) * wz * (1 + 2 * edgeSides);
        return Rect.fromLTWH((size.width - wide) / 2, top, wide, tall);
      }

      final above = top - app.settings.d('reader.gap') * wz;
      drawGlow(canvas, g.images[1], edge(last, last.count - 1, above - tall * edgeBehind), g.fade.value, colors);
      drawGlow(canvas, g.images[2], edge(c.session, 0, top + h - tall * (1 - edgeBehind)), g.fade.value, colors);
    }
  }

  /// The gap in [slot], its text coming in as it nears the middle of the screen and going as it
  /// leaves.
  Widget _passing(int slot, Widget child) => AnimatedBuilder(
        animation: scroll,
        child: child,
        builder: (_, child) {
          if (!scroll.hasClients || !Motion.on) return child!;
          final h = _gapHeight, middle = reading.offsetOf(slot, _strip, h) + h / 2 - scroll.offset;
          final off = ((middle - viewH / 2) / (viewH * .6)).clamp(-1.0, 1.0);
          return Opacity(opacity: 1 - off * off, child: Transform.translate(offset: Offset(0, off * -24), child: child));
        },
      );

  void resetStripZoom() {
    _glide.stop();
    _to = null;
    wz = 1;
    wx = 0;
  }

  /// The room beside the strip changed from [from] wide: narrower than the screen, it stays as wide
  /// as it was while that fits.
  void stripRoom(double from) {
    if (wz < 1) wz = math.min(1, wz * from / viewW);
  }

  void _onScroll() {
    if (!webtoon || !scroll.hasClients || _placing) return;
    _held = false;
    final i = reading.slotShown(scroll.offset, viewH, scroll.position.maxScrollExtent, _strip, _gapHeight);
    reading.show(i, within: reading.withinAt(scroll.offset, viewH, i, _strip, _gapHeight));
    _rest?.cancel();
    _rest = Timer(const Duration(milliseconds: 300), reading.recordWithin);
  }

  /// How far the strip scrolls. The list's own end is a guess from the pages it has built.
  double get _stripEnd => math.max(0, reading.offsetOf(reading.slots.length, _strip, _gapHeight) - viewH);

  double get _toRead => reading.offsetToRead(viewH, _strip, _gapHeight);

  /// The pages on screen.
  Iterable<(ReadChapter, int)> stripShown() sync* {
    if (!scroll.hasClients) return;
    final last = reading.slotAt(scroll.offset + viewH - 1, _strip, _gapHeight);
    for (var i = reading.slotAt(scroll.offset, _strip, _gapHeight); i <= last; i++) {
      if (reading.slots[i] case PageSlot(:final chapter, :final pages)) yield (chapter, pages.first);
    }
  }

  /// To what's being read.
  void stripToReading() {
    if (scroll.hasClients) {
      _placing = true;
      scroll.jumpTo(_toRead.clamp(0, _stripEnd));
      _held = reading.within != null;
    }
    _placing = false;
  }

  /// Where the slot being read starts and how high it is.
  (double, double) get stripPlace => (reading.offsetOf(reading.at, _strip, _gapHeight), stripExtent(reading.at));

  /// Pages got their real heights; the slot being read was at [before]. What's being read stays
  /// where it was.
  void stripResized((double, double) before) {
    final now = stripPlace;
    if (!scroll.hasClients || now == before) return;
    if (_held) {
      scroll.position.correctPixels(_toRead);
    } else {
      scroll.position.correctBy(now.$1 - before.$1);
    }
  }

  /// [slots] came in front of the strip: what was on screen stays there.
  void stripPrepended(int slots) {
    if (!scroll.hasClients) return;
    var by = 0.0;
    for (var i = 0; i < slots; i++) {
      by += stripExtent(i);
    }
    scroll.position.correctBy(by);
  }

  bool stripCanGo(double by) =>
      scroll.hasClients && (by > 0 ? scroll.offset < scroll.position.maxScrollExtent - 1 : by < 0 && scroll.offset > scroll.position.minScrollExtent + 1);

  void stripStep(int d, {bool held = false}) {
    if (!scroll.hasClients || held && scroll.position.isScrollingNotifier.value) return;
    // Scrolling past the end shows the bars.
    if (d > 0 && scroll.offset >= scroll.position.maxScrollExtent - 1) return _setMenu(true);
    var to = (scroll.offset + d * viewH * .85).clamp(0.0, scroll.position.maxScrollExtent);
    if (held) {
      final c = d > 0 ? reading.gap?.after ?? chapter : chapter;
      if (c.count == 0) return;
      final start = reading.offsetOf(reading.slotOf(c, 0), _strip, _gapHeight);
      final end = reading.offsetOf(reading.slotOf(c, c.count - 1) + 1, _strip, _gapHeight) - viewH;
      to = d > 0 ? math.min(to, math.max(end, scroll.offset)) : math.max(to, math.min(start, scroll.offset));
      if ((to - scroll.offset).abs() < 1) return;
    }
    Motion.scroll(scroll, to, d: Motion.medium);
  }

  /// Auto-advance for [seconds] more: as far in all as its steps would go, without a stop.
  void stripFlow(double seconds) {
    if (!scroll.hasClients || scroll.position.isScrollingNotifier.value) return;
    final end = scroll.position.maxScrollExtent;
    if (scroll.offset >= end - 1) {
      final next = reading.after.state;
      if (reading.runsOn && (next == EdgeState.finding || next == EdgeState.found || next == EdgeState.loading)) return;
      _stopAuto();
      return _setMenu(true);
    }
    // Not into a page that is still on its way.
    if (reading.slots[reading.slotAt(math.min(scroll.offset + viewH, end + viewH - 1), _strip, _gapHeight)] case PageSlot(:final chapter, :final pages)
        when !_pageThere(chapter, pages.first)) {
      return;
    }
    scroll.jumpTo(math.min(end, scroll.offset + viewH * .85 / app.settings.i('reader.autoSeconds') * seconds));
  }

  /// One finger's way since it is alone on the strip, and whether it moves the strip sideways too:
  /// null until its first bit tells.
  Offset _way = Offset.zero;
  bool? _sideways;

  void stripFingerStart() {
    _way = Offset.zero;
    _sideways = app.settings.b('reader.stripSteady') ? null : true;
  }

  void stripFingerMove(PointerMoveEvent e) {
    final old = fingers[e.pointer]!;
    if (fingers.length == 1) {
      fingers[e.pointer] = e.localPosition;
      if (wz <= 1) return;
      var by = e.localPosition.dx - old.dx;
      _way += e.localPosition - old;
      if (_sideways == null) {
        if (_way.distance < kTouchSlop / 2) return;
        _sideways = _way.dx.abs() > _way.dy.abs() / 2;
        by = _way.dx;
      }
      if (_sideways!) setState(() => wx = (wx + by).clamp(viewW - viewW * wz, 0));
      return;
    }
    final other = fingers.entries.firstWhere((f) => f.key != e.pointer).value;
    final before = (old - other).distance, now = (e.localPosition - other).distance;
    final midOld = (old + other) / 2, mid = (e.localPosition + other) / 2;
    fingers[e.pointer] = e.localPosition;
    if (before > 1) stripZoomTo(wz * now / before, midOld, move: mid - midOld);
  }

  /// Zooms with what is at [focal] kept there; [glide] shows the way.
  void stripZoomTo(double z, Offset focal, {Offset move = Offset.zero, bool glide = false}) {
    if (!scroll.hasClients) return;
    // Out to a fifth of the screen's width: a strip that fills a wide window is too big to read.
    z = z.clamp(math.min(1.0, 20 / app.settings.d('reader.maxWidth')), 6.0);
    _glide.stop();
    _held = false;
    // The place on a page, not on the strip: the gaps between chapters don't grow with the pages.
    final y = scroll.offset + focal.dy, slot = reading.slotAt(y, _strip, _gapHeight);
    final down = (y - reading.offsetOf(slot, _strip, _gapHeight)) / stripExtent(slot);
    final from = wz, across = (focal.dx - wx - viewW * math.max(wz, 1) / 2) / wz;
    void at(double z) {
      setState(() {
        wz = z;
        // Narrower than the screen, the strip stays centred.
        wx = z <= 1 ? 0 : (focal.dx + move.dx - across * z - viewW * z / 2).clamp(viewW - viewW * z, 0.0);
      });
      _zoomedTo(z > 1.01, moving: _glide.moving);
      final top = reading.offsetOf(slot, _strip, _gapHeight) + down * stripExtent(slot) - focal.dy - move.dy;
      scroll.position.correctPixels(top.clamp(0.0, _stripEnd));
    }

    chapter.session.zoomedTo(z);
    if (!glide) {
      _to = null;
      return at(z);
    }
    _to = z;
    _glide.run((v) => at(zoomBetween(from, z, v)));
  }

  /// By [k] around the middle of the screen; 0 goes back to the screen's width.
  void stripZoomBy(double k) => stripZoomTo(k == 0 ? 1 : (_to ?? wz) * k, Offset(viewW / 2, viewH / 2), glide: true);

  void settleStripZoom() => _glide.settle();

  /// Back to the screen's width from any zoom, in or out; in only from there.
  void _stripDoubleTap(Offset at) => stripZoomTo((wz - 1).abs() > .01 ? 1 : app.settings.d('reader.doubleTapZoom'), at, glide: true);

  Widget stripView() {
    final s = app.settings, slots = reading.slots;
    final layout = _strip;
    final strip = ListView.builder(
      controller: scroll,
      // Ctrl + wheel zooms.
      physics: fingers.length > 1 || ctrl ? const NeverScrollableScrollPhysics() : null,
      itemCount: slots.length,
      itemExtentBuilder: (i, _) => i < slots.length ? stripExtent(i) : null,
      itemBuilder: (_, i) => switch (slots[i]) {
        PageSlot(:final chapter, :final pages) => Align(
            alignment: Alignment.topCenter,
            child: SizedBox(width: chapter.session.widthOn(pages.first, layout) * wz, height: stripExtent(i) - s.d('reader.gap') * wz, child: _img(chapter, pages.first, BoxFit.fill, full: sharp)),
          ),
        final GapSlot g => SizedBox(width: viewW, child: g.before != null && g.after != null ? _passing(i, _gapView(g)) : _gapView(g)),
      },
    );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTapUp: (d) => _tap(d, zoom: isDesktop(context) ? null : () => _stripDoubleTap(d.localPosition)),
      child: ClipRect(
        child: OverflowBox(
          alignment: Alignment.topLeft,
          minWidth: viewW * math.max(wz, 1),
          maxWidth: viewW * math.max(wz, 1),
          child: Transform.translate(
            offset: Offset(wx, 0),
            child: Stack(fit: StackFit.expand, children: [
              if (glowing && reading.chapters.length > 1)
                RepaintBoundary(child: CustomPaint(painter: _StripGlow(_paintGlows, Listenable.merge([scroll, glows])))),
              NotificationListener<ScrollUpdateNotification>(
                onNotification: (n) {
                  if (n.dragDetails != null && !n.metrics.outOfRange) _readOn();
                  return false;
                },
                child: strip,
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _StripGlow extends CustomPainter {
  final void Function(Canvas, Size) draw;
  _StripGlow(this.draw, Listenable repaint) : super(repaint: repaint);

  @override
  void paint(Canvas canvas, Size size) => draw(canvas, size);

  @override
  bool shouldRepaint(_StripGlow old) => true;
}
