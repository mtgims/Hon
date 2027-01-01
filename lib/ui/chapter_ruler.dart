import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/l10n.dart';
import 'kit/kit.dart';
import 'navigation.dart';
import 'ruler_scale.dart';
import 'tokens.dart';
import 'widgets.dart' show Watch;

final _scales = Expando<RulerScale>();

/// How [list], in the order it's shown in, lies on a ruler; null when it's short enough to scroll.
RulerScale? rulerScale(List<ChapterEntry> list, {required bool newestFirst}) {
  if (list.length < 100) return null;
  final scale = _scales[list] ??= RulerScale([for (final e in newestFirst ? list.reversed : list) e.chapter.number]);
  return scale.numberAt(scale.last) < 100 ? null : scale;
}

/// Between a page's [ChapterRuler] and its [TurnsChapters], the button that turns it.
class RulerLink {
  _ChapterRulerState? _ruler;
  final _ready = ValueNotifier(false);

  /// How far the marks on the button moved, in pixels.
  final _moved = ValueNotifier(0.0);

  void dispose() {
    _ready.dispose();
    _moved.dispose();
  }
}

/// A long list of chapters in [child], turned through with a ruler like a camera's zoom. With a
/// [link], the ruler takes the place of the shell's bar while a button is dragged; otherwise, or
/// where there's no such bar, it's a strip under the list.
class ChapterRuler extends StatefulWidget {
  const ChapterRuler({super.key, this.link, required this.child});
  final RulerLink? link;
  final Widget child;

  /// What a list under it needs below its last row to scroll clear of it.
  static double roomIn(BuildContext context) {
    final ruler = _Ruled.of(context);
    return ruler == null || ruler._usesBar(context) ? 0 : _Ruler.heightOf(context) + Gaps.min;
  }

  @override
  State<ChapterRuler> createState() => _ChapterRulerState();
}

class _Ruled extends InheritedWidget {
  const _Ruled(this.state, {required super.child});
  final _ChapterRulerState state;
  static _ChapterRulerState? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_Ruled>()?.state;
  @override
  bool updateShouldNotify(_Ruled old) => false;
}

class _ChapterRulerState extends State<ChapterRuler> with TickerProviderStateMixin {
  /// The ruler, when what it shows changed.
  final _face = ValueNotifier(0);
  late final AnimationController _back;

  /// Turns by itself to a place picked on it.
  late final AnimationController _spin;
  double _spinFrom = 0, _spinTo = 0;

  /// Gives the bar back once nobody touches the ruler, or has the mouse over it.
  Timer? _alone;
  bool _touched = false, _hovered = false;
  final _focus = FocusNode(debugLabel: 'chapter ruler');

  _RulerRowsState? _rows;
  RulerScale? get _scale => _rows?.widget.scale;
  bool _inSight = false, _turning = false;

  /// The ruler is in the bar's place, and there to say how it's turned.
  bool _open = false, _hint = false, _hinted = false;

  /// What was last built for.
  (RulerScale?, int?, bool)? _builtFor;

  /// The chapter under the pointer, counted from the first; between two while it turns.
  double _at = 0;

  /// Chapters in a pixel, and what it was when let go.
  double _zoom = 1, _from = 1;

  /// How far up the finger went.
  double _up = 0;

  /// Where the list is since the ruler moved it: its end can stop it short of the chapter.
  double? _held;
  double _pixels = 0;
  bool _moved = false, _asked = false;

  bool _usesBar(BuildContext context) => widget.link != null && BarRoom.of(context) > 0;

  @override
  void initState() {
    super.initState();
    widget.link?._ruler = this;
    _back = AnimationController(vsync: this)..addListener(_zoomBack);
    _spin = AnimationController(vsync: this)..addListener(_spun);
  }

  @override
  void didUpdateWidget(ChapterRuler old) {
    super.didUpdateWidget(old);
    if (old.link == widget.link) return;
    if (old.link?._ruler == this) old.link!._ruler = null;
    widget.link?._ruler = this;
  }

  @override
  void deactivate() {
    if (_open) {
      _open = false;
      nav.bars.release(this);
    }
    super.deactivate();
  }

