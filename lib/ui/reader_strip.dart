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

  StripLayout get _strip => (viewWidth: viewW, maxWidth: app.settings.d('reader.maxWidth'), gap: app.settings.d('reader.gap'), zoom: wz);

  /// Room for a gap between chapters: enough to read, short of a screen.
  double get _gapHeight => math.max(220.0, viewH * .45);

  double stripExtent(int slot) => reading.extentOf(slot, _strip, _gapHeight);

  void disposeStrip() {
    _glide.dispose();
    _rest?.cancel();
    scroll.dispose();
  }

  void resetStripZoom() {
    _glide.stop();
    _to = null;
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
            child: SizedBox(width: w, height: stripExtent(i) - s.d('reader.gap') * wz, child: _img(chapter, pages.first, BoxFit.fill, full: sharp)),
          ),
        final GapSlot g => SizedBox(width: viewW, child: _gapView(g)),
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
          child: Transform.translate(offset: Offset(wx, 0), child: strip),
        ),
      ),
    );
  }
}
