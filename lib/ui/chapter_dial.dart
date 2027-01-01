import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/chapter_lists.dart';
import '../core/l10n.dart';
import 'dial_scale.dart';
import 'kit/kit.dart';
import 'navigation.dart';
import 'tokens.dart';
import 'widgets.dart' show Watch;

final _scales = Expando<DialScale>();

/// How [list], in the order it's shown in, lies on a dial; null when it's short enough to scroll.
DialScale? dialScale(List<ChapterEntry> list, {required bool newestFirst}) {
  if (list.length < 100) return null;
  final scale = _scales[list] ??= DialScale([for (final e in newestFirst ? list.reversed : list) e.chapter.number]);
  return scale.numberAt(scale.last) < 100 ? null : scale;
}

/// Sent up from a [ChapterDial] as it opens and folds, for what would be in its way.
class DialOpened extends Notification {
  const DialOpened(this.open);
  final bool open;
}

/// A dial to turn through a long list of chapters with, like a camera's zoom, over the list in
/// [child]. Folded, it's the number of the chapter at the top.
class ChapterDial extends StatefulWidget {
  const ChapterDial({super.key, required this.child});
  final Widget child;

  static double _button(BuildContext context) => isDesktop(context) ? 36 : 48;

  /// What a list under it needs below its last row to scroll clear of its buttons.
  static double roomIn(BuildContext context) => _Dial.of(context) == null ? 0 : _button(context) + 2 * Gaps.min;

  @override
  State<ChapterDial> createState() => _ChapterDialState();
}

class _Dial extends InheritedWidget {
  const _Dial(this.state, {required super.child});
  final _ChapterDialState state;
  static _ChapterDialState? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_Dial>()?.state;
  @override
  bool updateShouldNotify(_Dial old) => false;
}

class _ChapterDialState extends State<ChapterDial> with TickerProviderStateMixin {
  static const _radius = 230.0, _edge = 12.0, _mark = 20.0;

  /// Its face, when what it shows changed.
  final _face = ValueNotifier(0);
  late final AnimationController _back;

  /// Turns by itself to a place picked on it.
  late final AnimationController _spin;
  double _spinFrom = 0, _spinTo = 0;

  /// Folds it once nobody touches it, or has the mouse over it.
  Timer? _alone;
  bool _touched = false, _hovered = false;
  final _focus = FocusNode(debugLabel: 'chapter dial');

  _DialRowsState? _rows;
  DialScale? get _scale => _rows?.widget.scale;
  bool _inSight = false, _open = false, _turning = false;

  /// What the dial was last built for.
  (DialScale?, int?, bool)? _builtFor;

  /// The chapter under the pointer, counted from the first; between two while it turns.
  double _at = 0;

  /// Chapters in a degree, and what it was when let go.
  double _zoom = 1, _from = 1;

  /// How far over its bottom the finger is.
  double _over = 0;

  /// Where the list is since the dial moved it: its end can stop it short of the chapter.
  double? _held;
  bool _moved = false, _asked = false;

  /// The shell's bar stays as it is while the dial is open, which would move with it.
  bool _holds = false;

  void _hold(bool on) {
    if (on == _holds || on && BarRoom.of(context) == 0) return;
    nav.bars.held = _holds = on;
    final rows = _rows;
    // The end of the list came in meanwhile.
    if (!on && (rows == null || rows.left < BarRoom.of(context))) nav.showBars();
  }

  @override
  void deactivate() {
    if (_holds) nav.bars.held = _holds = false;
    super.deactivate();
  }

  @override
  void dispose() {
    _face.dispose();
    _back.dispose();
    _spin.dispose();
    _alone?.cancel();
    _focus.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _back = AnimationController(vsync: this)..addListener(_zoomBack);
    _spin = AnimationController(vsync: this)..addListener(_spun);
  }

  void _attach(_DialRowsState rows) {
    _rows = rows;
    _held = null;
    _look();
  }

  void _detach(_DialRowsState rows) {
    if (_rows != rows) return;
    _rows = null;
    _look();
  }