  @override
  void dispose() {
    if (widget.link?._ruler == this) widget.link!._ruler = null;
    _face.dispose();
    _back.dispose();
    _spin.dispose();
    _alone?.cancel();
    _focus.dispose();
    super.dispose();
  }

  void _attach(_RulerRowsState rows) {
    _rows = rows;
    _held = null;
    _look();
  }

  void _detach(_RulerRowsState rows) {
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
      if (widget.link case final link? when link._ruler == this) link._ready.value = sight && _usesBar(context);
      if (!sight) _show(false);
      _face.value++;
    }
    if (rows == null || scale == null) return;
    final pixels = rows.pixels, was = (_at, _zoom);
    if (_moved) {
      _moved = false;
      _held = pixels;
    } else if (!_turning && !_spin.isAnimating && pixels != _held) {
      _held = null;
      _at = rows.top.toDouble();
      if (sight) _slide((pixels - _pixels) * (rows.widget.newestFirst ? .15 : -.15));
    }
    _pixels = pixels;
    _at = _at.clamp(0, scale.last.toDouble());
    if (!_turning && !_back.isAnimating) _zoom = scale.whole;
    if ((_at, _zoom) != was) _face.value++;
    if (sight && !_open && !_hinted && !rows.scrolling && app.settings.rulerHints < 3 && _usesBar(context)) {
      _hinted = true;
      app.settings.rulerHints++;
      _show(true, hint: true);
    }
  }

  void _slide(double by) {
    final moved = widget.link?._moved;
    if (moved != null) moved.value = (moved.value + by) % TurnsChapters._period;
  }

  bool _scrolled(Notification n) {
    if (n is ScrollUpdateNotification || n is ScrollMetricsNotification || n is ScrollEndNotification) _look();
    return false;
  }

  void _leave() {
    _alone?.cancel();
    if (!mounted) return;
    // Too short to find the way around it by ear.
    if (!_open || _touched || _hovered || _spin.isAnimating || !_hint && MediaQuery.accessibleNavigationOf(context)) return;
    _alone = Timer(_hint ? Delays.rulerHint : Delays.ruler, () => _show(false));
  }

  void _show(bool open, {bool hint = false}) {
    if (open && !_usesBar(context)) return;
    if (open == _open && hint == _hint) return;
    final was = _open;
    _open = open;
    _hint = hint;
    _face.value++;
    if (open && !was) nav.bars.lend(this, InheritedTheme.captureAll(context, _Ruler(this)));
    if (!open) nav.bars.release(this);
    _leave();
    if (open && !hint) _focus.requestFocus();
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

  void _turnStart() {
    if (_scale == null) return;
    _back.stop();
    _spin.stop();
    _turning = true;
    _touched = true;
    _up = 0;
    app.settings.rulerHints = 3;
    _show(true);
    _leave();
  }

  void _turn(Offset by) {
    final scale = _scale;
    if (scale == null || !_turning) return;
    _up -= by.dy;
    _zoom = scale.zoomAt(_up);
    _slide(by.dx);
    _go(_at - by.dx * _zoom);
  }

  void _turnEnd() {
    if (!_turning) return;
    _turning = _touched = false;
    _at = _at.roundToDouble();
    _from = _zoom;
    _back.duration = Motion.of(Motion.slow);
    unawaited(_back.forward(from: 0));
    _face.value++;
    _leave();
  }

  void _zoomBack() {
    final whole = _scale?.whole;
    if (whole == null || _turning) return;
    _zoom = _from * math.pow(whole / _from, Curves.easeOut.transform(_back.value));
    _face.value++;
  }

  /// To what's on the ruler [x] from its middle.
  void _tap(double x) {
    final scale = _scale;
    if (scale == null) return;
    if (_hint) _show(true);
    final to = _at + x * _zoom, stopped = _rows?.widget.stopped;
    unawaited(_turnTo((stopped != null && (to - stopped).abs() < 16 * _zoom ? stopped.toDouble() : to.roundToDouble()).clamp(0, scale.last.toDouble())));
  }

  void _wheel(PointerSignalEvent e) {
    final scale = _scale;
    if (e is! PointerScrollEvent || scale == null || e.scrollDelta.dy == 0) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (_) {
      final down = e.scrollDelta.dy > 0 ? 1 : -1;
      _spin.stop();
      _go(_at.roundToDouble() + (_rows!.widget.newestFirst ? -down : down) * math.max(1, (_zoom * 8).round()));
    });
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    final scale = _scale;
    if (scale == null || e is KeyUpEvent || HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isAltPressed || HardwareKeyboard.instance.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    if (_open && e.logicalKey == LogicalKeyboardKey.escape) {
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
            onPointerDown: (_) => _hint ? null : _show(false),
            child: NotificationListener<Notification>(onNotification: _scrolled, child: _Ruled(this, child: widget.child)),
          ),
        ),
        if (!_usesBar(context))
          Positioned.fill(
            child: Watch(
              on: Motion.parts,
              builder: (context, _) => AnimatedSwitcher(
                duration: Motion.of(Motion.medium),
                child: _inSight ? _strip(context) : const SizedBox.expand(),
              ),
            ),
          ),
      ]);

  Widget _strip(BuildContext context) {
    final inset = MediaQuery.paddingOf(context).bottom, p = Palette(context);
    final strip = Material(
      color: p.s.surfaceContainer,
      shape: Border(top: BorderSide(color: p.border)),
      child: SizedBox(height: _Ruler.heightOf(context), width: double.infinity, child: _Ruler(this)),
    );
    return Align(
      alignment: Alignment.bottomCenter,
      // A page with a bar of its own has both bars in its inset.
      child: inset > 0 ? Padding(padding: EdgeInsets.only(bottom: inset), child: strip) : UncoveredBottom(child: strip),
    );
  }
}

