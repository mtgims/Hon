part of 'reader_screen.dart';

/// Continuous mode: the chapters as one strip that scrolls, zoomed with two fingers.
mixin _StripView on _ReaderBase {
  final scroll = ScrollController();

  /// The strip's zoom and how far it is moved sideways when zoomed in.
  double wz = 1, wx = 0;
  Timer? _tapWait, _rest;

  /// The strip is on its way to where reading is: where it passes isn't being read.
  bool _placing = false;

  /// The strip was put [Reading.within] a page and not scrolled since: it stays on that spot as
  /// the pages load and get their real heights.
  bool _held = false;
  Offset _tapPos = Offset.zero;

  StripLayout get _strip => (viewWidth: viewW, maxWidth: app.settings.d('reader.maxWidth'), gap: app.settings.d('reader.gap'), zoom: wz);

  /// Room for a gap between chapters: enough to read, short of a screen.
  double get _gapHeight => math.max(220.0, viewH * .45);

  double stripExtent(int slot) => reading.extentOf(slot, _strip, _gapHeight);

  void disposeStrip() {
    _tapWait?.cancel();
    _rest?.cancel();
    scroll.dispose();
  }

  void resetStripZoom() {
    wz = 1;
    wx = 0;
  }

  void _onScroll() {
    if (!webtoon || !scroll.hasClients || _placing) return;
    _held = false;
    final i = reading.slotShown(scroll.offset, viewH, scroll.position.maxScrollExtent, _strip, _gapHeight);
    reading.show(i, within: reading.withinAt(scroll.offset, viewH, i, _strip, _gapHeight));
    _rest?.cancel();
    _rest = Timer(const Duration(milliseconds: 300), reading.recordWithin);
  }

  double get _toRead => reading.offsetToRead(viewH, _strip, _gapHeight);

  /// To what's being read.
  void stripToReading() {
    if (scroll.hasClients) {
      _placing = true;
      scroll.jumpTo(_toRead.clamp(0, scroll.position.maxScrollExtent));
      _held = reading.within != null;
    }
    _placing = false;
  }

  /// [slot] got its real height, [by] more than it had: what's being read stays where it was.
  void stripResized(int slot, double by) {
    if (!scroll.hasClients) return;
    if (_held && slot <= reading.at) {
      scroll.position.correctPixels(_toRead);
    } else if (slot < reading.at) {
      scroll.position.correctBy(by);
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

  void stripStep(int d) {
    if (!scroll.hasClients) return;
    // Scrolling past the end shows the bars.
    if (d > 0 && scroll.offset >= scroll.position.maxScrollExtent - 1) return _setMenu(true);
    final to = (scroll.offset + d * viewH * .85).clamp(0.0, scroll.position.maxScrollExtent);
    Motion.scroll(scroll, to, d: Motion.medium);
  }

  void stripFingerMove(PointerMoveEvent e) {
    final old = fingers[e.pointer]!;
    if (fingers.length == 1) {
      fingers[e.pointer] = e.localPosition;
      if (wz > 1) setState(() => wx = (wx + e.localPosition.dx - old.dx).clamp(viewW - viewW * wz, 0));
      return;
    }
    final other = fingers.entries.firstWhere((f) => f.key != e.pointer).value;
    final before = (old - other).distance, now = (e.localPosition - other).distance;
    final midOld = (old + other) / 2, mid = (e.localPosition + other) / 2;
    fingers[e.pointer] = e.localPosition;
    if (before > 1) stripZoomTo(wz * now / before, midOld, move: mid - midOld);
  }

  /// Keeps [focal] under the fingers.
  void stripZoomTo(double z, Offset focal, {Offset move = Offset.zero}) {
    if (!scroll.hasClients) return;
    // Out to a fifth of the screen's width: a strip that fills a wide window is too big to read.
    z = z.clamp(math.min(1.0, 20 / app.settings.d('reader.maxWidth')), 6.0);
    final k = z / wz;
    final y = (scroll.offset + focal.dy) * k - focal.dy - move.dy;
    setState(() {
      // Narrower than the screen, the strip stays centred.
      wx = z <= 1 ? 0 : ((wx - focal.dx) * k + focal.dx + move.dx).clamp(viewW - viewW * z, 0.0);
      wz = z;
      zoomed = z > 1.01;
    });
    chapter.session.zoomedTo(z);
    scroll.position.correctPixels(math.max(0, y));
  }

  /// Taps on the sides act at once; in the middle they wait for a double-tap.
  void _stripTap(TapUpDetails d) {
    final level = app.settings.d('reader.doubleTapZoom');
    if (isDesktop(context) || level <= 1) return _tap(d);
    final waits = zoomed || !app.settings.b('reader.fastTaps') || _actionAt(d.localPosition) == 'menu';
    final twice = waits && (_tapWait?.isActive ?? false) && (d.localPosition - _tapPos).distance < kDoubleTapSlop;
    _tapPos = d.localPosition;
    _tapWait?.cancel();
    if (twice) return stripZoomTo(zoomed ? chapter.session.keptZoom ?? 1 : level, d.localPosition);
    if (!waits) return _tap(d);
    _tapWait = Timer(doubleTapWindow, () => mounted ? _tap(d) : null);
  }

  Widget stripView() {
    final s = app.settings, slots = reading.slots;
    final w = viewW * s.d('reader.maxWidth') / 100 * wz;
    final strip = ListView.builder(
      controller: scroll,
      // Ctrl + wheel zooms.
      physics: fingers.length > 1 || ctrl ? const NeverScrollableScrollPhysics() : null,
      itemCount: slots.length,
      itemExtentBuilder: (i, _) => i < slots.length ? stripExtent(i) : null,
      itemBuilder: (_, i) => switch (slots[i]) {
        PageSlot(:final chapter, :final pages) => Align(
            alignment: Alignment.topCenter,
            child: SizedBox(width: w, height: stripExtent(i) - s.d('reader.gap') * wz, child: _img(chapter, pages.first, BoxFit.fill, full: zoomed)),
          ),
        final GapSlot g => SizedBox(width: viewW, child: _gapView(g)),
      },
    );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTapUp: _stripTap,
      child: ClipRect(
        child: OverflowBox(
          alignment: Alignment.topLeft,
          minWidth: viewW * math.max(wz, 1),
          maxWidth: viewW * math.max(wz, 1),
          child: Transform.translate(offset: Offset(wx, 0), child: strip),
        ),
      ),
    );
  }
}