  /// Looks where the list is once it's laid out.
  void _look() {
    if (_asked) return;
    _asked = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _asked = false;
      if (mounted) _looked();
    });
  }

  void _looked() {
    final rows = _rows, scale = _scale, sight = rows != null && scale != null && rows.inSight;
    final now = (scale, rows?.widget.stopped, sight);
    if (now != _builtFor) {
      setState(() {
        _builtFor = now;
        _inSight = sight;
      });
      if (!sight) _show(false);
    }
    if (rows == null || scale == null) return;
    final pixels = rows.pixels, was = (_at, _zoom);
    if (_moved) {
      _moved = false;
      _held = pixels;
    } else if (!_turning && !_spin.isAnimating && pixels != _held) {
      _held = null;
      _at = rows.top.toDouble();
    }
    _at = _at.clamp(0, scale.last.toDouble());
    if (!_turning && !_back.isAnimating) _zoom = scale.whole;
    if ((_at, _zoom) != was) _face.value++;
  }

  bool _scrolled(Notification n) {
    if (n is ScrollUpdateNotification || n is ScrollMetricsNotification) _look();
    return false;
  }

  void _leave() {
    _alone?.cancel();
    if (!mounted) return;
    // A second is too short to find the way around it by ear.
    if (!_open || _touched || _hovered || _spin.isAnimating || MediaQuery.accessibleNavigationOf(context)) return;
    _alone = Timer(Delays.dial, () => _show(false));
  }

  void _show(bool open) {
    if (open == _open) return;
    setState(() => _open = open);
    _hold(open);
    DialOpened(open).dispatch(context);
    _leave();
    if (open) _focus.requestFocus();
  }

  void _touch(bool down) {
    _touched = down;
    _leave();
  }

  void _hover(bool over) {
    _hovered = over;
    _leave();
  }

  Future<void> _turnTo(double to) async {
    _spinFrom = _at;
    _spinTo = to;
    _alone?.cancel();
    _spin.duration = Motion.of(Motion.slow);
    // Given up when a finger stops it on the way.
    await _spin.forward(from: 0).orCancel.catchError((Object _) {}, test: (e) => e is TickerCanceled);
    _leave();
  }

  void _spun() {
    final t = _spin.value;
    _go(t == 1 ? _spinTo : _spinFrom + (_spinTo - _spinFrom) * Curves.easeInOutCubic.transform(t));
  }

  void _go(double to) {
    final scale = _scale;
    if (scale == null) return;
    final was = _at.round();
    _at = to.clamp(0, scale.last.toDouble());
    if (_at.round() != was || !_turning && !_spin.isAnimating) {
      _moved = true;
      _rows!.jump(_at.round());
      _look();
    }
    _face.value++;
  }

  void _turnStart(DragStartDetails d, double height) {
    _back.stop();
    _spin.stop();
    _turning = true;
    _over = height - d.localPosition.dy;
    _show(true);
  }

  void _turn(DragUpdateDetails d, double height) {
    final scale = _scale;
    if (scale == null) return;
    _over -= d.delta.dy;
    _zoom = scale.zoomAt(_over - (height - _edge));
    _go(_at - d.delta.dx / _radius * 180 / math.pi * _zoom);
  }

  void _turnEnd() {
    if (!_turning) return;
    _turning = false;
    _at = _at.roundToDouble();
    _from = _zoom;
    _back.duration = Motion.of(Motion.slow);
    unawaited(_back.forward(from: 0));
    _face.value++;
  }

  void _zoomBack() {
    final whole = _scale?.whole;
    if (whole == null || _turning) return;
    _zoom = _from * math.pow(whole / _from, Curves.easeOut.transform(_back.value));
    _face.value++;
  }

  /// To what's on the dial where it was tapped.
  void _tap(TapUpDetails d, Size size) {
    final x = d.localPosition.dx - size.width / 2, y = _edge + _radius - d.localPosition.dy;
    if (x * x + y * y > _radius * _radius) return _show(false);
    final to = _at + math.atan2(x, y) * 180 / math.pi * _zoom, stopped = _rows?.widget.stopped;
    unawaited(_turnTo((stopped != null && (to - stopped).abs() < 4 * _zoom ? stopped.toDouble() : to.roundToDouble()).clamp(0, _scale!.last.toDouble())));
  }

  void _wheel(PointerSignalEvent e) {
    final scale = _scale;
    if (e is! PointerScrollEvent || scale == null || e.scrollDelta.dy == 0) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (_) {
      final down = e.scrollDelta.dy > 0 ? 1 : -1;
      _spin.stop();
      _go(_at.roundToDouble() + (_rows!.widget.newestFirst ? -down : down) * math.max(1, (_zoom * 2).round()));
    });
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    final scale = _scale;
    if (!_open || scale == null || e is KeyUpEvent || HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isAltPressed || HardwareKeyboard.instance.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    if (e.logicalKey == LogicalKeyboardKey.escape) {
      _show(false);
      return KeyEventResult.handled;
    }
    final to = switch (e.logicalKey) {
      LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.arrowUp => _at + 1,
      LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.arrowDown => _at - 1,
      LogicalKeyboardKey.pageUp => _at + 100,
      LogicalKeyboardKey.pageDown => _at - 100,
      LogicalKeyboardKey.home => 0.0,
      LogicalKeyboardKey.end => scale.last.toDouble(),
      _ => null,
    };
    if (to == null) return KeyEventResult.ignored;
    _spin.stop();
    _go(to);
    _leave();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Stack(children: [
        Positioned.fill(
          child: Listener(
            onPointerDown: (_) => _show(false),
            child: NotificationListener<Notification>(onNotification: _scrolled, child: _Dial(this, child: widget.child)),
          ),
        ),
        Positioned.fill(
          child: Watch(
            on: Motion.parts,
            builder: (context, _) => ClipRect(
              child: AnimatedSwitcher(
                duration: Motion.of(Motion.medium),
                transitionBuilder: (child, shown) => FadeTransition(
                  opacity: shown,
                  child: ScaleTransition(alignment: Alignment.bottomCenter, scale: Tween(begin: .9, end: 1.0).animate(shown), child: child),
                ),
                child: _inSight ? _overBottom(context) : const SizedBox.expand(),
              ),
            ),
          ),
        ),
      ]);

  Widget _overBottom(BuildContext context) {
    final inset = MediaQuery.paddingOf(context).bottom;
    final dial = LayoutBuilder(builder: (context, box) => _dial(context, box.maxWidth));
    return Align(
      alignment: Alignment.bottomCenter,
      // Nothing hidden behind the open dial can be tapped, down to the page's end.
      child: MetaData(
        behavior: _open ? HitTestBehavior.opaque : HitTestBehavior.deferToChild,
        // A page with a bar of its own has both bars in its inset.
        child: inset > 0 ? Padding(padding: EdgeInsets.only(bottom: inset), child: dial) : UncoveredBottom(child: dial),
      ),
    );
  }

  Widget _dial(BuildContext context, double room) {
    final rows = _rows, scale = _scale;
    if (rows == null || scale == null) return const SizedBox.shrink();
    final p = Palette(context), style = Theme.of(context).textTheme.labelMedium?.copyWith(color: p.muted);
    var shownNow = 0.0;
    final button = ChapterDial._button(context), stopped = rows.widget.stopped;
    final label = measureText(context, scale.name(scale.last), style);
    final labels = _radius - _mark - 6 - label.height / 2;
    final stopAt = _edge + _mark + 6 + label.height + 12;
    final buttonsAt = stopAt + button + 4;
    final height = buttonsAt + button + Gaps.min;
    // As wide as the circle is there.
    final chord = 2 * math.sqrt(_radius * _radius - math.pow(_radius - height + _edge, 2));
    final size = Size(math.min(room, chord), height);

    // Folded, so the chapter isn't behind it at the list's end.
    Future<void> goTo(int chapter) async {
      await _turnTo(chapter.toDouble());
      if (mounted && !_turning && _at.round() == chapter) _show(false);
    }

    // In from the middle as the dial opens, and gone once it's folded.
    Widget coming(double from, Widget child) => IgnorePointer(
          ignoring: !_open,
          child: ExcludeFocus(
            excluding: !_open,
            child: ExcludeSemantics(
              excluding: !_open,
              child: Opacity(opacity: (shownNow * 2 - 1).clamp(0, 1), child: Transform.translate(offset: Offset(from * 32 * (1 - shownNow), from == 0 ? 24 * (1 - shownNow) : 0), child: child)),
            ),
          ),
        );

    Widget end(String text, int to, Alignment side) => Expanded(
          child: Align(alignment: side, child: coming(-side.x, TextButton(
            style: TextButton.styleFrom(
              minimumSize: Size.square(button),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              foregroundColor: p.s.onSurface,
            ),
            onPressed: () => goTo(to),
            child: SlotLabel(text, maxLines: 1),
          ))),
        );

    Widget face(double shown) => ListenableBuilder(
          listenable: _face,
          builder: (context, _) {
            final marks = scale.marks(_at, _zoom, apart: (label.width + 10) / labels * 180 / math.pi);
            Offset on(double chapter, double radius) {
              final a = (chapter - _at) / _zoom * math.pi / 180;
              return Offset(size.width / 2 + radius * math.sin(a), _edge + _radius - radius * math.cos(a) + (1 - shown) * size.height);
            }

            return Stack(clipBehavior: Clip.none, children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _Face(
                    center: Offset(size.width / 2, _edge + _radius + (1 - shown) * size.height),
                    face: p.s.surfaceContainerHigh,
                    rim: p.border,
                    tick: p.muted,
                    big: p.s.onSurface,
                    accent: p.s.primary,
                    ticks: [for (final m in marks) ((m.at - _at) / _zoom, m.name != null)],
                    stopped: stopped == null || (stopped - _at).abs() > 52 * _zoom ? null : (stopped - _at) / _zoom,
                  ),
                ),
              ),
              for (final m in marks)
                if (m.name case final name?)
                  if (on(m.at.toDouble(), labels) case final o
                      when o.dx > label.width / 2 + 2 && o.dx < size.width - label.width / 2 - 2 && o.dy + label.height / 2 < buttonsAt + (1 - shown) * size.height)
                    Positioned(
                      left: o.dx,
                      top: o.dy,
                      child: FractionalTranslation(translation: const Offset(-.5, -.5), child: Text(name, style: style)),
                    ),
            ]);
          },
        );

    final now = ListenableBuilder(
      listenable: _face,
      builder: (context, _) {
        final at = _at.round(), name = scale.name(at);
        final pill = FilledButton(
          style: FilledButton.styleFrom(
            minimumSize: Size(76, isDesktop(context) ? button : 40),
            tapTargetSize: isDesktop(context) ? MaterialTapTargetSize.shrinkWrap : MaterialTapTargetSize.padded,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            backgroundColor: _open ? null : p.raised,
            foregroundColor: _open ? null : p.s.onSurface,
          ),
          onPressed: () => _show(!_open),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.speed, size: 18),
            const SizedBox(width: 6),
            Text(name, maxLines: 1, style: Theme.of(context).textTheme.titleMedium?.copyWith(color: _open ? p.s.onPrimary : p.s.onSurface)),
          ]),
        );
        // A tooltip's long press would take a finger that rests before it turns.
        return Semantics(
          container: true,
          excludeSemantics: true,
          button: true,
          label: tr('Go to a chapter'),
          onTap: () => _show(!_open),
          expanded: _open,
          onIncrease: at < scale.last ? () => _go(at + 1) : null,
          onDecrease: at > 0 ? () => _go(at - 1) : null,
          value: name,
          increasedValue: scale.name(math.min(at + 1, scale.last)),
          decreasedValue: scale.name(math.max(at - 1, 0)),
          child: isDesktop(context) ? Tooltip(message: tr('Go to a chapter'), child: pill) : pill,
        );
      },
    );

    return Focus(
      focusNode: _focus,
      onKeyEvent: _key,
      child: MouseRegion(
        opaque: false,
        onEnter: (_) => _hover(true),
        onExit: (_) => _hover(false),
        child: Listener(
          onPointerDown: (_) => _touch(true),
          onPointerUp: (_) => _touch(false),
          onPointerCancel: (_) => _touch(false),
          onPointerSignal: _open ? _wheel : null,
          child: RawGestureDetector(
            behavior: _open ? HitTestBehavior.opaque : HitTestBehavior.deferToChild,
            excludeFromSemantics: true,
            gestures: {
              PanGestureRecognizer: GestureRecognizerFactoryWithHandlers<PanGestureRecognizer>(
                PanGestureRecognizer.new,
                (r) => r
                  // Before the lists and pages around it take the finger.
                  ..gestureSettings = const DeviceGestureSettings(touchSlop: 4)
                  ..onStart = ((d) => _turnStart(d, height))
                  ..onUpdate = ((d) => _turn(d, height))
                  ..onEnd = ((_) => _turnEnd())
                  ..onCancel = _turnEnd,
              ),
              if (_open)
                TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                  TapGestureRecognizer.new,
                  (r) => r.onTapUp = (d) => _tap(d, size),
                ),
            },
            child: SizedBox.fromSize(
              size: size,
              child: TweenAnimationBuilder<double>(
                tween: Tween(end: _open ? 1 : 0),
                duration: Motion.of(Motion.slow),
                curve: _open ? Curves.easeOutBack : Curves.easeInCubic,
                builder: (context, shown, _) {
                  shownNow = shown;
                  return Stack(clipBehavior: Clip.none, children: [
                    if (shown > 0) Positioned.fill(child: IgnorePointer(child: ExcludeSemantics(child: face(shown)))),
                    if (stopped != null && shown > 0)
                      Positioned(
                        top: stopAt,
                        left: size.width * .2,
                        right: size.width * .2,
                        height: button,
                        child: coming(
                          0,
                          Center(
                            child: TextButton(
                              style: TextButton.styleFrom(minimumSize: Size.square(button), padding: const EdgeInsets.symmetric(horizontal: 12)),
                              onPressed: () => goTo(stopped),
                              child: SlotLabel(tr('Where you stopped'), maxLines: 1),
                            ),
                          ),
                        ),
                      ),
                    Positioned(
                      left: 12,
                      right: 12,
                      top: buttonsAt,
                      height: button,
                      child: Row(children: [
                        shown > 0 ? end(tr('First'), 0, Alignment.centerLeft) : const Spacer(),
                        const SizedBox(width: Gaps.min),
                        now,
                        const SizedBox(width: Gaps.min),
                        shown > 0 ? end(tr('Last'), scale.last, Alignment.centerRight) : const Spacer(),
                      ]),
                    ),
                  ]);
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Face extends CustomPainter {
  const _Face({required this.center, required this.face, required this.rim, required this.tick, required this.big, required this.accent, required this.ticks, required this.stopped});
  final Offset center;
  final Color face, rim, tick, big, accent;

  /// In degrees from the top, and whether it has a name.
  final List<(double, bool)> ticks;
  final double? stopped;

  @override
  void paint(Canvas canvas, Size size) {
    const radius = _ChapterDialState._radius;
    canvas.drawCircle(center, radius, Paint()..color = face);
    canvas.drawCircle(center, radius, Paint()
      ..color = rim
      ..style = PaintingStyle.stroke);
    void line(double degrees, double from, double to, Color color, double width) {
      final a = degrees * math.pi / 180, way = Offset(math.sin(a), -math.cos(a));
      canvas.drawLine(center + way * from, center + way * to, Paint()
        ..color = color
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round);
    }

    for (final (at, named) in ticks) {
      line(at, radius - 6, radius - (named ? 20 : 14), named ? big : tick, named ? 2 : 1);
    }
    if (stopped case final at?) line(at, radius - 3, radius - 24, accent, 5);
    final top = center.dy - radius;
    canvas.drawPath(
        Path()
          ..moveTo(center.dx - 7, top - 9)
          ..lineTo(center.dx + 7, top - 9)
          ..lineTo(center.dx, top + 3)
          ..close(),
        Paint()..color = accent);
  }

  @override
  bool shouldRepaint(_Face old) => true;
}

/// The rows a [ChapterDial] around them goes through.
class DialRows extends StatefulWidget {
  const DialRows({super.key, required this.scale, required this.newestFirst, required this.stopped, required this.rowHeight, required this.rowOf, required this.chapterAt, required this.sliver});

  /// Null while there's nothing to turn through.
  final DialScale? scale;
  final bool newestFirst;

  /// The chapter the user stopped at, counted from the first; null when none was begun.
  final int? stopped;

  /// Of every row, when they're all as tall.
  final double? rowHeight;

  /// The row a chapter of the list is on, and the chapter on a row or after it.
  final int Function(int chapter) rowOf, chapterAt;

  /// A [JumpRows] when they aren't all as tall.
  final Widget sliver;

  @override
  State<DialRows> createState() => _DialRowsState();
}

class _DialRowsState extends State<DialRows> {
  _ChapterDialState? _dial;

  ScrollPosition get _scroll => Scrollable.of(context, axis: Axis.vertical).position;
  RenderProxySliver get _sliver => context.findRenderObject()! as RenderProxySliver;
  double get pixels => _scroll.pixels;

  /// Still to scroll.
  double get left => _scroll.maxScrollExtent - _scroll.pixels;

  /// The list is what's on screen, not what's over it.
  bool get inSight => _sliver.geometry != null && _sliver.constraints.precedingScrollExtent - pixels < _scroll.viewportDimension / 2;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final dial = _Dial.of(context);
    if (dial == _dial) return;
    _dial?._detach(this);
    _dial = dial?.._attach(this);
  }

  @override
  void didUpdateWidget(DialRows old) {
    super.didUpdateWidget(old);
    if (old.scale != widget.scale || old.stopped != widget.stopped || old.newestFirst != widget.newestFirst) _dial?._attach(this);
  }

  @override
  void dispose() {
    _dial?._detach(this);
    super.dispose();
  }

  /// What stays over the list's top as it scrolls.
  double get _pinned {
    RenderObject top = _sliver;
    while (top.parent is! RenderViewport) {
      top = top.parent!;
    }
    final view = top.parent! as RenderViewport;
    var pinned = PlainRows.of(context) ? TopFade.height : 0.0;
    for (var s = view.childBefore(top as RenderSliver); s != null; s = view.childBefore(s)) {
      pinned += s.geometry!.maxScrollObstructionExtent;
    }
    return pinned;
  }

  int _turned(int chapter) => widget.newestFirst ? widget.scale!.last - chapter : chapter;

  /// The chapter at the top of the list, counted from the first.
  int get top {
    final scroll = _scroll, sliver = _sliver;
    if (scroll.pixels >= scroll.maxScrollExtent - 1) return _turned(widget.scale!.last);
    final down = scroll.pixels + _pinned - sliver.constraints.precedingScrollExtent + 2;
    final row = switch (widget.rowHeight) { final height? => down ~/ height, null => (sliver.child! as _RenderJumpRows).rowAt(down) };
    return _turned(widget.chapterAt(math.max(0, row)).clamp(0, widget.scale!.last));
  }

  /// Puts [chapter] at the top, without building the rows on the way.
  void jump(int chapter) {
    final scroll = _scroll, sliver = _sliver, row = widget.rowOf(_turned(chapter));
    final at = switch (widget.rowHeight) { final height? => row * height, null => (sliver.child! as _RenderJumpRows).startAt(row) };
    final to = sliver.constraints.precedingScrollExtent + at - _pinned;
    scroll.jumpTo(to.clamp(0, math.max(0, scroll.maxScrollExtent)));
    // How long the list is was a guess until its last rows were built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && scroll.hasPixels && scroll.pixels > scroll.maxScrollExtent) scroll.jumpTo(scroll.maxScrollExtent);
    });
  }

  @override
  Widget build(BuildContext context) => _Rows(sliver: widget.sliver);
}

class _Rows extends SingleChildRenderObjectWidget {
  const _Rows({required Widget sliver}) : super(child: sliver);
  @override
  RenderObject createRenderObject(BuildContext context) => _RenderRows();
}

class _RenderRows extends RenderProxySliver {}

/// A list of rows of any height that can start over at one far away.
class JumpRows extends SliverMultiBoxAdaptorWidget {
  JumpRows({super.key, required int count, required NullableIndexedWidgetBuilder builder}) : super(delegate: SliverChildBuilderDelegate(builder, childCount: count));

  @override
  RenderSliverMultiBoxAdaptor createRenderObject(BuildContext context) => _RenderJumpRows(childManager: context as SliverMultiBoxAdaptorElement);
}

class _RenderJumpRows extends RenderSliverList {
  _RenderJumpRows({required super.childManager});

  (int, double)? _start;

  /// Where the row [index] is. One not built starts the list over there, at a guess of how tall the
  /// rows before it are; [RenderSliverList] puts that right as they're scrolled to.
  double startAt(int index) {
    final first = firstChild, last = lastChild;
    if (first == null || last == null) return 0;
    for (RenderBox? c = first; c != null; c = childAfter(c)) {
      if (indexOf(c) == index) return childScrollOffset(c)!;
    }
    final from = indexOf(first), begin = childScrollOffset(first)!;
    final each = (childScrollOffset(last)! + paintExtentOf(last) - begin) / (indexOf(last) - from + 1);
    final at = index == 0 ? 0.0 : math.max(0.0, begin + (index - from) * each);
    _start = (index, at);
    markNeedsLayout();
    return at;
  }

  /// The row [down] the list, of those built.
  int rowAt(double down) {
    var c = firstChild;
    if (c == null) return 0;
    for (var next = childAfter(c); next != null && childScrollOffset(next)! <= down; next = childAfter(next)) {
      c = next;
    }
    return indexOf(c!);
  }

  @override
  void performLayout() {
    if (_start != null && firstChild != null) collectGarbage(childCount, 0);
    super.performLayout();
  }

  @override
  bool addInitialChild({int index = 0, double layoutOffset = 0.0}) {
    final start = _start;
    _start = null;
    if (start != null && super.addInitialChild(index: start.$1, layoutOffset: start.$2)) return true;
    return super.addInitialChild(index: index, layoutOffset: layoutOffset);
  }
}