/// The ruler itself, as large as it's let be.
class _Ruler extends StatelessWidget {
  const _Ruler(this.state);
  final _ChapterRulerState state;

  static const _top = 8.0, _mark = 14.0;

  // No larger than the labels of the bar whose place it takes.
  static TextScaler _scaler(BuildContext context) => MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3);
  static TextStyle _style(BuildContext context) => Theme.of(context).textTheme.labelMedium!;

  static double heightOf(BuildContext context) =>
      _top + _mark + 4 + measureText(context, '0', _style(context).copyWith(fontWeight: FontWeight.w700), textScaler: _scaler(context)).height + 4;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) => ListenableBuilder(
        listenable: state._face,
        builder: (context, _) => _build(context, box.biggest),
      ));

  Widget _build(BuildContext context, Size size) {
    final rows = state._rows, scale = state._scale;
    if (rows == null || scale == null) return const SizedBox.shrink();
    final p = Palette(context), scaler = _scaler(context), style = _style(context).copyWith(color: p.muted);
    final bold = style.copyWith(color: p.s.primary, fontWeight: FontWeight.w700);
    final at = state._at, zoom = state._zoom, now = at.round(), half = size.width / 2, stopped = rows.widget.stopped;
    final label = measureText(context, scale.name(scale.last), bold, textScaler: scaler);
    final marks = scale.marks(at, zoom, reach: half, apart: label.width + 14);
    final sag = (size.height - heightOf(context)).clamp(0.0, 12.0);
    double x(num chapter) => (chapter - at) / zoom;
    double y(double x) => _top + sag * (x / half) * (x / half);

    Widget text(String name, double x, TextStyle style) => Positioned(
          left: half + x,
          top: y(x) + _mark + 4,
          child: FractionalTranslation(translation: const Offset(-.5, 0), child: Text(name, style: style, textScaler: scaler, maxLines: 1)),
        );

    final face = CustomPaint(
      painter: _Marks(
        y: y,
        tick: p.muted,
        big: p.s.onSurface,
        accent: p.s.primary,
        marks: [for (final m in marks) (x(m.at), m.name != null)],
        stopped: stopped == null || x(stopped).abs() > half ? null : x(stopped),
      ),
      child: Stack(clipBehavior: Clip.none, children: [
        const Positioned.fill(child: SizedBox.expand()),
        if (state._hint)
          Positioned(
            left: 16,
            right: 16,
            top: _top + _mark + 4,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(tr('Drag the large button to move through the chapters'), style: style.copyWith(color: p.s.onSurface), textScaler: scaler, maxLines: 1),
            ),
          )
        else ...[
          for (final m in marks)
            if (m.name case final name? when x(m.at).abs() > label.width + 8 && x(m.at).abs() < half - label.width / 2 - 2) text(name, x(m.at), style),
          text(scale.name(now), 0, bold),
        ],
      ]),
    );

    return Focus(
      focusNode: state._focus,
      onKeyEvent: state._key,
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeLeftRight,
        onEnter: (_) => state._hover(true),
        onExit: (_) => state._hover(false),
        child: Listener(
          onPointerDown: (_) => state._touch(true),
          onPointerUp: (_) => state._touch(false),
          onPointerCancel: (_) => state._touch(false),
          onPointerSignal: state._wheel,
          child: Semantics(
            container: true,
            excludeSemantics: true,
            slider: true,
            label: tr('Go to a chapter'),
            value: scale.name(now),
            increasedValue: scale.name(math.min(scale.last, now + 1)),
            decreasedValue: scale.name(math.max(0, now - 1)),
            onIncrease: () => state._go(now + 1),
            onDecrease: () => state._go(now - 1),
            child: RawGestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              gestures: {
                PanGestureRecognizer: _pan(state, 4),
                TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                  TapGestureRecognizer.new,
                  (r) => r.onTapUp = (d) {
                    state._focus.requestFocus();
                    state._tap(d.localPosition.dx - half);
                  },
                ),
              },
              child: ClipRect(child: face),
            ),
          ),
        ),
      ),
    );
  }
}

/// Turns [of] once the finger went twice [slop], before the lists and pages around take it.
GestureRecognizerFactory _pan(_ChapterRulerState? of, double slop) => GestureRecognizerFactoryWithHandlers<PanGestureRecognizer>(
      PanGestureRecognizer.new,
      (r) => r
        ..gestureSettings = DeviceGestureSettings(touchSlop: slop)
        ..onStart = ((_) => of?._turnStart())
        ..onUpdate = ((d) => of?._turn(d.delta))
        ..onEnd = ((_) => of?._turnEnd())
        ..onCancel = (() => of?._turnEnd()),
    );

class _Marks extends CustomPainter {
  const _Marks({required this.y, required this.tick, required this.big, required this.accent, required this.marks, required this.stopped});
  final double Function(double x) y;
  final Color tick, big, accent;

  /// From the middle, and whether it has a name.
  final List<(double, bool)> marks;
  final double? stopped;

  @override
  void paint(Canvas canvas, Size size) {
    final middle = size.width / 2;
    void line(double x, double long, Color color, double width) => canvas.drawLine(
        Offset(middle + x, y(x)),
        Offset(middle + x, y(x) + long),
        Paint()
          ..color = color
          ..strokeWidth = width
          ..strokeCap = StrokeCap.round);

    for (final (x, named) in marks) {
      line(x, named ? _Ruler._mark : 8, named ? big : tick, named ? 2 : 1);
    }
    if (stopped case final x?) line(x, _Ruler._mark, accent, 5);
    canvas.drawPath(
        Path()
          ..moveTo(middle - 7, 0)
          ..lineTo(middle + 7, 0)
          ..lineTo(middle, 9)
          ..close(),
        Paint()..color = accent);
  }

  @override
  bool shouldRepaint(_Marks old) => true;
}

/// Dragging [child], a button, turns through the chapters of the [ChapterRuler] with the same [link].
/// While they're in sight it has a ruler's marks, which move with the list.
class TurnsChapters extends StatelessWidget {
  const TurnsChapters({super.key, required this.link, required this.child});
  final RulerLink link;
  final Widget child;

  static const _period = 40.0;

  @override
  Widget build(BuildContext context) => Watch(
        on: [link._ready, ...Motion.parts],
        builder: (context, button) {
          final ready = link._ready.value;
          var held = Offset.zero;
          return Semantics(
            customSemanticsActions: ready ? {CustomSemanticsAction(label: tr('Go to a chapter')): () => link._ruler?._show(true)} : null,
            child: RawGestureDetector(
              excludeFromSemantics: true,
              gestures: {
                if (ready) ...{
                  PanGestureRecognizer: _pan(link._ruler, 5),
                  LongPressGestureRecognizer: GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                    LongPressGestureRecognizer.new,
                    (r) => r
                      ..onLongPressStart = (_) {
                        haptic();
                        held = Offset.zero;
                        link._ruler?._turnStart();
                      }
                      ..onLongPressMoveUpdate = (d) {
                        link._ruler?._turn(d.localOffsetFromOrigin - held);
                        held = d.localOffsetFromOrigin;
                      }
                      ..onLongPressEnd = ((_) => link._ruler?._turnEnd())
                      ..onLongPressCancel = () => link._ruler?._turnEnd(),
                  ),
                  TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                    TapGestureRecognizer.new,
                    (r) => r.onSecondaryTap = () => link._ruler?._show(true),
                  ),
                },
              },
              child: Stack(fit: StackFit.passthrough, children: [
                button!,
                Positioned(
                  left: 20,
                  right: 20,
                  bottom: 0,
                  height: 6,
                  child: IgnorePointer(
                    child: AnimatedOpacity(
                      opacity: ready ? 1 : 0,
                      duration: Motion.of(Motion.medium),
                      child: RepaintBoundary(child: CustomPaint(painter: _ButtonMarks(link._moved, Theme.of(context).colorScheme.onPrimary))),
                    ),
                  ),
                ),
              ]),
            ),
          );
        },
        child: child,
      );
}

class _ButtonMarks extends CustomPainter {
  _ButtonMarks(this.moved, this.color) : super(repaint: moved);
  final ValueNotifier<double> moved;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const each = TurnsChapters._period / 5;
    final middle = size.width / 2;
    for (var i = -(middle / each).ceil() - 5; i <= middle / each; i++) {
      final x = middle + i * each + moved.value, out = (x - middle).abs() / middle;
      if (out >= 1) continue;
      canvas.drawLine(
          Offset(x, size.height),
          Offset(x, size.height - (i % 5 == 0 ? 6 : 3.5)),
          Paint()
            ..color = color.withValues(alpha: .8 * (1 - out * out))
            ..strokeWidth = 1.5);
    }
  }

  @override
  bool shouldRepaint(_ButtonMarks old) => old.color != color || old.moved != moved;
}

/// The rows a [ChapterRuler] around them goes through.
class RulerRows extends StatefulWidget {
  const RulerRows({super.key, required this.scale, required this.newestFirst, required this.stopped, required this.rowHeight, required this.rowOf, required this.chapterAt, required this.sliver});

  /// Null while there's nothing to turn through.
  final RulerScale? scale;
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
  State<RulerRows> createState() => _RulerRowsState();
}

class _RulerRowsState extends State<RulerRows> {
  _ChapterRulerState? _ruler;

  ScrollPosition get _scroll => Scrollable.of(context, axis: Axis.vertical).position;
  RenderProxySliver get _sliver => context.findRenderObject()! as RenderProxySliver;
  double get pixels => _scroll.pixels;

  bool get scrolling => _scroll.isScrollingNotifier.value;

  /// The list is what's on screen, not what's over it.
  bool get inSight => _sliver.geometry != null && _sliver.constraints.precedingScrollExtent - pixels < _scroll.viewportDimension / 2;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ruler = _Ruled.of(context);
    if (ruler == _ruler) return;
    _ruler?._detach(this);
    _ruler = ruler?.._attach(this);
  }

  @override
  void didUpdateWidget(RulerRows old) {
    super.didUpdateWidget(old);
    if (old.scale != widget.scale || old.stopped != widget.stopped || old.newestFirst != widget.newestFirst) _ruler?._attach(this);
  }

  @override
  void dispose() {
    _ruler?._detach(this);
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
